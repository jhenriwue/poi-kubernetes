# 7. Justificativa das escolhas

## Detalhes do código das apps que pesaram nas escolhas

Conferidos no [código](../apps/) (poi_experimentos, branch `docker`, commit `a5e7269`; ver [apps/ORIGEM.md](../apps/ORIGEM.md)):

1. **"128 MB" é MiB.** A memory-bound aloca `size_mb × 1024²` bytes. Com `MAX_INFLIGHT=8`, o pico de buffers é de 8 × 128 MiB = **1 GiB por worker**, sem contar o processo.
2. **O `/health` da cpu-bound também disputa threads.** Todos os endpoints são síncronos (`def`) e rodam no pool de threads do AnyIO. Na memory-bound e na io-bound, esse pool é limitado a `MAX_INFLIGHT=8`. A cpu-bound não tem esse limite, mas usa o padrão do AnyIO, de **40 threads**: com mais de 40 `/work` simultâneos por worker, o `/health` dela também entra na fila. Além disso, o `hashlib` não libera o GIL. Nenhuma das três apps é imune a um `/health` lento sob saturação.
3. **A io-bound nomeia os arquivos como `{pid}-{seq}.bin`.** Cada pod tem seu próprio namespace de PID e, com 1 worker, o processo é o **PID 1** em todos os pods (`"pid":1` nas respostas). Dois pods no mesmo diretório criariam os mesmos nomes (`1-0.bin`, `1-1.bin`…): um sobrescreveria o arquivo do outro (`"ok":false`) ou apagaria antes da leitura (erro 500). Isso vale também para a sobreposição de pods durante um rolling update.
4. **O Kubernetes ignora o `HEALTHCHECK` do Dockerfile.** Ele só existe no Docker. No cluster, quem faz esse papel são a readiness e a liveness probe.

## Workloads

| App | Workload | Por quê |
|---|---|---|
| cpu-bound | **Deployment** | Stateless: qualquer pod atende qualquer requisição, e nada precisa sobreviver ao pod. O Deployment dá réplicas intercambiáveis, rolling update e recriação automática. |
| memory-bound | **Deployment** | Stateless: o buffer só existe durante a requisição. |
| io-bound | **StatefulSet** + `volumeClaimTemplates` | Precisa de disco real (ext4, fsync de verdade), e cada réplica precisa do **próprio** diretório, por causa do item 3. O StatefulSet cria um PVC por pod (`data-poi-io-0`, `data-poi-io-1`), e o pod recriado volta com o mesmo nome e o mesmo PVC. |

Alternativas descartadas para a io-bound:
- **Deployment + um PVC compartilhado:** só funcionaria com 1 réplica e `strategy: Recreate`, por causa da colisão de nomes.
- **`emptyDir`:** também fica em disco (`/var/lib/kubelet` no `/var` do nó), mas o armazenamento ficaria implícito e sumiria a cada recriação do pod.

Detalhes do StatefulSet:
- `podManagementPolicy: Parallel`: as réplicas não dependem uma da outra.
- Um Service headless (`poi-io-headless`) é exigido pelo StatefulSet: é o `serviceName` que dá aos pods identidade de rede estável (`poi-io-0.poi-io-headless`, `poi-io-1.poi-io-headless`). O acesso de fora usa o Service NodePort `poi-io`.
- `persistentVolumeClaimRetentionPolicy`:
  - `whenDeleted: Retain`: apagar o StatefulSet não apaga os PVCs `data-poi-io-*`, que precisam ser removidos à mão (`kubectl -n poi delete pvc -l app.kubernetes.io/name=poi-io`);
  - `whenScaled: Delete`: reduzir as réplicas apaga o PVC da réplica removida.

