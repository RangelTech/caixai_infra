# caixai_infra

Infraestrutura e deploy do Caixaí na VM própria **caixai-prod** (Contabo V156: 12 vCPU, 48 GB, 400 GB, US-east, `vmi3816637`).
Único repositório que implanta na VM do Caixaí. Nada é trocado à mão: imagem de produto só por release + lock.

## Topologia

```
internet ── 80/443 ── traefik (stack edge, Let's Encrypt)
                         └── caixai (caixai.rangeltech.net, caixai-painel.rangeltech.net)
rede internal:  caixai ── postgres (stack banco, banco caixai)
                caixai ── rt-gateway:8100 (stack rt-canais: WhatsApp/Instagram/Messenger)
                caixai ── llm-gateway:20128 (9Router só do Caixaí, tenant por empresa)
rede rt_canais_net (sem saída): synapse, matrix-postgres, pontes mautrix, rt-gateway
rede rt_canais_egress: pontes e gateway; firewall RT-PROXY-SP deixa sair SÓ para o proxy SP
fora da VM: IA da casa (qwen.rangeltech.net, GPU), Infisical (segredos), Google Drive (backup)
```

## Serviços e como mudam

| O quê | Como | Onde |
|---|---|---|
| caixai | `deploy.yml` service=caixai | release do RangelTech/caixai |
| rt-gateway | `deploy.yml` service=rt-gateway | release do RangelTech/rt-canais |
| llm-gateway | `deploy.yml` service=llm-gateway | release do RangelTech/luar_ai_gateway |
| caixai-horario | `deploy.yml` service=caixai-horario | release do RangelTech/caixai (gerador de horário escolar, rede internal) |
| traefik | `stack.yml` stack=edge | `stacks/edge` |
| postgres | `stack.yml` stack=banco | `stacks/banco` |
| synapse, pontes, matrix-postgres | `stack.yml` stack=rt-canais | `stacks/rt-canais` (versions.env fixa tag+digest) |
| timers e firewalls do host | `stack.yml` stack=sistema | `systemd/`, `scripts/` |

```
gh workflow run deploy.yml -R RangelTech/caixai_infra -f service=caixai -f version=v0.1.154
gh workflow run stack.yml  -R RangelTech/caixai_infra -f stack=edge
```

`deploy.sh`: baixa o artefato, confere sha256 e image id, sobe, espera o healthcheck e volta a versão anterior se falhar.
Segredos: `rt-gateway.env`, `rt-canais.env`, `llm-gateway.env`, `proxy-sp.env`, `rt-admin.env`, `caixai-voz.env` (voz ao vivo), `caixai-selo.env` (selo dos contratos) vêm do Infisical na hora do
deploy (`scripts/infisical/mapa_envs.json`); `caixai.env` e `banco.env` ficam só na VM (`/opt/platform/secrets`, root 600).

## Rotinas do host

| Unidade | O quê |
|---|---|
| `rt-backup.timer` (03:40) | `scripts/backup.sh`: pg_dump dos dois Postgres, SQLite do llm-gateway, dados e secrets → restic no Drive (repositório `<central>-caixai`) |
| `rt-limpeza.timer` (de hora em hora) | `scripts/limpeza.sh`: só a imagem/artefato atual; a anterior vive 24 h |
| `rt-proxy-sp.service` | saída do WhatsApp/Meta só pelo proxy SP |

## Acesso

`ssh -i ~/.ssh/vps_rt_infra_deploy_v3 deploy@85.208.159.123` (sudo sem senha). Primeira preparação: `bootstrap/bootstrap.sh`.
Painel do 9Router: `ssh -L 20128:<ip do llm-gateway>:20128 ...`.
