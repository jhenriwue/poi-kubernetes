# poi-kubernetes

Atividade 5 de Provisionamento e Operação de Infraestruturas (UFCG/LSD), grupo 14. As três apps das Atividades 2 e 4 (cpu-bound, memory-bound e io-bound; FastAPI + uvicorn) rodam em Kubernetes, com Minikube numa VM da Cloud do LSD, e são acessadas de fora pelo Load Balancer do OpenStack.

- **5.1**: cluster, deploy das três apps e exposição pelo load balancer (este README até [Repositório](#repositório)).
- **5.2**: provisionamento automático com HPA e VPA, testes de carga e comparação ([seção 5.2](#atividade-52-provisionamento-automático-com-hpa-e-vpa)).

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
6. [Verificação](docs/06-verificacao.md): roteiro de comandos da apresentação da 5.1.
7. [Justificativas](docs/07-justificativas.md): workloads, réplicas, recursos (conta de memória), probes.
8. [Demonstração da 5.2](docs/08-demonstracao-5.2.md): roteiro da apresentação de HPA e VPA, com tempos de um ensaio.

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

---

## Atividade 5.2: provisionamento automático com HPA e VPA

O cluster da 5.1 recebeu o metrics-server com coleta a cada 15 s e o Vertical Pod Autoscaler 1.8.1. Cada app tem duas políticas de HPA e duas de VPA. As 15 combinações (3 apps × referência, HPA 1, HPA 2, VPA 1 e VPA 2) passaram por um teste de carga de 16 minutos em degraus, gerado por k6 numa segunda VM.

```
  computador local ── scripts/experimento.sh (SSH) ──┬──────────────────────────────┐
                                                     ▼                              ▼
  vm-carga-grupo-14 (10.5.9.15, 1 vCPU)        vm-k8s-grupo-14 (cluster da 5.1)
  k6 ── HTTP ──► LB 150.165.85.77:1400x ──►    metrics-server (15 s), VPA (recommender,
  loadtest/rodar-k6.sh                         updater, admission-controller), HPA/VPA
  (k6.csv.gz, vmstat do gerador)               scripts/coletor.py (pods, HPA, VPA, nó a cada 5 s)
```

### Políticas

| | Política 1 | Política 2 |
|---|---|---|
| **HPA** ([`hpa-1`](k8s/autoscaling/hpa-1-conservadora.yaml) / [`hpa-2`](k8s/autoscaling/hpa-2-agressiva.yaml)) | conservadora: 80% de CPU (memory-bound: 75% de memória); +1 pod a cada 60 s após 60 s de estabilização; −1 pod a cada 60 s após 300 s | agressiva: 50% de CPU (memory-bound: 50% de memória ou 200% de CPU); dobra ou +2 pods a cada 15 s, sem estabilização; redução após 60 s |
| **VPA** ([`vpa-1`](k8s/autoscaling/vpa-1-recreate.yaml) / [`vpa-2`](k8s/autoscaling/vpa-2-inplace.yaml)) | modo `Recreate`: cada mudança recria o pod | modo `InPlaceOrRecreate`: redimensiona o pod em execução quando possível |

Réplicas: de 1 a 4 (memory-bound: de 1 a 3). Limites do VPA por app (requests): cpu-bound 100m–1200m e 64Mi–256Mi; memory-bound 50m–300m e 256Mi–1536Mi; io-bound 100m–600m e 64Mi–256Mi. O VPA vem ajustado para históricos de dias. Para reagir num teste de 16 minutos, o recommender e o updater foram configurados com intervalo de 15 s e meia-vida dos histogramas de 5 min ([`infra/vpa/*-patch.json`](infra/vpa/)).

### Carga e cenários

Os testes usam [`loadtest/carga.js`](loadtest/carga.js) (`ramping-arrival-rate`, *timeout* de 30 s): a demanda é a mesma em todos os cenários, e o efeito de cada política aparece na latência e na demanda não atendida. A REF de cada app vem de um piloto em rampa com 2 réplicas fixas.

| Degrau (min) | ocioso (0–2) | baixa (2–5) | média (5–8) | alta (8–11) | pico (11–14) | descida (14–16) |
|---|---|---|---|---|---|---|
| fração da REF | 0,1 | 0,25 | 0,5 | 1,0 | 1,5 | 0,25 |
| cpu-bound e memory-bound (REF 15) | 2 req/s | 4 | 8 | 15 | 23 | 4 |
| io-bound (REF 10) | 1 req/s | 3 | 5 | 10 | 15 | 3 |

Referência e VPA começam com 2 réplicas; os HPAs, com 1. Antes de cada execução, [`scripts/cenario.sh`](scripts/cenario.sh) remove HPAs, VPAs e checkpoints, reinicia o recommender (nos cenários com VPA), recria os pods das três apps com os recursos originais e aplica a política só na app testada.

### Resultados

Demanda não atendida (erros + requisições que o k6 não chegou a enviar), no pico e no teste inteiro:

| App | Referência | HPA 1 | HPA 2 | VPA 1 | VPA 2 |
|---|---|---|---|---|---|
| cpu-bound: pico / teste | 35,4% / 15,1% | 0,1% / 0,0% | 0% / 0% | 0% / 0,6% | 36,0% / 15,3% |
| memory-bound: pico / teste | 2,5% / 1,1% | 51% / 32% | 0% / 0% | 47% / 34% | 37% / 25% |
| io-bound: pico / teste | 3,4% / 1,6% | 40% / 18% | 45% / 24% | 46% / 20% | 1,6% / 0,8% |

![Demanda não atendida e recursos reservados por cenário](docs/graficos/sintese.png)

- **cpu-bound**: CPU é o gargalo e a métrica observada. Os dois HPAs e o VPA 1 atenderam o pico. O VPA 2 ficou igual à referência, porque o uvicorn define o número de workers quando o pod inicia: a CPU acrescentada sem recriar o pod não foi usada.
- **memory-bound**: o HPA 1, só por memória, não escalou (o uso não chegou a 75% do request). O HPA 2, que também olha a CPU, atendeu tudo com 3 réplicas. Os VPAs sofreram com o mínimo de 256Mi (limit = request), que causou encerramentos por falta de memória.
- **io-bound**: o gargalo é o disco, que nenhuma política observa. Os HPAs não escalaram, e o VPA 1 recriou os pods no meio do pico. O VPA 2 teve o melhor resultado, com metade da CPU da referência.

Cada cenário foi executado uma vez. A análise completa está no relatório entregue; os dados de cada execução estão em [`resultados/`](resultados/), e os gráficos e tabelas, em [`docs/graficos/`](docs/graficos/) (`resumo.csv` por degrau, `sintese.csv` por cenário).

### Arquivos da 5.2

| Caminho | Conteúdo |
|---|---|
| [`infra/minikube-start.sh`](infra/minikube-start.sh) | também ajusta o metrics-server para `--metric-resolution=15s` |
| [`infra/vpa/install-vpa.sh`](infra/vpa/install-vpa.sh) | instala o VPA 1.8.1 (`hack/vpa-up.sh`, tag fixa) e aplica os patches do recommender e do updater |
| [`infra/carga/install-k6.sh`](infra/carga/install-k6.sh) | instala o k6 e ajusta limites de conexões na VM de carga |
| [`k8s/autoscaling/`](k8s/autoscaling/) | as quatro políticas, com um objeto por app (selecionado pelo rótulo `app.kubernetes.io/name`) |
| [`loadtest/carga.js`](loadtest/carga.js) | perfis `degraus` (experimento), `rampa` (piloto) e `demo` (6 min, apresentação) |
| [`loadtest/rodar-k6.sh`](loadtest/rodar-k6.sh) | roda o k6 e registra o uso de CPU e memória do gerador (vmstat) |
| [`scripts/experimento.sh`](scripts/experimento.sh) | conduz uma execução: preparação, coletor, k6, prints por degrau, coleta pós-carga e cópia dos dados |
| [`scripts/cenario.sh`](scripts/cenario.sh) | prepara o cluster para um cenário |
| [`scripts/coletor.py`](scripts/coletor.py) | grava pods, HPAs, VPAs e nó a cada 5 s |
| [`scripts/estado.sh`](scripts/estado.sh) | pods com requests/limits atuais, consumo e estado dos HPAs/VPAs |
| [`scripts/print.sh`](scripts/print.sh), [`print_terminal.py`](scripts/print_terminal.py), [`recortar_print.py`](scripts/recortar_print.py) | registram saídas de comandos como imagem em [`docs/prints/`](docs/prints/) |
| [`analise/analise.py`](analise/analise.py) | gera os gráficos e as tabelas de [`docs/graficos/`](docs/graficos/) |
| [`docs/08-demonstracao-5.2.md`](docs/08-demonstracao-5.2.md) | roteiro da demonstração em sala |

### Reproduzir

```bash
# VM do cluster (depois da 5.1)
./infra/minikube-start.sh                 # metrics-server a cada 15 s
./infra/vpa/install-vpa.sh

# VM de carga
./infra/carga/install-k6.sh

# computador local (chave SSH grupo14-key na raiz, fora do Git)
for app in cpu mem; do scripts/experimento.sh $app ref 20 rampa; done   # pilotos: rampa até 3 × estimativa
scripts/experimento.sh io ref 10 rampa
for app in cpu mem io; do
  ref=$([ $app = io ] && echo 10 || echo 15)
  for c in ref hpa-1 hpa-2 vpa-1 vpa-2; do scripts/experimento.sh $app $c $ref; done
done
pip install -r analise/requirements.txt && python analise/analise.py
```

Cada execução leva cerca de 23 minutos. Não altere os scripts nas VMs enquanto uma execução estiver em andamento.
