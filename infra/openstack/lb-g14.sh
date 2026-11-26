#!/usr/bin/env bash
# Load balancer do OpenStack (Octavia) para a Atividade 5, grupo 14.
# Só cria/apaga recursos com prefixo g14-. O LB "poi-atividades" é compartilhado e há DOIS LBs com esse
# nome no projeto: usamos o UUID do que está ACTIVE e tem o IP flutuante 150.165.85.77.
#
#   source ~/Provisionamento-openrc.sh     # credenciais fora do repositório
#   ./infra/openstack/lb-g14.sh status     # só leitura
#   ./infra/openstack/lb-g14.sh create     # listener + pool + membro + health monitor por app
#   ./infra/openstack/lb-g14.sh delete     # apaga só os recursos g14-* criados por "create"
#   ./infra/openstack/lb-g14.sh cleanup-a4 # (uma vez) apaga as sobras da Atividade 4 do grupo 14
#
# Para cada app:  LB:1400x (TCP) → pool g14-<app>-pool (ROUND_ROBIN, TCP)
#                  → membro 10.5.11.212:800x (porta publicada pelo minikube --ports → NodePort 3000x)
#                  → health monitor TCP (delay 10 s, timeout 5 s, 3 falhas para DOWN, 3 sucessos para UP)
set -euo pipefail

LB=57c2b14a-b746-4f34-8719-d0627e409609          # poi-atividades, VIP 10.5.8.242, FIP 150.165.85.77
SUBNET=17de9c72-e5dc-4da0-ae0a-013f7e42400e      # provider-sub 10.5.8.0/22
MEMBER_IP=${MEMBER_IP:-10.5.11.212}              # IP interno da vm-k8s-grupo-14
# app  porta-no-LB  porta-na-VM
APPS=("cpu 14001 8001" "mem 14002 8002" "io 14003 8003")

wait_lb() {   # o Octavia recusa (409) mudanças enquanto o LB está PENDING_*
    local s
    for _ in $(seq 1 120); do
        s=$(openstack loadbalancer show "$LB" -f value -c provisioning_status)
        [ "$s" = ACTIVE ] && return 0
        [ "$s" = ERROR ] && { echo "LB em ERROR" >&2; return 1; }
        sleep 2
    done
    echo "timeout esperando o LB ficar ACTIVE (último: $s)" >&2; return 1
}

status() {
    openstack loadbalancer show "$LB" -f value -c name -c vip_address -c provisioning_status -c operating_status | paste -sd' '
    for spec in "${APPS[@]}"; do
        read -r app lbport port <<<"$spec"
        echo "== g14-$app (LB:$lbport → $MEMBER_IP:$port)"
        openstack loadbalancer listener show "g14-$app" -f value -c protocol -c protocol_port -c provisioning_status -c operating_status 2>/dev/null | paste -sd' ' || echo "  (listener não existe)"
        openstack loadbalancer member list "g14-$app-pool" -f value -c name -c address -c protocol_port -c operating_status 2>/dev/null || true
        openstack loadbalancer healthmonitor show "g14-$app-hm" -f value -c type -c delay -c timeout -c max_retries -c max_retries_down -c operating_status 2>/dev/null | paste -sd' ' || true
    done
}

create() {
    for spec in "${APPS[@]}"; do
        read -r app lbport port <<<"$spec"
        echo "== g14-$app: LB:$lbport → $MEMBER_IP:$port"
        wait_lb
        lid=$(openstack loadbalancer listener create --name "g14-$app" --protocol TCP --protocol-port "$lbport" \
                  --description "Atividade 5 grupo 14: $app-bound" -f value -c id "$LB")
        wait_lb
        pid=$(openstack loadbalancer pool create --name "g14-$app-pool" --listener "$lid" --protocol TCP \
                  --lb-algorithm ROUND_ROBIN -f value -c id)
        wait_lb
        openstack loadbalancer member create --name "g14-$app-vm" --address "$MEMBER_IP" --subnet-id "$SUBNET" \
            --protocol-port "$port" -f value -c id "$pid"
        wait_lb
        openstack loadbalancer healthmonitor create --name "g14-$app-hm" --type TCP --delay 10 --timeout 5 \
            --max-retries 3 --max-retries-down 3 -f value -c id "$pid"
    done
    wait_lb
    status
}

delete() {   # ordem: health monitor → pool (leva os membros) → listener
    for spec in "${APPS[@]}"; do
        read -r app _ _ <<<"$spec"
        for kind_name in "healthmonitor g14-$app-hm" "pool g14-$app-pool" "listener g14-$app"; do
            read -r kind name <<<"$kind_name"
            case "$name" in g14-*) ;; *) echo "recusado: $name não tem prefixo g14-" >&2; exit 1 ;; esac
            if openstack loadbalancer "$kind" show "$name" >/dev/null 2>&1; then
                wait_lb; echo "apagando $kind $name"; openstack loadbalancer "$kind" delete "$name"
            fi
        done
    done
    wait_lb
}

# Sobras da Atividade 4 do grupo 14 (criadas em 2026-10-29, membros na VM antiga 10.5.10.184, que não
# existe mais). Executado uma vez em 2026-11-27, antes do "create". Cada UUID é conferido: o nome do
# recurso tem de conter "grupo14", senão o script aborta sem apagar nada daquele ponto em diante.
A4_HMS=(d4199d84-5daf-47c9-9ab7-64b134bf6bdb af90d5d8-06eb-45a9-9d20-a2095ed4c549
        012a6ea9-f534-441c-b859-c6c10a33fd35 ce2ec163-46e0-49d7-ae9b-fa00555d7e7a)
A4_POOLS=(07ee17d2-1382-44e2-914c-a971b3755008 f2ea6bbe-c3dc-4cff-9da0-2e7c259601fd
          08ea5359-6a7d-4720-b057-a5d328d58752 bc075db5-3aea-482b-911e-e1439c74b2fd)
A4_LISTENERS=(4402b1de-d8d0-491d-99eb-1df9f0783cf5 e2bba6c0-2797-400c-838c-5ef81aa0deaf
              386f6cdf-9dae-4e4c-b0fd-0a64bea91125 db364b85-4776-4c3b-a446-cfc75b34d6e9)

delete_checked() {   # tipo uuid
    local kind=$1 id=$2 name
    if ! name=$(openstack loadbalancer "$kind" show "$id" -f value -c name 2>/dev/null); then
        echo "$kind $id não existe (já apagado?)"; return 0
    fi
    case "$name" in
        *grupo14*) ;;
        *) echo "ABORTADO: $kind $id chama-se '$name' (sem 'grupo14')" >&2; exit 1 ;;
    esac
    wait_lb
    echo "apagando $kind $name ($id)"
    openstack loadbalancer "$kind" delete "$id"
}

cleanup_a4() {   # ordem: health monitors → pools (levam os membros) → listeners
    for id in "${A4_HMS[@]}"; do delete_checked healthmonitor "$id"; done
    for id in "${A4_POOLS[@]}"; do delete_checked pool "$id"; done
    for id in "${A4_LISTENERS[@]}"; do delete_checked listener "$id"; done
    wait_lb
}

case "${1:-status}" in
    status) status ;;
    create) create ;;
    delete) delete ;;
    cleanup-a4) cleanup_a4 ;;
    *) echo "uso: $0 status|create|delete|cleanup-a4" >&2; exit 2 ;;
esac
