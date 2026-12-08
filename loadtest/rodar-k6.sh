#!/usr/bin/env bash
# Roda na VM de carga. Executa o k6 e registra, em paralelo, o uso de CPU e memória do próprio gerador
# (vmstat a cada 5 s), para conferir que o gargalo não está nele.
#
#   loadtest/rodar-k6.sh DIR_SAIDA APP REF [PERFIL]
#
# Saídas em DIR_SAIDA: k6.csv.gz (uma linha por métrica de cada requisição), resumo.json, k6.log,
# gerador-vmstat.txt e FIM (criado ao terminar, com o código de saída do k6).
set -uo pipefail

out=$1 app=$2 ref=$3 perfil=${4:-degraus}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$out"
rm -f "$out/FIM"

vmstat -n -t 5 >"$out/gerador-vmstat.txt" &
vm=$!

k6 run --quiet --no-color -e APP="$app" -e REF="$ref" -e PERFIL="$perfil" -e OUT="$out" \
    --out "csv=$out/k6.csv.gz" "$here/carga.js" >"$out/k6.log" 2>&1
rc=$?

kill "$vm" 2>/dev/null
echo "$rc" >"$out/FIM"
tail -1 "$out/k6.log"
exit "$rc"
