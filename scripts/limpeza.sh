#!/usr/bin/env bash
# Ciclo de vida das imagens e artefatos (pedido do Lucas 04/12/2026, depois do disco da VPS encher):
# fica SO a versao atual de cada servico. A versao anterior sobrevive 24 h depois do deploy que a substituiu
# (para voltar rapido) e entao e apagada: imagem Docker e o artefato .tar.gz.
# Protegidas sempre: imagens de qualquer container (rodando ou parado), imagens citadas nos .release.env e nos
# compose.yml das stacks, e a anterior dentro das 24 h. Todo o resto sem uso e apagado.
# Roda de hora em hora pelo rt-limpeza.timer. LIMPEZA_DRY=1 so lista.
set -uo pipefail
BASE="${BASE:-/opt/platform}"
STATE="$BASE/state"; ART="$BASE/data/artifacts"
JANELA="${LIMPEZA_JANELA_S:-86400}"
DRY="${LIMPEZA_DRY:-0}"
agora="$(date +%s)"
log() { echo "[$(date -Is)] limpeza: $*"; }
rm_img() { if [ "$DRY" = 1 ]; then log "apagaria imagem $1"; else docker rmi -f "$1" >/dev/null 2>&1 && log "imagem apagada $1"; fi; }
rm_arq() { if [ "$DRY" = 1 ]; then log "apagaria artefato $(basename "$1")"; else rm -f -- "$1" && log "artefato apagado $(basename "$1")"; fi; }

declare -A PROTEGE   # id de imagem (sha256:...) protegido
protege_ref() { local id; id="$(docker image inspect -f '{{.Id}}' "$1" 2>/dev/null)" && [ -n "$id" ] && PROTEGE["$id"]=1; }

# 1) imagens de todos os containers (inclusive parados)
for id in $(docker ps -aq | xargs -r docker inspect -f '{{.Image}}' 2>/dev/null); do PROTEGE["$id"]=1; done
# 2) imagens citadas nas stacks (variaveis *_IMAGE e image: literais)
for ref in $(cat "$BASE"/stacks/*/.release.env "$BASE"/stacks/*/*.env 2>/dev/null | sed -n 's/^[A-Z0-9_]*_IMAGE=//p' | tr -d '"'"'"); do protege_ref "$ref"; done
for ref in $(grep -ho 'image: *\${[A-Z0-9_]*:-[^}]*}' "$BASE"/stacks/*/compose.yml 2>/dev/null | sed 's/.*:-//; s/}$//'); do protege_ref "$ref"; done
for ref in $(grep -ho 'image: *[^ "$]*' "$BASE"/stacks/*/compose.yml 2>/dev/null | sed 's/image: *//' | grep -v '[{}]'); do protege_ref "$ref"; done
# 3) versao atual e anterior (24 h) de cada servico, pelo estado gravado no deploy
declare -A ARQ_MANTER
for cur in "$STATE"/*.current; do
  [ -e "$cur" ] || continue
  svc="$(basename "$cur" .current)"
  protege_ref "$(cat "$cur")"
  v="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("version",""))' "$STATE/$svc.last_deploy.json" 2>/dev/null)"
  [ -n "$v" ] && ARQ_MANTER["$svc-$v.tar.gz"]=1
  if [ -s "$STATE/$svc.previous" ]; then
    read -r ptag pver pts < "$STATE/$svc.previous" || true
    if [ -n "${pts:-}" ] && [ $(( agora - pts )) -lt "$JANELA" ]; then
      protege_ref "$ptag"
      [ -n "${pver:-}" ] && ARQ_MANTER["$svc-$pver.tar.gz"]=1
    fi
  fi
done
log "${#PROTEGE[@]} imagens protegidas, ${#ARQ_MANTER[@]} artefatos mantidos"

# 4) imagens sem protecao: apagar (por id, com todas as tags)
for id in $(docker images -q --no-trunc | sort -u); do
  [ -n "${PROTEGE[$id]:-}" ] || rm_img "$id"
done
# 5) artefatos: so os da versao atual (e da anterior nas 24 h) dos servicos com estado; outros servicos ficam
for f in "$ART"/*.tar.gz; do
  [ -e "$f" ] || continue
  b="$(basename "$f")"
  [ -n "${ARQ_MANTER[$b]:-}" ] && continue
  svc_do_arq="$(echo "$b" | sed -E 's/-v[0-9][0-9.]*(-[a-z0-9.]+)?\.tar\.gz$//')"
  [ -e "$STATE/$svc_do_arq.current" ] || continue   # servico sem estado de deploy: nao mexe
  # arquivo recem-baixado (deploy em andamento) nunca e apagado
  [ $(( agora - $(stat -c %Y "$f") )) -lt 3600 ] && continue
  rm_arq "$f"
done
[ "$DRY" = 1 ] || docker builder prune -f >/dev/null 2>&1 || true
log "fim; disco: $(df -h / | awk 'NR==2{print $5" usado, "$4" livre"}')"
