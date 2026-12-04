#!/usr/bin/env bash
# Porta 5432 da VM do Caixai: so a VPS central entra (painel unico, usuario painel_leitura). Docker publica a porta por fora
# do ufw, entao o filtro fica no DOCKER-USER. Idempotente; roda no boot (rt-firewall-banco.service).
set -euo pipefail
PERMITIDOS="${BANCO_PERMITIDOS:-66.94.101.153}"
CH=CAIXAI-BANCO
iptables -N "$CH" 2>/dev/null || iptables -F "$CH"
IF="${BANCO_IF:-$(ip -4 route show default | awk '{print $5; exit}')}"
for ip in $PERMITIDOS; do iptables -A "$CH" -i "$IF" -p tcp --dport 5432 -s "$ip" -j RETURN; done
iptables -A "$CH" -i "$IF" -p tcp --dport 5432 -j DROP
iptables -C DOCKER-USER -j "$CH" 2>/dev/null || iptables -I DOCKER-USER 1 -j "$CH"
echo "ok: 5432 so para $PERMITIDOS"
