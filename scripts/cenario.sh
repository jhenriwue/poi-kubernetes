#!/usr/bin/env bash
# Prepara o cluster para um cenário de teste (roda na VM do cluster):
#   1. remove HPAs, VPAs e checkpoints do VPA do namespace poi (e, nos cenários com VPA, reinicia o
#      recommender, que guarda o histórico de consumo na memória);
#   2. zera as réplicas, reaplica os manifestos (k8s/) e recria os pods das três apps, que voltam aos
#      recursos originais (um VPA anterior pode ter alterado os recursos dos pods em execução);
#   3. deixa as outras duas apps com 1 réplica e a app testada com 2 (referência e VPA) ou 1 (HPA, que
#      começa no mínimo da política);
#   4. aplica a política do cenário só na app testada.
#
#   scripts/cenario.sh cpu|mem|io ref|hpa-1|hpa-2|vpa-1|vpa-2
set -euo pipefail

app=$1 cenario=$2
cd "$(dirname "$0")/.."

declare -A KIND=([cpu]=deployment [mem]=deployment [io]=statefulset)
declare -A ARQ=([hpa-1]=hpa-1-conservadora [hpa-2]=hpa-2-agressiva [vpa-1]=vpa-1-recreate [vpa-2]=vpa-2-inplace)
[ -n "${KIND[$app]:-}" ] || { echo "app inválida: $app" >&2; exit 2; }
case "$cenario" in ref | hpa-1 | hpa-2 | vpa-1 | vpa-2) ;; *) echo "cenário inválido: $cenario" >&2; exit 2 ;; esac

kubectl -n poi delete hpa,vpa --all --wait=true
kubectl -n poi delete verticalpodautoscalercheckpoints --all --wait=true
# Zera as réplicas antes de recriar os pods. Um "rollout restart" precisaria de espaço no nó para um pod
# extra, e depois de um VPA que aumentou os requests esse espaço pode não existir (o pod novo fica Pending).
for a in cpu mem io; do
    kubectl -n poi scale "${KIND[$a]}/poi-$a" --replicas=0 >/dev/null
done
for a in cpu mem io; do
    kubectl -n poi wait --for=delete pod -l "app.kubernetes.io/name=poi-$a" --timeout=180s >/dev/null 2>&1 || true
done
# O recommender do VPA guarda na memória o histórico de consumo de cada container (agrupado pelos rótulos
# dos pods), mesmo depois de o VPA e os checkpoints serem apagados. Reiniciá-lo faz cada cenário com VPA
# começar sem o histórico do anterior.
case "$cenario" in
    vpa-*) kubectl -n kube-system rollout restart deployment/vpa-recommender >/dev/null
           kubectl -n kube-system rollout status deployment/vpa-recommender --timeout=180s ;;
esac
kubectl apply -k k8s/ >/dev/null
for a in cpu mem io; do
    kubectl -n poi rollout status "${KIND[$a]}/poi-$a" --timeout=300s
done

for a in cpu mem io; do
    if [ "$a" = "$app" ]; then
        case "$cenario" in hpa-*) r=1 ;; *) r=2 ;; esac
    else
        r=1
    fi
    kubectl -n poi scale "${KIND[$a]}/poi-$a" --replicas="$r"
done
for a in cpu mem io; do
    kubectl -n poi rollout status "${KIND[$a]}/poi-$a" --timeout=300s >/dev/null
done
sleep 30   # pods removidos pela redução de réplicas terminam (terminationGracePeriod)

if [ "$cenario" != ref ]; then
    kubectl apply -f "k8s/autoscaling/${ARQ[$cenario]}.yaml" -l "app.kubernetes.io/name=poi-$app"
fi

echo "cenário $app/$cenario pronto em $(date -u +%FT%TZ)"
kubectl -n poi get pods -o custom-columns='POD:.metadata.name,STATUS:.status.phase,CPU_REQ:.spec.containers[0].resources.requests.cpu,CPU_LIM:.spec.containers[0].resources.limits.cpu,MEM_REQ:.spec.containers[0].resources.requests.memory,MEM_LIM:.spec.containers[0].resources.limits.memory'
kubectl -n poi get hpa,vpa 2>/dev/null || true
