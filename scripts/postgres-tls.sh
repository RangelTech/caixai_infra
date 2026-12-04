#!/usr/bin/env bash
# Certificado proprio (autoassinado, 10 anos) e pg_hba do Postgres do Caixai. Idempotente: so cria o que falta.
set -euo pipefail
D=/opt/platform/data/postgres-tls
mkdir -p "$D"
if [ ! -f "$D/server.key" ]; then
  openssl req -new -x509 -days 3650 -nodes -subj "/CN=caixai-prod-postgres" -keyout "$D/server.key" -out "$D/server.crt" >/dev/null 2>&1
fi
cat > "$D/pg_hba.conf" <<'HBA'
# local e rede Docker: senha (scram); de fora (so a VPS central passa no firewall): TLS obrigatorio
local   all all                 trust
host    all all 127.0.0.1/32    scram-sha-256
host    all all 172.16.0.0/12   scram-sha-256
hostssl all painel_leitura 0.0.0.0/0 scram-sha-256
host    all all 0.0.0.0/0       reject
HBA
chown -R 999:999 "$D"; chmod 600 "$D/server.key"; chmod 644 "$D/server.crt" "$D/pg_hba.conf"
echo "ok: $D"
