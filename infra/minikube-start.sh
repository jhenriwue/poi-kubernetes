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

# metrics-server do addon vem com --metric-resolution=60s; HPA e VPA (Atividade 5.2) passam a ver CPU e
# memória a cada 15 s. O addon é reaplicado em todo `minikube start`, então o ajuste é refeito aqui.
metrics_server_15s() {
    local args
    args=$(kubectl -n kube-system get deploy metrics-server -o jsonpath='{.spec.template.spec.containers[0].args}')
    case "$args" in *--metric-resolution=15s*) return 0 ;; esac
    kubectl -n kube-system get deploy metrics-server -o json \
        | sed 's/--metric-resolution=[0-9a-z]*/--metric-resolution=15s/' \
        | kubectl apply -f -
    kubectl -n kube-system rollout status deploy/metrics-server --timeout=180s
}

K8S_VERSION=${K8S_VERSION:-v1.37.0}
CPUS=${CPUS:-4}
MEMORY=${MEMORY:-6144m}
PORTS=${PORTS:-8001:30001,8002:30002,8003:30003}
export MINIKUBE_IN_STYLE=false   # saída sem emojis (logs do systemd)

# Cluster já de pé: não roda `minikube start` de novo. Sobre um cluster rodando, ele reconfigura o nó e
# recria o sandbox de todos os pods (~2 min fora do ar, visto em 2026-11-26).
if [ "$(minikube status --format '{{.Host}} {{.Kubelet}} {{.APIServer}}' 2>/dev/null)" = "Running Running Running" ]; then
    echo "minikube já está rodando; não roda minikube start"
    metrics_server_15s
    minikube status
    exit 0
fi

minikube start \
    --driver=docker \
    --container-runtime=docker \
    --kubernetes-version="$K8S_VERSION" \
    --cpus="$CPUS" \
    --memory="$MEMORY" \
    --ports="$PORTS" \
    --addons=metrics-server

# Volumes da io-bound: a StorageClass padrão ("standard", k8s.io/minikube-hostpath) cria os PVs em
# /tmp/hostpath-provisioner. O /tmp do nó é tmpfs, mas o Minikube monta esse diretório (bind) a partir
# do /var do nó, que é o volume Docker "minikube" no ext4 da VM. Ou seja, os PVCs ficam em disco real.
# Conferido com findmnt (docs/03-deploy.md, docs/evidencias/).
metrics_server_15s
minikube status
