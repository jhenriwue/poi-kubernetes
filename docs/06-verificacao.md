# 6. Verificação (roteiro da apresentação)

Comandos na ordem da demonstração. Cada um traz a saída esperada; as saídas completas estão em [`evidencias/`](evidencias/).

## Cluster (na VM)

```bash
ssh -i ~/.ssh/grupo14-key ubuntu@150.165.85.85
systemctl status poi-minikube --no-pager | head -3   # enabled; active (exited)
minikube status                                      # host/kubelet/apiserver: Running
kubectl get nodes -o wide                            # minikube Ready v1.37.0 192.168.49.2
kubectl -n poi get deploy,sts,pods,svc,pvc -o wide   # 2/2 poi-cpu, 2/2 poi-mem, 2/2 poi-io; NodePort 30001-30003; PVCs Bound
kubectl top pods -n poi                              # ~33-45 Mi por pod em repouso
kubectl describe node minikube | grep -A6 'Allocated resources'
docker ps --format '{{.Names}} {{.Ports}}'           # 0.0.0.0:8001->30001/tcp …
```

## Deploy

```bash
cd ~/poi-kubernetes
kubectl apply -k k8s/                                # tudo "unchanged"
for p in $(kubectl -n poi get pods -o name); do kubectl -n poi logs $p | grep poi-entrypoint; done   # 1 worker cada
kubectl -n poi exec poi-io-0 -- findmnt -T /var/tmp/poi-io -o TARGET,SOURCE,FSTYPE                  # ext4 (/dev/vda1)
```

## Acesso

```bash
./scripts/verify.sh 10.5.11.212                          # na VM: IP interno, o que o LB usa
./scripts/verify.sh 150.165.85.85                        # de fora: IP flutuante da VM
./scripts/verify.sh 150.165.85.77 14001 14002 14003      # de fora: load balancer
```

Saída esperada: seis linhas `OK` em cada execução; na io-bound, `"ok":true` e `"disk_write_kb":1024`.

## Load balancer

```bash
source ~/Provisionamento-openrc.sh
./infra/openstack/lb-g14.sh status    # g14-cpu/mem/io: listener ACTIVE, membro ONLINE, monitor TCP ONLINE
```

## Demonstrações opcionais

```bash
# readiness + health monitor: sem pods, o NodePort recusa a conexão e o LB tira o membro (~30 s)
kubectl -n poi scale deploy/poi-cpu --replicas=0
curl -m 3 http://150.165.85.77:14001/health        # falha
kubectl -n poi scale deploy/poi-cpu --replicas=2   # volta em ~30-60 s

# auto-recuperação: o Deployment recria o pod apagado
kubectl -n poi delete pod -l app.kubernetes.io/name=poi-mem --wait=false
kubectl -n poi get pods -w

# StatefulSet: o pod recriado volta com o mesmo nome e o mesmo PVC
kubectl -n poi delete pod poi-io-1
kubectl -n poi get pod poi-io-1 -o jsonpath='{.spec.volumes[?(@.name=="data")].persistentVolumeClaim.claimName}{"\n"}'   # data-poi-io-1
```

> **[PRINT]** `./scripts/verify.sh 150.165.85.77 14001 14002 14003` rodando de fora.
