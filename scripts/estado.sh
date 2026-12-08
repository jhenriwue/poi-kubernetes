#!/usr/bin/env bash
# Estado das apps durante os testes: pods com requests/limits atuais, consumo medido, HPAs e VPAs.
kubectl -n poi get pods -o custom-columns='POD:.metadata.name,STATUS:.status.phase,READY:.status.containerStatuses[0].ready,CPU_REQ:.spec.containers[0].resources.requests.cpu,CPU_LIM:.spec.containers[0].resources.limits.cpu,MEM_REQ:.spec.containers[0].resources.requests.memory,MEM_LIM:.spec.containers[0].resources.limits.memory,RESTARTS:.status.containerStatuses[0].restartCount'
echo
kubectl -n poi top pods 2>/dev/null
if [ -n "$(kubectl -n poi get hpa -o name 2>/dev/null)" ]; then echo; kubectl -n poi get hpa; fi
if [ -n "$(kubectl -n poi get vpa -o name 2>/dev/null)" ]; then echo; kubectl -n poi get vpa; fi
