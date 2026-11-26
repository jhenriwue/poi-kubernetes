# 2. Cluster: Docker e Minikube na VM

Versões: Docker Engine 29.10.1, minikube v1.39.0, Kubernetes v1.37.0 (a versão padrão do minikube v1.39.0) e kubectl v1.37.0.

Tudo roda na VM como o usuário `ubuntu`. O repositório fica em `~/poi-kubernetes`, copiado com `git clone` ou `rsync`.

## 2.1 Instalação

```bash
cd ~/poi-kubernetes
./infra/install-docker-minikube.sh
exit    # saia e entre de novo no SSH para o grupo docker valer (ou: newgrp docker)
```

[`infra/install-docker-minikube.sh`](../infra/install-docker-minikube.sh) é idempotente: o que já está instalado na versão certa é pulado. Comandos com `sudo` que ele roda:

| Comando | Para quê |
|---|---|
| `apt-get install ca-certificates curl` | pré-requisitos |
| chave em `/etc/apt/keyrings/docker.asc` e `/etc/apt/sources.list.d/docker.list` | repositório oficial do Docker (`noble stable`) |
| `apt-get install docker-ce docker-ce-cli containerd.io` | Docker Engine |
| `systemctl enable --now docker containerd` | Docker sobe no boot |
| `usermod -aG docker ubuntu` | o Minikube (driver docker) roda sem sudo |
| `install … /usr/local/bin/minikube` e `/usr/local/bin/kubectl` | binários baixados, com sha256 conferido |

Saída: [evidencias/01-instalacao.txt](evidencias/01-instalacao.txt). A segunda execução imprime só "já instalado". Espaço em disco: 17 GB livres antes, 13 GB depois do cluster e das imagens.

## 2.2 Criação do cluster

```bash
./infra/minikube-start.sh
```

[`infra/minikube-start.sh`](../infra/minikube-start.sh) é a fonte única das flags:

```bash
minikube start --driver=docker --container-runtime=docker --kubernetes-version=v1.37.0 \
  --cpus=4 --memory=6144m --ports=8001:30001,8002:30002,8003:30003 --addons=metrics-server
```

| Flag | Por quê |
|---|---|
| `--driver=docker` | O nó é um container Docker na VM. Não instala Kubernetes no Ubuntu (como o driver `none`) e não precisa de virtualização aninhada. |
| `--cpus=4` | Todas as vCPUs. Os limites de CPU por pod é que dividem o processador. |
| `--memory=6144m` | Limite do container do nó. Sobram ~1,8 GiB para o Ubuntu e o dockerd da VM. Sem swap, passar do limite causaria OOM dentro do nó. |
| `--ports=…` | Publica os NodePorts nas portas 8001 a 8003 da VM ([04-exposicao.md](04-exposicao.md)). Só vale na **criação**: para mudar, `minikube delete` e rodar o script de novo. |
| `--addons=metrics-server` | `kubectl top`, usado nas medições de memória. |

A primeira execução levou 3 min 14 s (download do kicbase, ~500 MB, e do preload do Kubernetes). Saída: [evidencias/02-minikube-start.txt](evidencias/02-minikube-start.txt).

Conferência:

```bash
kubectl get nodes -o wide                    # minikube Ready, v1.37.0, INTERNAL-IP 192.168.49.2
docker ps --format '{{.Names}} {{.Ports}}'   # ... 0.0.0.0:8001->30001/tcp, 0.0.0.0:8002->30002/tcp, 0.0.0.0:8003->30003/tcp
sudo ss -ltnp | grep -E ':800[1-3]'          # docker-proxy escutando em 0.0.0.0:8001-8003
kubectl get sc                               # standard (default)  k8s.io/minikube-hostpath
```

> **[PRINT]** `kubectl get nodes -o wide` e `docker ps` mostrando as portas publicadas.

### Achado: o nó anuncia a RAM da VM, não o limite do container

```
Capacity / Allocatable:  cpu: 4   memory: 8131812Ki      # ≈ 7,75 GiB = RAM da VM
docker inspect minikube: Memory=6442450944               # limite real: 6 GiB
```

O kubelet lê `/proc/meminfo`, que é o do host. Por isso o scheduler acha que há 7,75 GiB, mas o limite real é o cgroup de 6 GiB. O que garante a folga é a soma dos `requests`/`limits` dos pods ([07-justificativas.md](07-justificativas.md#recursos)): 3,5 GiB de limites das apps (3754Mi no `kubectl describe node`, contando o coredns) somados a ~0,6 GiB do control plane, medido.

## 2.3 Religar após reboot

O container do nó é criado com `RestartPolicy=no`, então não volta sozinho depois de um reboot. A unit [`infra/systemd/poi-minikube.service`](../infra/systemd/poi-minikube.service) faz isso:

- **No boot:** roda `infra/minikube-start.sh` como `ubuntu`, depois do `docker.service` e do `network-online.target`.
- **No desligamento:** roda `minikube stop`, que desliga o nó de forma limpa (~22 s).

```bash
sudo cp infra/systemd/poi-minikube.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable poi-minikube.service
sudo systemctl start poi-minikube.service    # opcional: deixa a unit ativa para o ExecStop valer já no próximo desligamento
journalctl -u poi-minikube -b                # logs
```

O script não roda `minikube start` sobre um cluster já de pé. Ele confere `minikube status` e, se o host, o kubelet e o apiserver estiverem `Running`, só mostra o status e sai. Fizemos o teste: um `minikube start` sobre o cluster rodando reconfigurou o nó e recriou o sandbox de todos os pods. Eles ficaram ~2 min em `CreateContainerConfigError: failed to sync configmap cache` até se recuperarem sozinhos.

### Teste de reboot (2026-11-26)

Um coletor externo consultou `/health` pelo IP da VM e pelo LB a cada ~5 s ([evidencias/10-reboot.txt](evidencias/10-reboot.txt)):

| Hora (UTC) | Evento |
|---|---|
| 20:35:26 | `sudo systemctl reboot`. `minikube stop` pelo `ExecStop` (nó parado às 20:35:48) |
| 20:36:00 | VM de volta (boot) |
| 20:37:07 | a unit começa (espera o `network-online.target` e o cloud-init) |
| 20:42:11 | a unit termina: `minikube start` levou 5 min ("Pulling base image" 2 min 22 s; addons 1 min 36 s) |
| 20:42:12 | `http://150.165.85.85:8001/health` → 200 |
| 20:42:37 a 41 | `http://150.165.85.77:14001` e `:14003` → 200 (o health monitor do LB precisa de 3 checagens OK) |

Depois do reboot, os mesmos pods (restarts=2) e os mesmos PVCs/PVs (`data-poi-io-0/1`, ainda em ext4) estavam de volta, e o `verify.sh` passou de fora pelo IP da VM e pelo LB. Não houve intervenção manual. Na janela de ~7 min fora do ar, o LB respondeu `Empty reply from server` enquanto os membros estavam DOWN.

Observação: o `minikube stop` remove o contexto `minikube` do `~/.kube/config`. Até a unit terminar, `kubectl` cai em `localhost:8080` ("connection refused"). O `minikube start` recria o contexto.

> **[PRINT]** `systemctl status poi-minikube` depois do reboot e `kubectl -n poi get pods,pvc`.
