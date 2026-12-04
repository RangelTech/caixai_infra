#!/usr/bin/env bash
# Aplica uma stack de infraestrutura (edge, banco, rt-canais base) NA VM do Caixai, a partir de /opt/platform/stacks/<nome>/.
# Servicos com imagem por release (caixai, rt-gateway, llm-gateway) sobem pelo deploy.sh, nao por aqui.
# Uso (root): apply-stack.sh <nome> [servico...]   Nunca usa --remove-orphans, down nem prune. Valida o compose antes.
# Com backup.sh ja rodando (timer), exige backup com menos de 24 h (RT_SEM_BACKUP=1 so na primeira subida).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
rt_guard_host
NAME="${1:?stack}"; shift || true
DIR="/opt/platform/stacks/$NAME"
[ -f "$DIR/compose.yml" ] || { echo "sem $DIR/compose.yml" >&2; exit 1; }
last="/opt/platform/data/backups/last_ok.json"
if [ "${RT_SEM_BACKUP:-0}" != 1 ] && [ -f "$last" ]; then
  age=$(( $(date +%s) - $(date -d "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["finished_at"])' "$last")" +%s) ))
  [ "$age" -lt 86400 ] || { echo "ultimo backup tem mais de 24h: rode backup.sh antes" >&2; exit 3; }
fi
cd "$DIR"
ENVF=(); for f in versions.env .release.env "/opt/platform/secrets/$NAME.env"; do [ -f "$f" ] && ENVF+=(--env-file "$f"); done   # secrets/<stack>.env: variaveis do compose (ex.: MATRIX_POSTGRES_PASSWORD)
# imagens que so chegam pelo deploy.sh (ex.: RT_GATEWAY_IMAGE) e ainda nao foram implantadas: marcador so para validar o
# compose; esses servicos nao sobem por aqui (passe a lista de servicos da base)
for v in $(grep -ohE '\$\{[A-Z0-9_]+_IMAGE:\?' compose.yml | tr -d '${:?' | sort -u); do
  grep -qs "^$v=" versions.env .release.env || export "$v=nao-implantado"
done
docker compose -p "$NAME" -f compose.yml "${ENVF[@]}" config -q
docker compose -p "$NAME" -f compose.yml "${ENVF[@]}" up -d --no-build "$@"
docker compose -p "$NAME" -f compose.yml "${ENVF[@]}" ps
