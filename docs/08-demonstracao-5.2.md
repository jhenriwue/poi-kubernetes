# 8. Demonstração da Atividade 5.2 (roteiro)

Roteiro da apresentação em sala: instalação do HPA e do VPA, as duas estratégias funcionando ao vivo, os cenários testados e a comparação dos resultados. Duração prevista: cerca de 20 minutos.

As demonstrações ao vivo usam o perfil `demo` de [`loadtest/carga.js`](../loadtest/carga.js), com 6 minutos de carga: 1 min ocioso (2 req/s), 2 min na REF (15 req/s) e 3 min no pico (23 req/s). Os tempos esperados abaixo vêm de um ensaio feito em 08/12/2026 com o mesmo cluster.

| Parte | O que mostrar | Tempo |
|---|---|---|
| 1 | Instalação: metrics-server, VPA e políticas | 3 min |
| 2 | HPA ao vivo: HPA 2 (agressivo) na cpu-bound | 7 min |
| 3 | VPA ao vivo: VPA 1 (`Recreate`) na cpu-bound | 7 min |
| 4 | Cenários e resultados das três aplicações | 5 min |

## Antes da aula

Três terminais abertos no computador que tem a chave `grupo14-key` (na raiz do repositório, fora do Git):

```bash
# T1 e T2: VM do cluster
ssh -i grupo14-key ubuntu@150.165.85.85
cd ~/poi-kubernetes && git pull

# T3: VM de carga (sem IP público; acesso pela VM do cluster)
ssh -i grupo14-key -o "ProxyCommand=ssh -i grupo14-key -W %h:%p ubuntu@150.165.85.85" ubuntu@10.5.9.15
cd ~/poi-kubernetes && git pull && k6 version
```

Conferir no T2:

```bash
kubectl -n poi get pods                                       # 2 pods de cada app, todos Running 1/1
kubectl -n poi get hpa,vpa                                    # No resources found
kubectl -n kube-system get pods | grep -E 'vpa|metrics'       # 3 pods do VPA e o metrics-server Running
./scripts/verify.sh 150.165.85.77 14001 14002 14003           # seis linhas OK
```

Deixar abertos também os gráficos de [`docs/graficos/`](graficos/) (`sintese.png`, `cpu-atendimento.png`, `mem-atendimento.png`, `io-atendimento.png`) ou o relatório, para a parte 4.

## Parte 1: instalação (T2)

```bash
# metrics-server com coleta a cada 15 s (o addon vem com 60 s)
kubectl -n kube-system get deploy metrics-server -o jsonpath='{.spec.template.spec.containers[0].args}' | tr ',' '\n' | grep resolution
kubectl -n poi top pods

# VPA 1.8.1: CRDs, webhook e os três componentes
kubectl get crd | grep verticalpodautoscaler
kubectl -n kube-system get deploy vpa-recommender vpa-updater vpa-admission-controller
kubectl -n kube-system get deploy vpa-recommender -o jsonpath='{.spec.template.spec.containers[0].args}' | tr ',' '\n'

# as quatro políticas, um objeto por app
ls k8s/autoscaling/
grep -A6 'metrics:' k8s/autoscaling/hpa-2-agressiva.yaml | head -7
grep -E 'updateMode|minAllowed|maxAllowed' -A2 k8s/autoscaling/vpa-1-recreate.yaml | head -12
```

Pontos a falar:
- O VPA foi instalado pelo script oficial (`hack/vpa-up.sh`) numa tag fixa, por [`infra/vpa/install-vpa.sh`](../infra/vpa/install-vpa.sh).
- O recommender e o updater foram ajustados para reagir em minutos, com intervalo de 15 s e meia-vida dos histogramas de 5 min. Com os valores padrão, o VPA usaria históricos de dias e quase não agiria num teste de 16 minutos.
- HPA 1 é conservador (80% de CPU, +1 pod por minuto) e HPA 2 é agressivo (50%, dobra a cada 15 s). VPA 1 recria o pod a cada mudança e VPA 2 tenta redimensionar sem recriar.

## Parte 2: HPA ao vivo

T2, preparar o cenário (leva cerca de 1 min 45 s; começar durante a parte 1):

```bash
scripts/cenario.sh cpu hpa-2          # cpu-bound com 1 réplica e o HPA 2 aplicado
```

T1, acompanhar:

```bash
watch -n 5 'kubectl -n poi get hpa; echo; kubectl -n poi get pods -l app.kubernetes.io/name=poi-cpu; echo; kubectl -n poi top pods -l app.kubernetes.io/name=poi-cpu'
```

T3, iniciar a carga:

```bash
cd /tmp && k6 run -e APP=cpu -e REF=15 -e PERFIL=demo ~/poi-kubernetes/loadtest/carga.js
```

O que acontece (ensaio):

| Tempo de carga | Taxa | O que aparece |
|---|---|---|
| 0–1 min | 2 req/s | 1 réplica, CPU em 0–48% do request |
| ~1 min | 15 req/s | CPU passa de 50%; HPA vai para 2 réplicas |
| ~1,5 min | 15 req/s | CPU em 167% do alvo; HPA vai direto para 4 réplicas (dobra) |
| 2–6 min | 15 e 23 req/s | 4 réplicas, CPU entre 85% e 115%; máximo da política |
| ~1 min depois | 0 | CPU em 0%; HPA já desceu para 2 réplicas |

No pico, em T2:

```bash
kubectl -n poi describe hpa poi-cpu | sed -n '/Metrics/,/Events/p'
```

