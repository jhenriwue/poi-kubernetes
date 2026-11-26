#!/usr/bin/env bash
# Testa /health e /work das três apps num host e em três portas.
#
#   ./scripts/verify.sh                          # localhost:8001-8003 (na VM, portas publicadas)
#   ./scripts/verify.sh 192.168.49.2 30001 30002 30003   # NodePorts, direto no nó Minikube
#   ./scripts/verify.sh <IP do LB> 14001 14002 14003     # pelo load balancer do OpenStack
#
# Sai com código != 0 se alguma resposta não for HTTP 200 (ou se a io-bound não devolver "ok": true).
set -uo pipefail

HOST=${1:-localhost}
P_CPU=${2:-8001}
P_MEM=${3:-8002}
P_IO=${4:-8003}
TIMEOUT=${TIMEOUT:-30}
fail=0

check() {   # nome url [padrão-obrigatório-no-corpo]
    local name=$1 url=$2 must=${3:-} out code body t
    out=$(curl -sS -m "$TIMEOUT" -w $'\n%{http_code} %{time_total}' "$url" 2>&1)
    code=$(tail -1 <<<"$out" | cut -d' ' -f1)
    t=$(tail -1 <<<"$out" | cut -d' ' -f2)
    body=$(sed '$d' <<<"$out")
    if [ "$code" = 200 ] && { [ -z "$must" ] || grep -q "$must" <<<"$body"; }; then
        printf 'OK    %-10s %6.3fs  %s\n' "$name" "$t" "$body"
    else
        printf 'FALHA %-10s HTTP %s  %s\n' "$name" "${code:-?}" "$body"
        fail=1
    fi
}

echo "# $HOST  cpu:$P_CPU  mem:$P_MEM  io:$P_IO"
check cpu/health "http://$HOST:$P_CPU/health"
check cpu/work   "http://$HOST:$P_CPU/work?iterations=100000"
check mem/health "http://$HOST:$P_MEM/health"
check mem/work   "http://$HOST:$P_MEM/work?size_mb=128&passes=4&hold_ms=400"
check io/health  "http://$HOST:$P_IO/health"
check io/work    "http://$HOST:$P_IO/work?size_kb=1024" '"ok":true'
exit $fail
