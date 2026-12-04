#!/usr/bin/env bash
# Backup diario da VM do Caixai para o Google Drive (restic sobre rclone), num repositorio SO desta VM
# (<repositorio da central>-caixai: prune de uma maquina nunca trava a outra). Roda como root (rt-backup.timer).
#  - pg_dump -Fc de cada banco dos dois Postgres (caixai e o do Matrix/gateway), nunca copia de diretorio aberto;
#  - SQLite do llm-gateway pela API de backup; dados do Caixai (instaladores, backups dos exclusivos), Synapse, pontes,
#    Traefik/ACME, stacks, releases e secrets;
#  - grava last_ok.json so quando tudo deu certo (o apply-stack.sh exige backup com menos de 24 h).
set -euo pipefail
. "$(dirname "$0")/lib.sh"
rt_guard_host
BASE=/opt/platform; SEC="$BASE/secrets"; OUT="$BASE/data/backups"
TAG="${BACKUP_TAG:-daily}"; MIN_DUMP_BYTES="${MIN_DUMP_BYTES:-2000}"
set -a; . "$SEC/restic.env"; set +a
export RESTIC_REPOSITORY="${RESTIC_REPOSITORY%/}-caixai"
export RCLONE_CONFIG="$SEC/rclone.conf"
restic cat config >/dev/null 2>&1 || restic init >/dev/null
restic unlock >/dev/null 2>&1 || true

TS="$(date +%Y%m%d-%H%M%S)"; STAGE="$OUT/staging/$TS"; mkdir -p "$STAGE/pg" "$STAGE/sqlite"
fail=0
on_exit() { rc=$?; [ "$rc" -ne 0 ] && printf '{"ok":false,"tag":"%s","finished_at":"%s","reason":"exit %s"}\n' "$TAG" "$(date -Is)" "$rc" > "$OUT/last_fail.json"; rm -rf "$STAGE"; }
trap on_exit EXIT

echo "==> [$TS] dumps"
for c in postgres rt-matrix-postgres; do
  docker ps --format '{{.Names}}' | grep -qx "$c" || { echo "AVISO: $c fora do ar"; fail=1; continue; }
  user="$(docker exec "$c" printenv POSTGRES_USER 2>/dev/null || true)"; user="${user:-postgres}"
  for db in $(docker exec "$c" psql -U "$user" -d postgres -Atc "select datname from pg_database where not datistemplate and datname<>'postgres'"); do
    f="$STAGE/pg/$c.$db.dump"
    if docker exec "$c" pg_dump -U "$user" -Fc "$db" > "$f" 2>"$f.err"; then
      sz="$(stat -c %s "$f")"
      if [ "$sz" -lt "$MIN_DUMP_BYTES" ]; then echo "FALHA: dump pequeno ($sz B): $c/$db"; fail=1; else echo "ok  $c/$db ${sz}B"; fi
      rm -f "$f.err"
    else echo "FALHA: pg_dump $c/$db: $(head -c 200 "$f.err")"; fail=1; fi
  done
done

echo "==> SQLite do llm-gateway"
python3 - "$STAGE/sqlite" <<'PY' || fail=1
import glob, os, sqlite3, sys
n = f = 0
for src in glob.glob("/opt/platform/data/llm-gateway/**/*.sqlite", recursive=True) + glob.glob("/opt/platform/data/llm-gateway/**/*.db", recursive=True):
    if os.path.getsize(src) < 4096: continue
    try:
        a = sqlite3.connect(f"file:{src}?mode=ro", uri=True, timeout=30); b = sqlite3.connect(os.path.join(sys.argv[1], src.strip("/").replace("/", "__")))
        a.backup(b); b.close(); a.close(); n += 1
    except Exception as e:
        f += 1; print(f"FALHA sqlite {src}: {e}")
print(f"ok  {n} SQLite, {f} falha(s)"); sys.exit(1 if f else 0)
PY

PATHS=("$STAGE" "$SEC" "$BASE/stacks" "$BASE/releases" "$BASE/state" "$BASE/scripts" "$BASE/data/traefik" "$BASE/data/postgres-tls"
  "$BASE/data/caixai" "$BASE/data/rt-canais/synapse" "$BASE/data/rt-canais/mautrix-whatsapp" "$BASE/data/rt-canais/mautrix-meta"
  "$BASE/data/rt-canais/mautrix-instagram" "$BASE/data/rt-canais/gateway" "$BASE/data/rt-canais/rendered" "/etc/systemd/system")
EXISTING=(); for p in "${PATHS[@]}"; do [ -e "$p" ] && EXISTING+=("$p"); done
echo "==> restic backup (${#EXISTING[@]} caminhos)"
restic backup --tag "$TAG" --host caixai-prod --exclude '**/node_modules' --exclude '**/*.sqlite-wal' "${EXISTING[@]}" | tail -4
[ "$fail" -eq 0 ] || { echo "BACKUP COM FALHA" >&2; exit 1; }
restic forget --tag "$TAG" --host caixai-prod --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune | tail -2
restic check --read-data-subset=2% | tail -2
snap="$(restic snapshots --tag "$TAG" --host caixai-prod --latest 1 --json | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[-1]["short_id"] if d else "")')"
printf '{"ok":true,"tag":"%s","snapshot":"%s","finished_at":"%s","dumps":%s}\n' "$TAG" "$snap" "$(date -Is)" "$(ls "$STAGE/pg" | wc -l)" > "$OUT/last_ok.json"
rm -f "$OUT/last_fail.json"
echo "==> OK snapshot $snap"