Mostrar a condição `ScalingLimited`: o HPA calcula mais réplicas, mas o máximo da política é 4. No ensaio, o k6 terminou sem falhas, com p95 de 3,4 s. No experimento de 16 minutos, a referência com 2 réplicas fixas perdeu 35% da demanda no pico.

## Parte 3: VPA ao vivo

T2, preparar (cerca de 1 min 45 s; começar enquanto a parte 2 termina):

```bash
scripts/cenario.sh cpu vpa-1          # remove o HPA, cpu-bound com 2 réplicas e o VPA 1 aplicado
```

T1, acompanhar:

```bash
watch -n 5 'kubectl -n poi get vpa; echo; scripts/estado.sh | grep -E "^POD|poi-cpu"'
```

T3, a mesma carga:

```bash
cd /tmp && k6 run -e APP=cpu -e REF=15 -e PERFIL=demo ~/poi-kubernetes/loadtest/carga.js
```

O que acontece (ensaio):

| Tempo de carga | O que aparece |
|---|---|
| ~20 s | primeira recomendação: 100m de CPU (o mínimo), menor que os 500m atuais |
| ~50 s | o updater recria um pod; o novo sobe com request de 224m e limit de 448m (proporção mantida) |
| ~1,5 min | segundo pod recriado com 247m |
| ~2 min | com 15 req/s, a recomendação sobe para 813m e depois 1038m |
| ~3 min | pods recriados com 1038m de request e 2076m de limit |
| ~5 min | recomendação no máximo da política, 1200m; pods recriados com 1200m / 2400m |

Para mostrar a recomendação completa:

```bash
kubectl -n poi describe vpa poi-cpu | sed -n '/Recommendation/,/Events/p'
```

Pontos a falar:
- A memória aparece às vezes em bytes (por exemplo, 163378051): é a forma como o VPA grava o valor no pod.
- A recriação tem custo. Com 2 réplicas, cada pod removido deixa só uma atendendo. No ensaio, 25% das requisições falharam, a maioria durante as recriações no pico. No experimento de 16 minutos, o VPA 1 teve as recriações nos degraus baixos e atendeu o pico sem falhas.
- O pod recriado com limit de 2400m sobe com 3 workers do uvicorn (o número de workers vem do limit de CPU na inicialização). Por isso o VPA 1 aproveitou a CPU extra e o VPA 2, que aumenta a CPU sem reiniciar o processo, não.

Ao terminar, voltar o cluster ao estado normal (T2):

```bash
scripts/cenario.sh cpu ref && kubectl apply -k k8s/       # sem HPA/VPA e 2 réplicas por app
```

## Parte 4: cenários e resultados

Explicar o experimento (Tabelas 5 e 6 do relatório): 3 apps × 5 cenários, 16 minutos em degraus de 0,1 a 1,5 × REF, uma execução cada, com o mesmo perfil de demanda para todos os cenários.

Mostrar `sintese.png` e a tabela de demanda não atendida no pico:

| App | Referência | HPA 1 | HPA 2 | VPA 1 | VPA 2 |
|---|---|---|---|---|---|
| cpu-bound | 35,4% | 0,1% | 0% | 0% | 36,0% |
| memory-bound | 2,5% | 51% | 0% | 47% | 37% |
| io-bound | 3,4% | 40% | 45% | 46% | 1,6% |

Uma frase por aplicação, apontando o gráfico de atendimento de cada uma:
- **cpu-bound**: CPU é o gargalo e a métrica observada; os dois HPAs e o VPA 1 atenderam o pico. O HPA 1 fez isso com 19% menos CPU reservada que o HPA 2.
- **memory-bound**: o HPA 1 olha só a memória, que não chegou a 75% do request, e não escalou. O HPA 2, que também olha a CPU, atendeu tudo com 3 réplicas. Os VPAs sofreram com o mínimo de 256Mi, que causou encerramentos por falta de memória.
- **io-bound**: o gargalo é o disco, que nenhuma política observa. Os HPAs não escalaram; o VPA 2 teve o melhor resultado, com metade da CPU da referência.

Conclusão: o resultado depende menos de HPA contra VPA e mais de a métrica observada acompanhar o recurso que limita a aplicação.

## Se algo falhar

- Cluster ou VM de carga fora do ar: mostrar os prints registrados nos experimentos, em [`docs/prints/`](prints/). Por exemplo, `cpu-hpa-2-05b-describe-hpa.png` (HPA no pico), `cpu-vpa-1-05b-describe-vpa.png` (recomendação do VPA) e `io-vpa-1-05-pico.png` (pod recriado em *Pending*).
- HPA mostrando `<unknown>` na métrica: o metrics-server ainda não coletou; esperar 15 a 30 s.
- Pod em *Pending* depois de uma recriação do VPA: o nó tem 4 CPUs e os requests somam até 92%; o pod sobe em alguns segundos.

## Perguntas prováveis

- **Por que um teste de 16 minutos e não horas?** Cerca de 23 minutos por execução, 15 execuções. O VPA foi ajustado para essa escala, o que está declarado como limitação.
- **Por que HPA e VPA não foram usados juntos?** Os dois reagiriam à mesma métrica de CPU e um desfaria o efeito do outro. Cada cenário isola um mecanismo.
- **Por que a referência perde demanda no pico?** O pico é 1,5 × REF, e a REF foi escolhida no piloto como o limite de 2 réplicas fixas: o pico existe para forçar o escalonamento.
- **Como o gerador de carga foi descartado como gargalo?** O uso de CPU da VM de carga foi registrado em todos os testes e não passou de 40%.