**StorageClass:** `standard`, a padrão do Minikube (`k8s.io/minikube-hostpath`). Esperávamos que ela gravasse em tmpfs; não grava. Ela grava em ext4 por um bind mount a partir do `/var` do nó, como mostra a investigação em [03-deploy.md](03-deploy.md#33-volume-da-io-bound-investigação-do-tmpfs).

## Réplicas

São **2 réplicas de 1 worker** por app, em vez de 1 réplica com 2 workers:
- **Disponibilidade:** se um pod morre (por exemplo, OOM na memory-bound), o outro continua atendendo enquanto ele é recriado.
- **Rolling update sem queda:** sempre há um pod pronto.
- **Balanceamento:** o Service distribui as conexões entre as réplicas.
- **Na memory-bound:** um OOM derruba só metade da capacidade, e o limite de memória por pod fica pequeno (1280Mi).

Num único nó, 2 réplicas × 1 worker consomem o mesmo que 1 × 2. Mais réplicas não trariam ganho, porque o nó tem 4 vCPUs e as três apps dividem a máquina.

Estratégias de atualização:
- **cpu:** `maxSurge: 1`, `maxUnavailable: 0`. O pod novo sobe antes de o antigo sair; cabe, porque o pod pede pouco.
- **mem:** `maxSurge: 0`, `maxUnavailable: 1`. Troca um pod por vez, sem precisar de mais 1280Mi livres.
- **io:** `RollingUpdate` do StatefulSet, um pod por vez, cada um com o próprio PVC.

## Recursos

O nó do Minikube tem 4 CPUs e 6 GiB. A VM tem 8 GB, sem swap; os ~1,8 GiB restantes ficam para o Ubuntu e o dockerd ([02-cluster.md](02-cluster.md)).

| App | Réplicas | Workers/pod | req CPU | lim CPU | req mem | lim mem | Medido (repouso / pico) |
|---|---|---|---|---|---|---|---|
| cpu | 2 | 1 (cota de 1 CPU) | 500m | 1 | 128Mi | 256Mi | 34 / 39 MiB |
| mem | 2 | 1 (`WORKERS=1`) | 100m | 1 | **1280Mi** | **1280Mi** | 44 / **1085 MiB** |
| io | 2 | 1 (cota de 1 CPU) | 200m | 1 | 128Mi | 256Mi | 36 / 50 MiB |

- **memory-bound com `requests.cpu: 100m`:** o custo de CPU dela é baixo, porque o tempo da requisição vem da retenção da memória (`hold_ms`), não de computação (`cpu_ms` ≈ 45-110 ms por `/work`).
- **io-bound com `limits.memory: 256Mi`:** o page cache das escritas é contado no cgroup do pod, mas a app faz `fsync` e `posix_fadvise(DONTNEED)` em cada arquivo, o que libera as páginas logo depois. O pico medido foi de 50 MiB.
- **`limits.cpu: "1"`:** o entrypoint calcula `min(nproc, ceil(cota/período)) = min(4, 1) = 1` worker (log `cota de CPU do cgroup; nproc=4, cota=1`). Um worker usa no máximo 1 núcleo por causa do GIL, então o limite não desperdiça CPU.
- **CPU:**
  - os requests somam 1,6 CPU nas apps e **2450m (61%)** com o control plane, abaixo de 4;
  - os limites somam 6 CPU (150%). Esse overcommit é aceitável porque CPU é comprimível: no pior caso, há throttling, não falha.
- **Memória:**
  - os limites das apps somam 3584Mi (3754Mi com o coredns), e o control plane mediu ~0,6 GiB. Tudo cabe nos 6 GiB do nó, com folga para pull de imagens e page cache;
  - os requests somam **3442Mi (43%)**;
  - sem swap, passar do limite é OOM, por isso a memória não tem overcommit relevante.
- **O kubelet anuncia 7,75 GiB** (a RAM da VM), não os 6 GiB do container. O scheduler deixaria passar requests acima dos 6 GiB; quem impede isso é a conta acima.

### Conta de memória da memory-bound

```
buffers   = WORKERS × MAX_INFLIGHT × size_mb = 1 × 8 × 128 MiB = 1024 MiB
processo  = uvicorn + FastAPI + numpy, medido em repouso         ≈   44 MiB
pico      ≈ 1068 MiB (estimado)   →   medido: memory.peak = 1137340416 B = 1084,6 MiB
limite    = 1280Mi                →   folga ≈ 195 MiB (15%)
```

O pico foi medido com 12 requisições simultâneas `size_mb=128&hold_ms=4000` num único pod: 8 em andamento e 4 na fila. O valor vem do `memory.peak` do cgroup do pod ([evidencias/05-externo-memoria.txt](evidencias/05-externo-memoria.txt)), e não houve OOM nem restart.

- `requests.memory = limits.memory` faz o scheduler reservar a memória inteira.
- O `WORKERS` fica fixo no ConfigMap porque o limite é calculado a partir dele. Se o `limits.cpu` mudasse, o número de workers não mudaria sem querer.
- Se `WORKERS` ou `MAX_INFLIGHT` aumentarem, o `limits.memory` (e o `requests.memory`) do `memory-bound.yaml` tem de aumentar na mesma proporção. Exemplo: com 2 workers, o pico passa a ~2 × 1024 MiB + processo, e o limite vira ~2560Mi.
- Uma requisição com `size_mb` muito maior que 128 sob saturação passa do limite e mata o pod com OOMKilled. O Deployment o recria, e a outra réplica segue atendendo.

## Probes

| Probe | Configuração | Por quê |
|---|---|---|
| readiness | `httpGet /health`, `period 10s`, `timeout 5s`, `failureThreshold 3` | Verifica a app de verdade. O pod só sai do Service depois de ~30 s seguidos sem resposta, um intervalo bem acima de uma saturação passageira: 4 s sem resposta medidos na Atividade 4; 2,14 s de espera do `/health` com o pool cheio, medidos aqui. Tirar um pod saturado de forma sustentada funciona como contenção de carga. |
| liveness | `tcpSocket`, `period 10s`, `timeout 3s`, `failureThreshold 6` | Por causa do item 2, um liveness HTTP reiniciaria pods apenas saturados durante um teste de carga longo. Isso perderia as requisições em andamento e jogaria toda a carga no outro pod. Se o processo morre, o container sai sozinho e o kubelet reinicia; o TCP cobre o caso de o listener sumir. |
| startup | nenhuma | As apps sobem em menos de 5 s. O `initialDelaySeconds: 10` da liveness basta. |

O health monitor do LB também é TCP pelo mesmo motivo, e acompanha a readiness indiretamente ([05-load-balancer.md](05-load-balancer.md#desenho)).

## Segurança dos pods

- `runAsNonRoot`, `runAsUser/runAsGroup: 10001` (o usuário `poi` da imagem) e `fsGroup: 10001` na io-bound, para o volume ficar gravável.
- `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]` e `seccompProfile: RuntimeDefault`.
- `readOnlyRootFilesystem: true`, com `emptyDir` de 64Mi em `/tmp`. As apps só escrevem no volume da io-bound.
- `enableServiceLinks: false`: o Kubernetes não injeta variáveis `*_SERVICE_*`/`*_PORT` dos Services no ambiente. As apps leem `PORT` e `DATA_DIR` do ambiente, que fica só com o que vem da imagem e do ConfigMap.
