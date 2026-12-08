#!/usr/bin/env bash
# Conduz uma execução completa de um cenário (roda no computador local, que acessa as duas VMs):
#   1. prepara o cluster (scripts/cenario.sh) e registra o estado inicial;
#   2. inicia o coletor na VM do cluster e o k6 na VM de carga;
#   3. registra prints no fim de cada degrau de carga (pods, HPA, VPA) e, no pico, o describe do HPA/VPA;
#   4. depois do k6, continua coletando por POS segundos (redução de réplicas/recursos sem carga);
#   5. copia os dados das duas VMs para resultados/APP-CENARIO/.
#
#   scripts/experimento.sh APP CENARIO REF [PERFIL]
#   ex.: scripts/experimento.sh cpu hpa-1 20
set -uo pipefail

app=$1 cenario=$2 ref=$3 perfil=${4:-degraus}
POS=${POS:-180}
RAIZ=$(cd "$(dirname "$0")/.." && pwd)
CHAVE=$RAIZ/grupo14-key
CLUSTER=ubuntu@150.165.85.85
CARGA=ubuntu@10.5.9.15
run="$app-$cenario"
[ "$perfil" = degraus ] || run="$run-$perfil"
remoto="resultados/$run"
local_dir="$RAIZ/resultados/$run"

c() { ssh -i "$CHAVE" -o BatchMode=yes -o ServerAliveInterval=30 "$CLUSTER" "cd ~/poi-kubernetes || exit 1; $*"; }
g() { ssh -i "$CHAVE" -o BatchMode=yes -o ServerAliveInterval=30 \
        -o "ProxyCommand=ssh -i $CHAVE -o BatchMode=yes -W %h:%p $CLUSTER" "$CARGA" "cd ~/poi-kubernetes || exit 1; $*"; }
p() { bash "$RAIZ/scripts/print.sh" cluster "$run-$1" "$2" >/dev/null 2>&1 || true; }
log() { echo "[$(date +%H:%M:%S)] $run: $*"; }

estado='scripts/estado.sh'

log "preparando cenário"
c "rm -rf $remoto && mkdir -p $remoto && scripts/cenario.sh $app $cenario" | tee "/tmp/$run-cenario.txt" | tail -3
if ! grep -q "pronto em" "/tmp/$run-cenario.txt"; then
    log "ERRO: preparação do cenário falhou; execução abortada"; exit 1
fi
p 00-inicio "$estado"

case "$perfil" in degraus) dur=960 ;; rampa) dur=360 ;; *) dur=960 ;; esac
log "coletor e k6 (${dur}s de carga + ${POS}s sem carga)"
c "setsid nohup python3 scripts/coletor.py $remoto --duracao $((dur + POS + 60)) >$remoto/coletor.log 2>&1 </dev/null &"
g "rm -rf $remoto; mkdir -p $remoto; setsid nohup loadtest/rodar-k6.sh $remoto $app $ref $perfil >$remoto/rodar.log 2>&1 </dev/null &"
inicio=$(date +%s)
sleep 5
if ! g "pgrep -x k6 >/dev/null"; then
    log "ERRO: k6 não iniciou na VM de carga"; g "cat $remoto/rodar.log $remoto/k6.log 2>/dev/null"
    c "pkill -f 'coletor.py $remoto'"; exit 1
fi
log "k6 rodando"

# fim de cada degrau do perfil "degraus" (s desde o início): ocioso, baixa, média, alta, pico, descida
if [ "$perfil" = degraus ]; then
    marcos=(120:01-ocioso 300:02-baixa 480:03-media 660:04-alta 840:05-pico 960:06-descida)
else
    marcos=(360:01-fim-rampa)
fi
for m in "${marcos[@]}"; do
    t=${m%%:*} nome=${m#*:}
    while [ $(( $(date +%s) - inicio )) -lt $((t - 10)) ]; do sleep 5; done
    log "print $nome"
    p "$nome" "$estado"
    # no pico, o detalhe da política em ação: eventos do HPA ou recomendação do VPA
    if [ "$nome" = 05-pico ]; then
        case "$cenario" in
            hpa-*) log "print 05b-describe-hpa"; p 05b-describe-hpa "kubectl -n poi describe hpa poi-$app" ;;
            vpa-*) log "print 05b-describe-vpa"; p 05b-describe-vpa "kubectl -n poi describe vpa poi-$app" ;;
        esac
    fi
done

until g "test -f $remoto/FIM" 2>/dev/null; do sleep 10; done
log "k6 terminou: $(g "tail -1 $remoto/k6.log")"
sleep "$POS"
p 07-pos-carga "$estado"
c "pkill -f 'coletor.py $remoto' || true"

mkdir -p "$local_dir/cluster" "$local_dir/carga"
cp "/tmp/$run-cenario.txt" "$local_dir/cenario.txt"
scp -q -i "$CHAVE" "$CLUSTER:poi-kubernetes/$remoto/*" "$local_dir/cluster/"
scp -q -i "$CHAVE" -o "ProxyCommand=ssh -i $CHAVE -o BatchMode=yes -W %h:%p $CLUSTER" \
    "$CARGA:poi-kubernetes/$remoto/*" "$local_dir/carga/"
log "dados em resultados/$run"
