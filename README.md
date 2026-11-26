# poi-kubernetes

Atividade 5 de Provisionamento e Operação de Infraestruturas (UFCG/LSD), grupo 14. As três apps das Atividades 2 e 4 (cpu-bound, memory-bound e io-bound; FastAPI + uvicorn) rodam em Kubernetes, com Minikube numa VM da Cloud do LSD, e são acessadas de fora pelo Load Balancer do OpenStack.

| App | Workload | Imagem | Pod | NodePort | VM | Load balancer |
|---|---|---|---|---|---|---|
| cpu-bound | Deployment, 2 réplicas | `lucassousapereira/poi-cpu:1.0` | 8001 | 30001 | 8001 | http://150.165.85.77:14001 |
| memory-bound | Deployment, 2 réplicas | `lucassousapereira/poi-mem:1.0` | 8002 | 30002 | 8002 | http://150.165.85.77:14002 |
| io-bound | StatefulSet, 2 réplicas, PVC 1Gi por pod | `lucassousapereira/poi-io:1.0` | 8003 | 30003 | 8003 | http://150.165.85.77:14003 |

```bash
curl http://150.165.85.77:14001/work?iterations=100000
curl "http://150.165.85.77:14002/work?size_mb=128&passes=4&hold_ms=400"
curl http://150.165.85.77:14003/work?size_kb=1024
./scripts/verify.sh 150.165.85.77 14001 14002 14003     # /health e /work das três
```

## Arquitetura

```
                     cliente (fora da cloud)
                              │  TCP 14001 / 14002 / 14003
                              ▼
  ┌─────────────────────────────────────────────────────────────────┐
  │ Octavia LB "poi-atividades" (compartilhado)                     │
  │ FIP 150.165.85.77, VIP 10.5.8.242                               │
  │ listeners g14-cpu/mem/io → pools g14-*-pool (health monitor TCP)│
  └───────────────────────────────┬─────────────────────────────────┘
                                  │  membros 10.5.11.212:8001 / 8002 / 8003
                                  ▼
  ┌─────────────────────────────────────────────────────────────────┐
  │ VM vm-k8s-grupo-14 (Ubuntu 24.04, 4 vCPU, 8 GB, sem swap)       │
  │ IP 10.5.11.212, FIP 150.165.85.85, security group grupo14-sg    │
  │                                                                 │
  │  Docker ─ container "minikube" (--ports 8001→30001, 8002→30002, │
  │  │        8003→30003; limite 4 CPU / 6 GiB)                     │
  │  ▼                                                              │
  │  nó Kubernetes v1.37.0 (192.168.49.2), namespace poi            │
  │   Service NodePort poi-cpu :30001 → Deployment poi-cpu  (2 pods)│
  │   Service NodePort poi-mem :30002 → Deployment poi-mem  (2 pods)│
  │   Service NodePort poi-io  :30003 → StatefulSet poi-io  (2 pods)│
  │                                     └ PVC data-poi-io-{0,1}     │
  │                                       (hostpath, ext4 da VM)    │
  │  systemd: poi-minikube.service religa o cluster após reboot     │
  └─────────────────────────────────────────────────────────────────┘
```

## Documentação

1. [Criação da VM](docs/01-vm.md): painel, CLI equivalente, security group e histórico do IP flutuante.
2. [Cluster](docs/02-cluster.md): Docker e Minikube, flags e reboot (unit systemd e teste real).
3. [Deploy](docs/03-deploy.md): manifestos, workers, volume da io-bound (investigação do tmpfs).
4. [Exposição externa](docs/04-exposicao.md): comparação das opções e `--ports` com NodePort.
5. [Load balancer](docs/05-load-balancer.md): listeners, pools, membros e health monitors `g14-*`; CLI e painel.
6. [Verificação](docs/06-verificacao.md): roteiro de comandos da apresentação.
7. [Justificativas](docs/07-justificativas.md): workloads, réplicas, recursos (conta de memória), probes.

Saídas reais de cada etapa: [docs/evidencias/](docs/evidencias/).

## Repositório

| Caminho | Conteúdo |
|---|---|
| [`infra/install-docker-minikube.sh`](infra/install-docker-minikube.sh) | instala Docker, minikube e kubectl na VM (idempotente) |
| [`infra/minikube-start.sh`](infra/minikube-start.sh) | `minikube start` com as flags do cluster |
| [`infra/systemd/poi-minikube.service`](infra/systemd/poi-minikube.service) | religa o cluster no boot e o desliga limpo no shutdown |
| [`infra/openstack/lb-g14.sh`](infra/openstack/lb-g14.sh) | `status` / `create` / `delete` dos recursos `g14-*` no LB |
| [`k8s/`](k8s/) | namespace, ConfigMaps, Deployments, StatefulSet, Services: `kubectl apply -k k8s/` |
| [`apps/`](apps/) | código das apps, Dockerfiles e entrypoint, cópia de [poi_experimentos@a5e7269](apps/ORIGEM.md) |
| [`scripts/verify.sh`](scripts/verify.sh) | testa `/health` e `/work` das três apps num host e em três portas |

Do zero, numa VM Ubuntu 24.04:

```bash
git clone https://github.com/jhenriwue/poi-kubernetes ~/poi-kubernetes && cd ~/poi-kubernetes
./infra/install-docker-minikube.sh
exit                                   # entre de novo no SSH (grupo docker) e: cd ~/poi-kubernetes
./infra/minikube-start.sh
kubectl apply -k k8s/
sudo cp infra/systemd/poi-minikube.service /etc/systemd/system/ && sudo systemctl daemon-reload && sudo systemctl enable poi-minikube
./scripts/verify.sh
```

A unit espera o repositório em `/home/ubuntu/poi-kubernetes` (o `ExecStart`).

Credenciais (openrc, chaves SSH, kubeconfig) não fazem parte do repositório (ver [`.gitignore`](.gitignore)).
