#!/usr/bin/env bash
# Copia o estado do Caixai da VPS central para a VM caixai-prod (spec 84). Roda do PC do operador: as duas pontas por SSH,
# os dados passam direto por pipe (nada fica no PC, nada de segredo na tela). Idempotente: cada parte substitui a anterior.
#   migracao/copiar.sh banco      pg_dump -Fc do banco caixai (papeis com o mesmo hash) -> restore limpo na VM
#   migracao/copiar.sh gateway    SQLite do 9Router (API de backup do SQLite) + arquivos do llm-gateway
#   migracao/copiar.sh arquivos   instaladores, backups dos exclusivos e artefatos caixai-* (os que o exclusivo baixa)
#   migracao/copiar.sh tudo
set -euo pipefail
K="${CHAVE:-$HOME/.ssh/vps_rt_infra_deploy_v3}"
C="ssh -o BatchMode=yes -i $K deploy@66.94.101.153"
N="ssh -o BatchMode=yes -i $K deploy@85.208.159.123"

banco() {
  echo "== banco"
  $C 'sudo docker exec postgres sh -c "pg_dumpall -U \$POSTGRES_USER -r"' \
    | grep -E "^(CREATE ROLE|ALTER ROLE|GRANT) .*(caixai|painel_leitura)" | sed -E 's/ GRANTED BY [a-z_]+;$/;/' \
    | $N 'sudo docker exec -i postgres psql -U postgres -q 2>&1 | grep -v "already exists" || true'
  # o RLS faz SET ROLE caixai_app: no PG 16 o membro precisa de SET TRUE (a central grava so INHERIT)
  $N 'sudo docker exec postgres psql -U postgres -q -c "GRANT caixai_app TO caixai WITH INHERIT TRUE, SET TRUE"'
  $N 'sudo docker exec postgres psql -U postgres -q -c "DROP DATABASE IF EXISTS caixai WITH (FORCE)" -c "CREATE DATABASE caixai OWNER caixai"'
  $C 'sudo docker exec postgres sh -c "pg_dump -U \$POSTGRES_USER -Fc caixai"' \
    | $N 'sudo docker exec -i postgres pg_restore -U postgres -d caixai --no-owner --role=caixai --exit-on-error'
  $N 'sudo docker exec postgres psql -U postgres -d caixai -Atc "select '"'"'empresas: '"'"'||count(*) from tenant"'
}

gateway() {
  echo "== llm-gateway"
  $C 'sudo bash -s' <<'REM' | $N 'sudo sh -c "mkdir -p /opt/platform/data/llm-gateway.novo && tar x -C /opt/platform/data/llm-gateway.novo && rm -rf /opt/platform/data/llm-gateway && mv /opt/platform/data/llm-gateway.novo /opt/platform/data/llm-gateway && du -sh /opt/platform/data/llm-gateway"'
set -e
T=$(mktemp -d); mkdir -p "$T/db"
cd /opt/platform/data/llm-gateway
tar c --exclude=./db --exclude=./logs . | tar x -C "$T"
python3 - "$T/db/data.sqlite" <<'PY'
import sqlite3, sys
a = sqlite3.connect("file:/opt/platform/data/llm-gateway/db/data.sqlite?mode=ro", uri=True, timeout=30)
b = sqlite3.connect(sys.argv[1]); a.backup(b); b.close(); a.close()
PY
chown -R --reference=/opt/platform/data/llm-gateway/db "$T"
tar c -C "$T" .
rm -rf "$T"
REM
  # so as empresas do Caixai ficam na copia: tenants dos outros produtos (LUAR/Hermes, contas OAuth do Lucas) saem, para as
  # duas instancias nunca renovarem o mesmo token OAuth (a renovacao de uma invalidaria a outra)
  $N 'sudo bash -s' <<'REM'
set -e
docker exec postgres psql -U postgres -d caixai -Atc "select id from tenant" > /tmp/tenants_caixai
python3 - /tmp/tenants_caixai <<'PY'
import sqlite3, sys
ids = {l.strip() for l in open(sys.argv[1]) if l.strip()}
if len(ids) < 5: sys.exit("poucas empresas no banco do Caixai: rode 'banco' antes")
c = sqlite3.connect("/opt/platform/data/llm-gateway/db/data.sqlite")
q = ",".join("?" * len(ids))
for t in ("providerConnections", "providerNodes", "apiKeys", "combos", "usageHistory", "tenants"):
    col = "id" if t == "tenants" else "tenantId"
    n = c.execute(f'delete from "{t}" where {col} is null or {col} not in ({q})', tuple(ids)).rowcount
    print(f"{t}: {n} linhas de outros produtos removidas")
c.commit()
print("tenants restantes:", c.execute("select count(*) from tenants").fetchone()[0])
print("conexoes oauth restantes:", c.execute("select count(*) from providerConnections where authType='oauth'").fetchone()[0])
c.execute("vacuum"); c.close()
PY
rm -f /tmp/tenants_caixai
REM
}

arquivos() {
  echo "== arquivos"
  $C 'sudo tar c -C /opt/platform/data caixai' | $N 'sudo sh -c "mkdir -p /opt/platform/data && tar x -C /opt/platform/data && du -sh /opt/platform/data/caixai"'
  $C 'cd /opt/platform/data/artifacts && sudo tar c $(ls | grep -E "^(caixai|rt-gateway|shapeai)-v.*tar.gz$")' \
    | $N 'sudo sh -c "tar x -C /opt/platform/data/artifacts && ls /opt/platform/data/artifacts"'
}

case "${1:-}" in
  banco) banco ;; gateway) gateway ;; arquivos) arquivos ;;
  tudo) banco; gateway; arquivos ;;
  *) echo "uso: $0 banco|gateway|arquivos|tudo" >&2; exit 2 ;;
esac
