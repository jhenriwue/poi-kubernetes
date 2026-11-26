#!/usr/bin/env bash
# Sobe (ou religa) o cluster Minikube da Atividade 5. Fonte única das flags do `minikube start`.
# Roda como o usuário ubuntu, no grupo docker; sem sudo na VM. Também é o ExecStart do
# infra/systemd/poi-minikube.service, que religa o cluster após um reboot.
#
#   ./infra/minikube-start.sh
#
# --ports publica os NodePorts na VM (docker run --publish), em todas as interfaces:
#   VM:8001 → nó:30001 (poi-cpu)   VM:8002 → nó:30002 (poi-mem)   VM:8003 → nó:30003 (poi-io)
# O mapeamento é gravado no container do nó na CRIAÇÃO do cluster. Para mudar portas é preciso
# `minikube delete` e rodar este script de novo.
#
# Memória: VM 7,8 GiB, sem swap. O nó fica com 6 GiB (control plane + addons ≈ 1,2 GiB; limites das
# apps = 3,5 GiB). Sobram ~1,8 GiB para o Ubuntu e o dockerd da VM.
set -euo pipefail

K8S_VERSION=${K8S_VERSION:-v1.37.0}
CPUS=${CPUS:-4}
MEMORY=${MEMORY:-6144m}
PORTS=${PORTS:-8001:30001,8002:30002,8003:30003}
export MINIKUBE_IN_STYLE=false   # saída sem emojis (logs do systemd)

minikube start \
    --driver=docker \
    --container-runtime=docker \
    --kubernetes-version="$K8S_VERSION" \
    --cpus="$CPUS" \
    --memory="$MEMORY" \
    --ports="$PORTS" \
    --addons=metrics-server

# Diretórios dos PVs estáticos da io-bound (k8s/storage-io.yaml) no /var do nó: o /var do container
# do Minikube é o volume Docker "minikube", no ext4 da VM. O /tmp do nó é tmpfs (RAM), por isso o
# provisioner padrão (/tmp/hostpath-provisioner) não serve para a io-bound.
minikube ssh -- 'sudo mkdir -p /var/lib/poi-io/0 /var/lib/poi-io/1 && sudo chown 10001:10001 /var/lib/poi-io/0 /var/lib/poi-io/1'

minikube status
