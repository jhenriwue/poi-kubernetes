#!/usr/bin/env bash
# Instala Docker Engine (repositório oficial), minikube e kubectl na VM (Ubuntu 24.04, x86_64).
# Idempotente: o que já está instalado na versão certa é pulado. Roda como usuário comum; usa sudo.
#
#   ./infra/install-docker-minikube.sh
#   newgrp docker    # ou saia e entre de novo no SSH, para o grupo docker valer
#
# Versões fixadas (sobrescreva pelo ambiente): MINIKUBE_VERSION, KUBECTL_VERSION.
set -euo pipefail

MINIKUBE_VERSION=${MINIKUBE_VERSION:-v1.39.0}
KUBECTL_VERSION=${KUBECTL_VERSION:-v1.37.0}     # = Kubernetes do cluster (infra/minikube-start.sh)
ARCH=amd64

log() { printf '\n==> %s\n' "$*"; }

[ "$(uname -m)" = x86_64 ] || { echo "esperado x86_64 (as imagens são linux/amd64)" >&2; exit 1; }
. /etc/os-release
[ "$ID" = ubuntu ] || { echo "script escrito para Ubuntu (achado: $ID)" >&2; exit 1; }

# ---- Docker Engine -------------------------------------------------------------------------
if command -v docker >/dev/null && systemctl is-active --quiet docker; then
    log "Docker já instalado: $(docker --version)"
else
    log "Instalando Docker Engine (download.docker.com, $VERSION_CODENAME)"
    sudo apt-get update -q
    sudo apt-get install -y -q ca-certificates curl
    sudo install -m 0755 -d /etc/apt/keyrings
    sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    sudo chmod a+r /etc/apt/keyrings/docker.asc
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" \
        | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
    sudo apt-get update -q
    sudo apt-get install -y -q docker-ce docker-ce-cli containerd.io
    sudo systemctl enable --now docker containerd
fi

if id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
    log "$USER já está no grupo docker"
else
    log "Adicionando $USER ao grupo docker (vale no próximo login ou com 'newgrp docker')"
    sudo usermod -aG docker "$USER"
fi

# ---- binários com verificação de sha256 -----------------------------------------------------
install_bin() {   # nome versão-atual-ou-vazio versão-desejada url-do-binário url-do-sha256
    local name=$1 have=$2 want=$3 url=$4 sha_url=$5 tmp
    if [ "$have" = "$want" ]; then log "$name $want já instalado"; return; fi
    log "Instalando $name $want"
    tmp=$(mktemp -d)
    curl -fsSL -o "$tmp/$name" "$url"
    echo "$(curl -fsSL "$sha_url" | awk '{print $1}')  $tmp/$name" | sha256sum -c --quiet
    sudo install -m 0755 "$tmp/$name" /usr/local/bin/"$name"
    rm -rf "$tmp"
}

have_mk=$(minikube version --short 2>/dev/null || true)
install_bin minikube "$have_mk" "$MINIKUBE_VERSION" \
    "https://github.com/kubernetes/minikube/releases/download/$MINIKUBE_VERSION/minikube-linux-$ARCH" \
    "https://github.com/kubernetes/minikube/releases/download/$MINIKUBE_VERSION/minikube-linux-$ARCH.sha256"

have_kc=$(kubectl version --client -o json 2>/dev/null | sed -n 's/.*"gitVersion": *"\([^"]*\)".*/\1/p' | head -1 || true)
install_bin kubectl "$have_kc" "$KUBECTL_VERSION" \
    "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$ARCH/kubectl" \
    "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$ARCH/kubectl.sha256"

log "Versões"
docker --version
minikube version --short
kubectl version --client | head -1
df -h / | tail -1
