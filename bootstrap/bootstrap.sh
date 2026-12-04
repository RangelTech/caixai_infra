#!/usr/bin/env bash
# Preparo unico da VM do Caixai (caixai-prod, Contabo vmi3816637, Ubuntu 24.04). Roda como root. Idempotente.
# O que faz: pacotes, Docker, fuso, ufw (22/80/443), fail2ban, SSH so por chave, redes Docker e /opt/platform.
# O usuario deploy (sudo sem senha, chave vps_rt_infra_deploy_v3) ja vem do cloud-init da Contabo.
set -euo pipefail
[ "$(hostname)" = "vmi3816637" ] || { echo "host inesperado: $(hostname)" >&2; exit 2; }
export DEBIAN_FRONTEND=noninteractive

echo "==> pacotes (espera o apt do primeiro boot terminar)"
for i in $(seq 1 120); do fuser /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock >/dev/null 2>&1 || break; sleep 5; done
apt-get -o DPkg::Lock::Timeout=900 update -y
apt-get -o DPkg::Lock::Timeout=900 upgrade -y
apt-get -o DPkg::Lock::Timeout=900 install -y ca-certificates curl gnupg ufw fail2ban unattended-upgrades git htop jq restic rclone gettext-base python3 rsync

echo "==> fuso"
timedatectl set-timezone America/Sao_Paulo || true

echo "==> Docker"
if ! command -v docker >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
  apt-get -o DPkg::Lock::Timeout=900 update -y
  apt-get -o DPkg::Lock::Timeout=900 install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
mkdir -p /etc/docker
[ -f /etc/docker/daemon.json ] || echo '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}' > /etc/docker/daemon.json
systemctl enable --now docker
id deploy >/dev/null 2>&1 && usermod -aG docker deploy

echo "==> SSH so por chave"
cat > /etc/ssh/sshd_config.d/10-caixai.conf <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
CONF
systemctl reload ssh || systemctl reload sshd || true

echo "==> firewall"
ufw --force reset
ufw default deny incoming
ufw default allow outgoing
ufw allow 22/tcp
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

echo "==> fail2ban"
cat > /etc/fail2ban/jail.d/sshd.local <<'CONF'
[sshd]
enabled = true
maxretry = 5
bantime = 1h
findtime = 10m
CONF
systemctl enable --now fail2ban

echo "==> estrutura e redes"
mkdir -p /opt/platform/{stacks,scripts,releases,state,secrets,data/artifacts,data/backups}
chmod 700 /opt/platform/secrets
chown -R deploy:deploy /opt/platform/stacks /opt/platform/scripts /opt/platform/releases
# public: borda e saida para a internet; internal: so conteiner com conteiner, SEM saida (igual a central): quem fala com a
# internet entra tambem na public, e o rt-gateway so sai pelo proxy SP (rede rt_canais_egress + RT-PROXY-SP)
docker network inspect public >/dev/null 2>&1 || docker network create public
docker network inspect internal >/dev/null 2>&1 || docker network create --internal internal

echo "==> bootstrap concluido"
