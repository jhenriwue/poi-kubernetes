---
title: Infraestrutura Kubernetes
lang: pt-BR
---

**Grupo:** 14 | **Alunos:** João Henrique Simões Ramalho, Lucas Sousa Pereira, Wendell Rafael Oliveira Nascimento | **Matrículas:** no documento entregue

Repositório: <https://github.com/jhenriwue/poi-kubernetes>. As três apps das Atividades 2 e 4 (cpu-bound, memory-bound e io-bound) rodam em Kubernetes (Minikube) numa VM da Cloud do LSD e são acessadas de fora pelo Load Balancer do OpenStack:

| App | Workload | Acesso externo (LB) | VM | NodePort |
|---|---|---|---|---|
| cpu-bound | Deployment, 2 réplicas | http://150.165.85.77:14001 | 8001 | 30001 |
| memory-bound | Deployment, 2 réplicas | http://150.165.85.77:14002 | 8002 | 30002 |
| io-bound | StatefulSet, 2 réplicas + PVC | http://150.165.85.77:14003 | 8003 | 30003 |

# Configuração da VM e ambiente da Cloud

Cloud OpenStack do LSD (https://cloud6.lsd.ufcg.edu.br), projeto **Provisionamento**. O projeto é compartilhado pela turma: só criamos ou alteramos recursos do grupo 14. Detalhes: [docs/01-vm.md](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/01-vm.md).

## Limpeza da Atividade 4

A listagem só de leitura do LB `poi-atividades` mostrou dois pontos:

- **Há dois LBs com esse nome.** O usado é o ACTIVE com IP flutuante 150.165.85.77, UUID `57c2b14a-b746-4f34-8719-d0627e409609`; o outro está em ERROR e não é nosso. Por isso os comandos usam o UUID.
- **As portas 14001-14003 e 2214 estavam ocupadas por sobras do grupo 14 da Atividade 4.** Eram 4 listeners, com pools e health monitors, apontando para 10.5.10.184, a VM antiga, que já não existe.

Apagamos esses recursos pelo UUID. Antes de cada delete, o script confere se o nome contém `grupo14` e espera o LB voltar a `ACTIVE` entre as operações:

```bash
source ~/Provisionamento-openrc.sh
./infra/openstack/lb-g14.sh cleanup-a4
```

Script: [infra/openstack/lb-g14.sh](https://github.com/jhenriwue/poi-kubernetes/blob/main/infra/openstack/lb-g14.sh). Saída: [docs/evidencias/07-lb-cleanup-a4.txt](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/evidencias/07-lb-cleanup-a4.txt).

## Criação da VM

| Recurso | Valor |
|---|---|
| Instância | `vm-k8s-grupo-14` |
| Flavor | `general.large`: 4 vCPU, 8 GB de RAM, sem swap |
| Disco | volume de boot de 20 GB, imagem `ubuntu-24.04` (Ubuntu 24.04.3 LTS) |
| Rede | `provider` 10.5.8.0/22, IP interno **10.5.11.212** |
| IP flutuante | **150.165.85.85** |
| Chave / SG | `grupo14-key` / `grupo14-sg` |

Pelo painel: **Computação → Instâncias → Disparar Instância**, com origem `ubuntu-24.04` ("Criar Novo Volume" de 20 GB), sabor `general.large`, rede `provider`, grupo de segurança `grupo14-sg` e par de chaves `grupo14-key`. Depois, **Associar IP Flutuante** do pool `public`. Equivalente pelo CLI:

```bash
openstack server create vm-k8s-grupo-14 --flavor general.large --image ubuntu-24.04 \
  --boot-from-volume 20 --network provider --key-name grupo14-key --security-group grupo14-sg --wait
openstack server add floating ip vm-k8s-grupo-14 "$(openstack floating ip create public -f value -c floating_ip_address)"
ssh -i ~/.ssh/grupo14-key ubuntu@150.165.85.85 'nproc; free -h; df -h /'
```

> **[PRINT]** Painel: instância `vm-k8s-grupo-14` ACTIVE, com IPs 10.5.11.212 e 150.165.85.85.

## Problema do IP flutuante e solução

A primeira VM ficou com um IP flutuante que não respondia: `ping` dava "Destination Host Unreachable" e não havia resposta ARP. Ao mesmo tempo, os IPs flutuantes de outros grupos funcionavam. A solução foi **recriar a VM e alocar um IP flutuante novo** (o 150.165.85.85 atual). A VM antiga (10.5.10.184) é a que ficou nos pools da Atividade 4 apagados acima.

## Security group

`grupo14-sg` (entrada; a saída é livre):

| Protocolo | Portas | Origem | Uso |
|---|---|---|---|
| TCP | 22 | 0.0.0.0/0 | SSH |
| TCP | 8001-8003 | 0.0.0.0/0 | apps: as portas publicadas pelo Minikube, que o LB usa como membros |
| ICMP | - | 0.0.0.0/0 | ping |

```bash
openstack security group rule create grupo14-sg --ingress --protocol tcp --dst-port 22
openstack security group rule create grupo14-sg --ingress --protocol tcp --dst-port 8001:8003
openstack security group rule create grupo14-sg --ingress --protocol icmp
```

> **[PRINT]** Painel: regras do `grupo14-sg`.

# Deploy e configuração do cluster Kubernetes

Detalhes: [docs/02-cluster.md](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/02-cluster.md) e [docs/04-exposicao.md](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/04-exposicao.md).

## Instalação

Docker Engine 29.10.1, minikube v1.39.0 e kubectl v1.37.0, instalados pelo script idempotente [infra/install-docker-minikube.sh](https://github.com/jhenriwue/poi-kubernetes/blob/main/infra/install-docker-minikube.sh). Ele usa o repositório apt oficial do Docker, adiciona o `ubuntu` ao grupo `docker` e confere o sha256 dos binários.

```bash
git clone https://github.com/jhenriwue/poi-kubernetes ~/poi-kubernetes && cd ~/poi-kubernetes
./infra/install-docker-minikube.sh
exit    # novo login no SSH para o grupo docker valer
```

## Criação do cluster: minikube-start.sh

[infra/minikube-start.sh](https://github.com/jhenriwue/poi-kubernetes/blob/main/infra/minikube-start.sh):

```bash
minikube start --driver=docker --container-runtime=docker --kubernetes-version=v1.37.0 \
  --cpus=4 --memory=6144m --ports=8001:30001,8002:30002,8003:30003 --addons=metrics-server
```

- **Driver docker:** o nó é um container. O Kubernetes não é instalado no Ubuntu e o disco não fica comprometido.
- **Memória do nó: 6 GiB.** A VM não tem swap, e sobram ~1,8 GiB para o sistema.
- **O kubelet anuncia 7,75 GiB** (a RAM da VM), não o limite de 6 GiB do container. Quem garante a folga é a soma dos requests e limits dos pods.
- **Idempotência:** se o cluster já estiver rodando, o script não roda `minikube start` de novo. Testamos: sobre um cluster de pé, ele recriava o sandbox de todos os pods.

```bash
kubectl get nodes -o wide                    # minikube Ready, v1.37.0, 192.168.49.2
docker ps --format '{{.Names}} {{.Ports}}'   # 0.0.0.0:8001->30001/tcp, 0.0.0.0:8002->30002/tcp, 0.0.0.0:8003->30003/tcp
```

> **[PRINT]** `kubectl get nodes -o wide` e `docker ps` mostrando as portas publicadas.

## Exposição: `--ports`

Com o driver docker, os NodePorts ficam no IP do nó (192.168.49.2), que o LB do OpenStack não alcança. Comparamos as alternativas:

| Opção | Por que não / por que sim |
|---|---|
| **`--ports` + NodePort fixo (escolhida)** | O Docker publica a porta na VM (DNAT no kernel), sem processo extra, e o kube-proxy balanceia entre os pods. Volta com o `minikube start`. Só é definida na criação do cluster. |
| Ingress + porta da VM | Mais um componente e rewrite de caminho (as apps servem na raiz); ainda precisaria de `--ports`. |
| driver `none` | Instala o Kubernetes direto no Ubuntu (sudo, cri-dockerd, CNI); a documentação do Minikube desaconselha. |
| `port-forward` / `tunnel` | Processos em user-space, sem balanceamento; caem quando o pod reinicia. |
| Proxy reverso na VM | Funciona, mas é um salto e um serviço a mais; fica como plano B. |

Caminho: `VM 10.5.11.212:8001 → nó 192.168.49.2:30001 → Service poi-cpu → pod:8001` (o mesmo para 8002 e 8003).

## Unit systemd

O container do nó é criado com `RestartPolicy=no`. A unit [infra/systemd/poi-minikube.service](https://github.com/jhenriwue/poi-kubernetes/blob/main/infra/systemd/poi-minikube.service) roda o `minikube-start.sh` no boot (depois do Docker e da rede) e o `minikube stop` no desligamento.

```bash
sudo cp infra/systemd/poi-minikube.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable poi-minikube.service
```

## Teste de reboot

Um coletor externo consultou `/health` a cada ~5 s ([docs/evidencias/10-reboot.txt](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/evidencias/10-reboot.txt)):

| Hora (UTC) | Evento |
|---|---|
| 20:35:26 | `sudo systemctl reboot`; `minikube stop` limpo em 22 s |
| 20:36:00 | VM de volta |
| 20:37:07 → 20:42:11 | unit `poi-minikube`: `minikube start` (5 min) |
| 20:42:12 | `150.165.85.85:8001/health` → 200 |
| 20:42:37-41 | `150.165.85.77:14001` e `:14003` → 200 (3 checagens do health monitor) |

Os mesmos pods e PVCs voltaram sem intervenção manual, e o `verify.sh` passou de fora, pelo IP da VM e pelo LB.

> **[PRINT]** `systemctl status poi-minikube` depois do reboot e `kubectl -n poi get pods,pvc`.

# Deploy das Aplicações

Detalhes: [docs/03-deploy.md](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/03-deploy.md), [docs/05-load-balancer.md](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/05-load-balancer.md) e [docs/07-justificativas.md](https://github.com/jhenriwue/poi-kubernetes/blob/main/docs/07-justificativas.md).

## Manifestos e aplicação

Manifestos em [k8s/](https://github.com/jhenriwue/poi-kubernetes/tree/main/k8s), no namespace `poi`, com as imagens já publicadas `lucassousapereira/poi-{cpu,mem,io}:1.0` (sem build na VM). O código das apps está em [apps/](https://github.com/jhenriwue/poi-kubernetes/tree/main/apps), copiado sem alterações do poi_experimentos (commit `a5e7269`).

| Arquivo | Conteúdo |
|---|---|
| [cpu-bound.yaml](https://github.com/jhenriwue/poi-kubernetes/blob/main/k8s/cpu-bound.yaml) | Deployment `poi-cpu` + Service NodePort 30001 |
| [memory-bound.yaml](https://github.com/jhenriwue/poi-kubernetes/blob/main/k8s/memory-bound.yaml) | Deployment `poi-mem` + Service NodePort 30002 |
| [io-bound.yaml](https://github.com/jhenriwue/poi-kubernetes/blob/main/k8s/io-bound.yaml) | StatefulSet `poi-io` + Service headless + Service NodePort 30003 |
| [configmap.yaml](https://github.com/jhenriwue/poi-kubernetes/blob/main/k8s/configmap.yaml), [namespace.yaml](https://github.com/jhenriwue/poi-kubernetes/blob/main/k8s/namespace.yaml), [kustomization.yaml](https://github.com/jhenriwue/poi-kubernetes/blob/main/k8s/kustomization.yaml) | `WORKERS`/`MAX_INFLIGHT`/`DATA_DIR`, namespace, lista dos arquivos |

```bash
kubectl apply -k k8s/
kubectl -n poi rollout status deploy/poi-cpu && kubectl -n poi rollout status deploy/poi-mem && kubectl -n poi rollout status sts/poi-io
kubectl -n poi get pods,svc,pvc -o wide
```

> **[PRINT]** `kubectl -n poi get pods,svc,pvc -o wide`.

## Workloads e justificativas

| App | Workload | Justificativa |
|---|---|---|
| cpu-bound | Deployment | Stateless: réplicas intercambiáveis, rolling update e recriação automática. |
| memory-bound | Deployment (`maxSurge: 0`) | Stateless: o buffer só existe durante a requisição. A atualização troca um pod por vez, sem precisar de mais 1280Mi livres. |
| io-bound | StatefulSet + 1 PVC por pod | Precisa de disco real. A app nomeia os arquivos `{pid}-{seq}.bin` e, com 1 worker, o processo é o PID 1 em todos os pods. Dois pods no mesmo diretório colidiriam, por isso cada réplica tem o próprio PVC (`data-poi-io-0/1`). |

**Réplicas: 2 por app, com 1 worker cada.** Um pod que cai (por exemplo, OOM na memory-bound) não derruba a app, e o rolling update não tem queda. Num único nó, consome o mesmo que 1 réplica com 2 workers.

## Recursos

O entrypoint define os workers por `min(nproc, ceil(limits.cpu))`. Com `limits.cpu: "1"`, sobe 1 worker por pod (log: `cota de CPU do cgroup; nproc=4, cota=1`). Na memory-bound, `WORKERS=1` fica fixo no ConfigMap.

| App | req/lim CPU | req/lim memória | Medido (repouso / pico) |
|---|---|---|---|
| cpu | 500m / 1 | 128Mi / 256Mi | 34 / 39 MiB |
| mem | 100m / 1 | **1280Mi / 1280Mi** | 44 / **1085 MiB** |
| io | 200m / 1 | 128Mi / 256Mi | 36 / 50 MiB |

**Conta da memory-bound:** 1 worker × `MAX_INFLIGHT` 8 × 128 MiB = 1024 MiB de buffers, mais ~44 MiB de processo. O pico medido, com 12 requisições simultâneas num pod, foi de **1084,6 MiB**, contra o limite de 1280Mi (15% de folga, sem OOM). `request = limit` porque não há swap.

**Totais no nó:** requests de 2450m de CPU e 3442Mi de memória; limites das apps de 3,5 GiB, mais ~0,6 GiB do control plane, dentro dos 6 GiB.

## Probes

- **readiness:** `httpGet /health`, com `period 10s`, `timeout 5s` e `failureThreshold 3`. O pod só sai do Service depois de ~30 s sem resposta. Na memory-bound e na io-bound, o `/health` disputa as 8 vagas do `MAX_INFLIGHT`: sob saturação, esperou 2,14 s na fila.
- **liveness:** `tcpSocket`, com `failureThreshold 6`. Um liveness HTTP reiniciaria pods que estão apenas saturados. O Kubernetes ignora o `HEALTHCHECK` do Dockerfile, e as probes fazem esse papel.

## Storage da io-bound

**Hipótese:** pelo código do Minikube, o `/tmp` do nó é tmpfs, e o provisioner padrão grava em `/tmp/hostpath-provisioner`. Os PVCs ficariam em RAM.

**Teste com `findmnt`:** a hipótese estava errada. O Minikube monta esse diretório por bind a partir do `/var` do nó, que fica no ext4 da VM. Mantivemos a StorageClass `standard`.

```bash
kubectl -n poi exec poi-io-0 -- findmnt -T /var/tmp/poi-io -o TARGET,SOURCE,FSTYPE
# /var/tmp/poi-io /dev/vda1[/var/lib/docker/volumes/minikube/_data/hostpath-provisioner/poi/data-poi-io-0] ext4
```

Nos dois pods, o `/work?size_kb=1024` retornou `"ok":true, "disk_write_kb":1024, "disk_read_kb":1024`.

> **[PRINT]** `findmnt` dentro de `poi-io-0` mostrando `ext4`.

## NodePort

Os Services `poi-cpu`, `poi-mem` e `poi-io` são `type: NodePort`, com `nodePort` fixo em 30001, 30002 e 30003, publicados nas portas 8001 a 8003 da VM pelo `--ports`. Sem pods ready, o kube-proxy recusa a conexão no NodePort.

```bash
./scripts/verify.sh 10.5.11.212      # na VM
./scripts/verify.sh 150.165.85.85    # de fora, pelo IP flutuante da VM
```

> **[PRINT]** `curl` de fora em `150.165.85.85:8001/health`, `:8002/health` e `:8003/health`.

## Load balancer `g14-*`

| Listener (TCP) | Pool (ROUND_ROBIN, TCP) | Membro | Health monitor |
|---|---|---|---|
| `g14-cpu` 14001 | `g14-cpu-pool` | 10.5.11.212:8001 | `g14-cpu-hm` TCP |
| `g14-mem` 14002 | `g14-mem-pool` | 10.5.11.212:8002 | `g14-mem-hm` TCP |
| `g14-io` 14003 | `g14-io-pool` | 10.5.11.212:8003 | `g14-io-hm` TCP |

Health monitor: `delay 10`, `timeout 5`, `max-retries 3` e `max-retries-down 3`.

**Por que TCP:** cada pool tem um único membro. Um monitor HTTP marcaria a VM como DOWN durante uma saturação, e o pool inteiro passaria a recusar tudo. A checagem de aplicação fica na readiness: sem pods ready, o NodePort recusa a conexão e o monitor TCP tira o membro. Comprovamos isso com a cpu-bound em 0 réplicas: o membro ficou ERROR em ~30 s e voltou a ONLINE depois de reescalar.

```bash
./infra/openstack/lb-g14.sh create    # listener + pool + membro + health monitor por app
./infra/openstack/lb-g14.sh status
```

Pelo painel: **Rede → Balanceadores de Carga →** o `poi-atividades` com VIP 10.5.8.242 → **Listeners → Criar Listener**. Preencha o listener (TCP, 1400x), o pool (`ROUND_ROBIN`), o membro (10.5.11.212, subnet `provider-sub`, porta 800x) e o monitor (TCP, 10/5/3/3).

> **[PRINT]** Painel do LB `poi-atividades` (VIP 10.5.8.242): listeners `g14-cpu`, `g14-mem` e `g14-io`.

> **[PRINT]** Pool `g14-cpu-pool`: membro 10.5.11.212:8001 ONLINE e health monitor TCP.

## Testes externos

```bash
curl http://150.165.85.77:14001/health
curl "http://150.165.85.77:14001/work?iterations=100000"
curl "http://150.165.85.77:14002/work?size_mb=128&passes=4&hold_ms=400"
curl "http://150.165.85.77:14003/work?size_kb=1024"
./scripts/verify.sh 150.165.85.77 14001 14002 14003
```

```
# 150.165.85.77  cpu:14001  mem:14002  io:14003
OK    cpu/health  0.030s  {"status":"ok","app":"cpu-bound","pid":1,"cpus":4}
OK    cpu/work    0.160s  {"iterations":100000,"digest":"34393940dc86f3df","service_ms":130.907,"pid":1}
OK    mem/health  0.030s  {"status":"ok","app":"memory-bound","pid":1,"cpus":4,"max_inflight_per_worker":8}
OK    mem/work    0.432s  {"size_mb":128,"passes":4,"hold_ms":400,"checksum":65536,"service_ms":402.376,…}
OK    io/health   0.029s  {"status":"ok","app":"io-bound","pid":1,"cpus":4,"max_inflight_per_worker":8,"data_dir":"/var/tmp/poi-io"}
OK    io/work     0.098s  {"size_kb":1024,"ok":true,…,"disk_read_kb":1024,"disk_write_kb":1024,"pid":1}
```

Saídas completas: [docs/evidencias/](https://github.com/jhenriwue/poi-kubernetes/tree/main/docs/evidencias).

> **[PRINT]** `curl` de fora nos três `/health` pelo 150.165.85.77.

> **[PRINT]** `./scripts/verify.sh 150.165.85.77 14001 14002 14003` rodando de fora.
