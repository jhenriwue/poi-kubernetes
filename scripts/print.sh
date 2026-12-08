#!/usr/bin/env bash
# Executa um comando numa das VMs e registra o passo: saída em docs/prints/NOME.txt e imagem em
# docs/prints/NOME.png (scripts/print_terminal.py). Roda no computador local, que acessa as VMs por SSH.
#
#   scripts/print.sh cluster NOME 'kubectl -n poi get pods'
#   scripts/print.sh carga   NOME 'k6 version'
#
# A VM de carga não tem IP flutuante: o acesso passa pela VM do cluster (ProxyCommand).
set -uo pipefail

RAIZ=$(cd "$(dirname "$0")/.." && pwd)
CHAVE=${CHAVE:-$RAIZ/grupo14-key}
CLUSTER=ubuntu@150.165.85.85
CARGA=ubuntu@10.5.9.15
PY=${PY:-python}

alvo=$1 nome=$2 cmd=$3
mkdir -p "$RAIZ/docs/prints"
case "$alvo" in
    cluster) prompt='ubuntu@vm-k8s-grupo-14:~/poi-kubernetes$'
             ssh -i "$CHAVE" -o BatchMode=yes "$CLUSTER" "cd ~/poi-kubernetes && $cmd" >"$RAIZ/docs/prints/$nome.txt" 2>&1 ;;
    carga)   prompt='ubuntu@vm-carga-grupo-14:~/poi-kubernetes$'
             ssh -i "$CHAVE" -o BatchMode=yes -o "ProxyCommand=ssh -i $CHAVE -o BatchMode=yes -W %h:%p $CLUSTER" \
                 "$CARGA" "cd ~/poi-kubernetes && $cmd" >"$RAIZ/docs/prints/$nome.txt" 2>&1 ;;
    local)   prompt='$'
             (cd "$RAIZ" && bash -c "$cmd") >"$RAIZ/docs/prints/$nome.txt" 2>&1 ;;
    *) echo "alvo: cluster | carga | local" >&2; exit 2 ;;
esac
status=$?
"$PY" "$RAIZ/scripts/print_terminal.py" "$RAIZ/docs/prints/$nome.txt" "$RAIZ/docs/prints/$nome.png" \
    --prompt "$prompt" --cmd "$cmd" --titulo "$nome"
cat "$RAIZ/docs/prints/$nome.txt"
exit $status
