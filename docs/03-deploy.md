# 3. Deploy das apps

Manifestos em [`k8s/`](../k8s/), no namespace `poi`, com as imagens `:1.0` já publicadas no Docker Hub. Nada é construído na VM.

| Arquivo | Recursos |
|---|---|
| [`namespace.yaml`](../k8s/namespace.yaml) | Namespace `poi` |
| [`configmap.yaml`](../k8s/configmap.yaml) | ConfigMaps `poi-cpu` (`WORKERS` vazio), `poi-mem` (`WORKERS=1`, `MAX_INFLIGHT=8`), `poi-io` (`MAX_INFLIGHT=8`, `DATA_DIR`) |
| [`cpu-bound.yaml`](../k8s/cpu-bound.yaml) | Deployment `poi-cpu` (2 réplicas) + Service NodePort `poi-cpu` 8001:**30001** |
| [`memory-bound.yaml`](../k8s/memory-bound.yaml) | Deployment `poi-mem` (2 réplicas, `maxSurge: 0`) + Service NodePort `poi-mem` 8002:**30002** |
| [`io-bound.yaml`](../k8s/io-bound.yaml) | StatefulSet `poi-io` (2 réplicas, 1 PVC de 1Gi por pod) + Service headless `poi-io-headless` + Service NodePort `poi-io` 8003:**30003** |
| [`kustomization.yaml`](../k8s/kustomization.yaml) | lista os arquivos acima, `namespace: poi` |

As escolhas (workloads, réplicas, recursos, probes) estão justificadas em [07-justificativas.md](07-justificativas.md).

## 3.1 Validação e aplicação

Validação local, sem cluster:

```bash
kubectl kustomize k8s | kubeconform -strict -summary     # Valid: 11, Invalid: 0
```

Na VM:

```bash
cd ~/poi-kubernetes
kubectl apply -k k8s/ --dry-run=client
kubectl apply -k k8s/
kubectl -n poi rollout status deploy/poi-cpu
kubectl -n poi rollout status deploy/poi-mem
kubectl -n poi rollout status sts/poi-io
kubectl -n poi get pods,svc,pvc -o wide
```

Sem o kustomize, aplique os arquivos na ordem (o namespace primeiro):

```bash
kubectl apply -f k8s/namespace.yaml -f k8s/configmap.yaml -f k8s/cpu-bound.yaml -f k8s/memory-bound.yaml -f k8s/io-bound.yaml
```

O `--dry-run=server` só funciona depois que o namespace existe. No primeiro deploy ele falha com `namespaces "poi" not found`, e isso é esperado.

Estado depois do deploy ([evidencias/11-estado-final.txt](evidencias/11-estado-final.txt)):

```
pod/poi-cpu-…     1/1 Running      service/poi-cpu   NodePort  8001:30001/TCP
pod/poi-mem-…     1/1 Running      service/poi-mem   NodePort  8002:30002/TCP
pod/poi-io-0      1/1 Running      service/poi-io    NodePort  8003:30003/TCP
pod/poi-io-1      1/1 Running      persistentvolumeclaim/data-poi-io-0  Bound  1Gi  RWO  standard
                                   persistentvolumeclaim/data-poi-io-1  Bound  1Gi  RWO  standard
```

> **[PRINT]** `kubectl -n poi get pods,svc,pvc -o wide`.

## 3.2 Workers: o entrypoint respeita o `limits.cpu`

```bash
for p in $(kubectl -n poi get pods -o name); do kubectl -n poi logs $p | grep poi-entrypoint; done
```
```
poi-entrypoint: cpu-bound na porta 8001: 1 workers (cota de CPU do cgroup; nproc=4, cota=1)
poi-entrypoint: io-bound na porta 8003: 1 workers (cota de CPU do cgroup; nproc=4, cota=1)
poi-entrypoint: memory-bound na porta 8002: 1 workers (WORKERS; nproc=4, cota=1)
```

O `nproc` vê as 4 CPUs do nó. O entrypoint lê a cota do `cpu.max` do cgroup v2 do container (`limits.cpu: "1"` → `100000 100000` → 1 worker). Na memory-bound, `WORKERS=1` vem do ConfigMap, porque o limite de memória depende dele.

As variáveis do ConfigMap entram nos pods por `envFrom`, então só valem para pods criados depois da mudança. Depois de alterar o `configmap.yaml` e aplicar, reinicie os workloads:

```bash
kubectl apply -k k8s/
kubectl -n poi rollout restart deployment/poi-cpu deployment/poi-mem statefulset/poi-io
```

