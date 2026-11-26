#!/usr/bin/env bash
# Load balancer do OpenStack (Octavia) para a Atividade 5, grupo 14.
# Só cria/apaga recursos com prefixo g14-. O LB "poi-atividades" é compartilhado e há DOIS LBs com esse
# nome no projeto: usamos o UUID do que está ACTIVE e tem o IP flutuante 150.165.85.77.
#
#   source ~/Provisionamento-openrc.sh     # credenciais fora do repositório
#   ./infra/openstack/lb-g14.sh status     # só leitura
#   ./infra/openstack/lb-g14.sh create     # listener + pool + membro + health monitor por app
#   ./infra/openstack/lb-g14.sh delete     # apaga só os recursos g14-* criados por "create"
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

case "${1:-status}" in
    status) status ;;
    create) create ;;
    delete) delete ;;
    *) echo "uso: $0 status|create|delete" >&2; exit 2 ;;
esac
