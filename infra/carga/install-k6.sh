#!/usr/bin/env bash
# Instala o k6 (repositório apt oficial da Grafana) na VM geradora de carga (vm-carga-grupo-14) e
# ajusta limites do sistema para muitas conexões simultâneas. Idempotente.
set -euo pipefail

if ! command -v k6 >/dev/null; then
    sudo install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://dl.k6.io/key.gpg | sudo gpg --dearmor --yes -o /etc/apt/keyrings/k6-archive-keyring.gpg
    echo "deb [signed-by=/etc/apt/keyrings/k6-archive-keyring.gpg] https://dl.k6.io/deb stable main" \
        | sudo tee /etc/apt/sources.list.d/k6.list >/dev/null
    sudo apt-get update -q
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q k6
fi

sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -q python3 jq >/dev/null

# Portas efêmeras e fila de conexões: o k6 abre uma conexão por VU.
sudo tee /etc/sysctl.d/90-carga.conf >/dev/null <<'EOF'
net.ipv4.ip_local_port_range = 10240 65000
net.ipv4.tcp_tw_reuse = 1
net.core.somaxconn = 4096
EOF
sudo sysctl -q --system

k6 version