Com 1 worker, o uvicorn roda num processo só, que é o **PID 1** do container: todo `/health` e `/work` responde `"pid":1`.

## 3.3 Volume da io-bound: investigação do tmpfs

A io-bound precisa de disco real em `/var/tmp/poi-io`, não do overlay nem de tmpfs: o `fsync` tem de chegar ao disco.

**Hipótese (pela leitura do código do minikube v1.39.0):**
- o container do nó é criado com `--tmpfs /tmp` (`pkg/drivers/kic/oci/oci.go`);
- o provisioner da StorageClass padrão (`k8s.io/minikube-hostpath`) cria os PVs em `/tmp/hostpath-provisioner`;
- portanto, os PVCs ficariam em RAM, com fsync sem efeito e memória descontada dos 6 GiB do nó.

O plano era comprovar isso com `findmnt` e, se confirmado, trocar por PVs estáticos em `/var/lib/poi-io`.

**Teste com a StorageClass padrão:**

```bash
kubectl get pv -o custom-columns=CLAIM:.spec.claimRef.name,PATH:.spec.hostPath.path
kubectl -n poi exec poi-io-0 -- findmnt -T /var/tmp/poi-io -o TARGET,SOURCE,FSTYPE
minikube ssh -- findmnt -o TARGET,SOURCE,FSTYPE | grep -E '/(data|var|tmp)'
```
```
data-poi-io-0   /tmp/hostpath-provisioner/poi/data-poi-io-0
/var/tmp/poi-io /dev/vda1[/var/lib/docker/volumes/minikube/_data/hostpath-provisioner/poi/data-poi-io-0] ext4

/data                       /dev/vda1[/var/lib/docker/volumes/minikube/_data/data]                  ext4
/tmp/hostpath_pv            /dev/vda1[/var/lib/docker/volumes/minikube/_data/hostpath_pv]           ext4
/tmp/hostpath-provisioner   /dev/vda1[/var/lib/docker/volumes/minikube/_data/hostpath-provisioner]  ext4
/var                        /dev/vda1[/var/lib/docker/volumes/minikube/_data]                       ext4
```

**Conclusão: a hipótese estava errada.** O `/tmp` do nó é tmpfs, mas o Minikube monta `/tmp/hostpath-provisioner` (e também `/data` e `/tmp/hostpath_pv`) por bind a partir do `/var` do nó. Esse `/var` é o volume Docker `minikube`, no ext4 do disco da VM (`/dev/vda1`).

Por isso ficamos com a StorageClass `standard`: o PV estático não seria necessário. O `volumeClaimTemplates` do [`io-bound.yaml`](../k8s/io-bound.yaml) não declara `storageClassName`, e o PVC usa a StorageClass padrão do cluster, a `standard`. Os PVCs também sobreviveram ao reboot da VM ([02-cluster.md](02-cluster.md#teste-de-reboot-2026-11-26)). Saída completa: [evidencias/03-deploy-workers-findmnt.txt](evidencias/03-deploy-workers-findmnt.txt).

**`/work` da io-bound dentro de cada pod** (sem passar pelo Service):

```bash
for p in poi-io-0 poi-io-1; do
  kubectl -n poi exec $p -- python -c "import urllib.request as u; print(u.urlopen('http://127.0.0.1:8003/work?size_kb=1024').read().decode())"
done
```
```
{"size_kb":1024,"ok":true,"service_ms":82.439,"write_ms":58.307,"read_ms":24.132,…,"disk_read_kb":1024,"disk_write_kb":1024,"pid":1}
{"size_kb":1024,"ok":true,"service_ms":90.52,"write_ms":73.916,"read_ms":16.604,…,"disk_read_kb":1024,"disk_write_kb":1024,"pid":1}
```

`disk_write_kb` e `disk_read_kb` iguais a 1024 vêm do `/proc/thread-self/io`: os bytes foram de fato escritos (com fsync) e lidos do disco, não do page cache.

> **[PRINT]** `findmnt` dentro de `poi-io-0` mostrando `ext4`.

## 3.4 Testes dentro da VM

```bash
./scripts/verify.sh                                   # localhost:8001-8003 (portas publicadas)
./scripts/verify.sh 192.168.49.2 30001 30002 30003    # NodePorts, direto no nó
./scripts/verify.sh 10.5.11.212                       # IP interno (o que o LB usa)
```

As três camadas responderam 200 em `/health` e `/work`, com `"ok":true` na io-bound ([evidencias/04-work-portas.txt](evidencias/04-work-portas.txt)).
