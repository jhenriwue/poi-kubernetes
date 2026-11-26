# 4. Exposição externa

## O problema

Com o driver docker, o nó do Minikube é um container com IP próprio (192.168.49.2) numa bridge Docker interna da VM. Um Service NodePort escuta nesse IP, não na interface `ens3` da VM (10.5.11.212). O LB do OpenStack só alcança a VM, então não chega aos NodePorts.

O objetivo é ter três portas na VM, uma por app, que sirvam de membros dos pools do LB. As portas 8001 a 8003 já estão liberadas no `grupo14-sg`.

## Opções comparadas

| Opção | Robustez | Após reboot | Simplicidade | Problema |
|---|---|---|---|---|
| **`minikube start --ports` + NodePort fixo** (escolhida) | Alta: o próprio Docker publica a porta (DNAT no kernel e docker-proxy), sem processo extra. O kube-proxy balanceia entre os pods. | Volta com o `minikube start` da unit. O mapeamento fica gravado no container do nó. | Alta: uma flag e `nodePort` fixo no Service. | Só é definido na **criação** do cluster: mudar de porta exige `minikube delete`. |
| Ingress (ingress-nginx) + porta da VM | Média: mais um componente (~150 MB) e rewrite de caminho (`/cpu/work` → `/work`), porque as apps servem na raiz. | Igual | Baixa | Ainda precisa publicar uma porta da VM com `--ports`. O LB precisaria de 3 listeners na mesma porta ou de L7 policies. |
| Driver `none` | Alta na rede: NodePorts direto na `ens3` | `minikube start` | Baixa: sudo, cri-dockerd, plugins de CNI, crictl, conntrack. Instala o Kubernetes no próprio Ubuntu. | A documentação do Minikube desaconselha esse uso, e ele mexe no sistema da VM. |
| `kubectl port-forward` / `minikube tunnel` | Baixa: `port-forward` é um processo em user-space, preso a um pod (não balanceia) e cai quando o pod reinicia. O `tunnel`, com driver docker no Linux, cria rotas só locais e exige sudo. | Precisaria de systemd com retry | Média | Frágil para um serviço permanente. |
| Proxy reverso na VM (nginx/HAProxy → 192.168.49.2:3000x) | Alta | Serviço systemd | Média: mais um pacote e uma config | Salto extra; depende do IP do nó (fixável com `--static-ip`). Fica como plano B. |

## Como ficou

```
cliente ──► VM 10.5.11.212:8001 ──(docker publish)──► nó 192.168.49.2:30001 ──(kube-proxy)──► pod poi-cpu-…:8001
            VM 10.5.11.212:8002 ─────────────────────► nó 192.168.49.2:30002 ─────────────────► pod poi-mem-…:8002
            VM 10.5.11.212:8003 ─────────────────────► nó 192.168.49.2:30003 ─────────────────► pod poi-io-N:8003
```

- `minikube start --ports=8001:30001,8002:30002,8003:30003` ([`infra/minikube-start.sh`](../infra/minikube-start.sh)) vira `docker run --publish 8001:30001 …` no container do nó, em `0.0.0.0` e `[::]`.
- Os Services têm `type: NodePort` com `nodePort: 30001/30002/30003` fixos, dentro do intervalo padrão 30000-32767.
- O `externalTrafficPolicy` é o padrão (`Cluster`): o kube-proxy distribui as conexões entre as 2 réplicas de cada app.
- Se nenhum pod estiver ready, o kube-proxy rejeita a conexão no NodePort. É isso que faz o health monitor TCP do LB acompanhar a readiness dos pods ([05-load-balancer.md](05-load-balancer.md)).
- As portas publicadas pelo Docker não passam pelo ufw da VM. Quem filtra o acesso é o security group do OpenStack.

## Conferência

```bash
# na VM
docker ps --format '{{.Ports}}' | tr ',' '\n' | grep 300     # 0.0.0.0:8001->30001/tcp …
kubectl -n poi get svc                                       # 8001:30001/TCP, 8002:30002/TCP, 8003:30003/TCP
./scripts/verify.sh 10.5.11.212

# de fora (qualquer máquina com acesso à rede da UFCG/LSD)
./scripts/verify.sh 150.165.85.85
curl http://150.165.85.85:8001/health
```

Saída de fora, pelo IP flutuante da VM ([evidencias/05-externo-memoria.txt](evidencias/05-externo-memoria.txt)):

```
# 150.165.85.85  cpu:8001  mem:8002  io:8003
OK    cpu/health  0.033s  {"status":"ok","app":"cpu-bound","pid":1,"cpus":4}
OK    cpu/work    0.114s  {"iterations":100000,"digest":"34393940dc86f3df","service_ms":86.329,"pid":1}
OK    mem/health  0.027s  {"status":"ok","app":"memory-bound","pid":1,"cpus":4,"max_inflight_per_worker":8}
OK    mem/work    0.432s  {"size_mb":128,"passes":4,"hold_ms":400,"checksum":65536,"service_ms":402.395,…,"rss_held_mb":128.0,"pid":1}
OK    io/health   0.027s  {"status":"ok","app":"io-bound","pid":1,"cpus":4,"max_inflight_per_worker":8,"data_dir":"/var/tmp/poi-io"}
OK    io/work     0.216s  {"size_kb":1024,"ok":true,…,"disk_read_kb":1024,"disk_write_kb":1024,"pid":1}
```

> **[PRINT]** `curl` de fora em `150.165.85.85:8001/health`, `:8002/health` e `:8003/health`.
