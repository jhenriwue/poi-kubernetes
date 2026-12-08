#!/usr/bin/env bash
# Instala o Vertical Pod Autoscaler (kubernetes/autoscaler, tag fixa) no cluster e aplica os ajustes
# do experimento (recommender-patch.json, updater-patch.json). Idempotente: rodar de novo reaplica tudo.
set -euo pipefail

VPA_VERSION=${VPA_VERSION:-1.8.1}
SRC=${VPA_SRC:-$HOME/.cache/autoscaler-vpa-$VPA_VERSION}
HERE=$(cd "$(dirname "$0")" && pwd)

if [ ! -d "$SRC/.git" ]; then
    git clone --quiet --depth 1 --branch "vertical-pod-autoscaler-$VPA_VERSION" \
        --filter=blob:none --sparse https://github.com/kubernetes/autoscaler "$SRC"
    git -C "$SRC" sparse-checkout set vertical-pod-autoscaler
fi

cd "$SRC/vertical-pod-autoscaler"
./hack/vpa-up.sh

for c in recommender updater; do
    kubectl -n kube-system patch deployment "vpa-$c" --type=json --patch-file "$HERE/$c-patch.json"
done

for c in recommender updater admission-controller; do
    kubectl -n kube-system rollout status "deployment/vpa-$c" --timeout=300s
done

kubectl get crd verticalpodautoscalers.autoscaling.k8s.io verticalpodautoscalercheckpoints.autoscaling.k8s.io
kubectl get mutatingwebhookconfiguration vpa-webhook-config
kubectl -n kube-system get deploy,pods -l 'app in (vpa-recommender,vpa-updater,vpa-admission-controller)' -o wide
