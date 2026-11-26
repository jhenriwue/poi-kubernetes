# 5. Load Balancer do OpenStack (Octavia)

O LB `poi-atividades` é **compartilhado** pela turma. Criamos só recursos com prefixo `g14-`, sem tocar nos listeners e pools de outros grupos.

**Há dois LBs com o nome `poi-atividades` no projeto.** Usamos o que está ACTIVE e tem IP flutuante; o outro está em provisioning ERROR e não é nosso. Por causa da duplicidade, os comandos usam o **UUID**, nunca o nome: `openstack loadbalancer show poi-atividades` falha com "2 loadbalancers found".

| | |
|---|---|
| LB | `57c2b14a-b746-4f34-8719-d0627e409609` |
| VIP | 10.5.8.242 (subnet `provider-sub`, 10.5.8.0/22) |
| IP flutuante | **150.165.85.77** |

## Desenho

| App | Listener | Pool | Membro | Health monitor |
|---|---|---|---|---|
| cpu-bound | `g14-cpu` TCP **14001** | `g14-cpu-pool` ROUND_ROBIN, TCP | `g14-cpu-vm` 10.5.11.212:**8001** | `g14-cpu-hm` TCP |
| memory-bound | `g14-mem` TCP **14002** | `g14-mem-pool` | `g14-mem-vm` 10.5.11.212:**8002** | `g14-mem-hm` TCP |
| io-bound | `g14-io` TCP **14003** | `g14-io-pool` | `g14-io-vm` 10.5.11.212:**8003** | `g14-io-hm` TCP |

Health monitor: `delay 10`, `timeout 5`, `max-retries 3` (3 sucessos para UP), `max-retries-down 3` (3 falhas para DOWN).

```
cliente ─► 150.165.85.77:14001 ─► (VIP 10.5.8.242) listener g14-cpu ─► pool g14-cpu-pool ─► 10.5.11.212:8001 ─► NodePort 30001 ─► pods
```

**Portas 1400x.** Os listeners de um mesmo LB precisam de portas diferentes, e 8001-8003 já são de outro grupo. O grupo 14 já usava 14001-14003 na Atividade 4. Elas estavam ocupadas pelas sobras dessa atividade, que apagamos antes ([Limpeza](#limpeza-da-atividade-4)).

**Listener e pool TCP.** O LB só repassa a conexão (L4) até a porta da VM, sem interpretar HTTP. O timeout de inatividade fica no padrão de 50 s (`timeout_client_data` e `timeout_member_data` = 50000 ms), acima dos `/work` usados (até ~0,5 s; 4 s no teste de saturação).

**Health monitor TCP, não HTTP.** Cada pool tem um único membro, a VM. Com um monitor HTTP em `/health`, uma saturação da memory-bound ou da io-bound (o `/health` espera na fila das 8 vagas do `MAX_INFLIGHT`) marcaria o membro como DOWN, e o pool inteiro passaria a recusar tudo, inclusive as requisições que só estariam lentas. O monitor TCP não oscila sob carga.

Ele continua sabendo do estado da app. Se nenhum pod estiver ready, a readiness probe, que é HTTP em `/health`, tira os pods do Service, e o kube-proxy recusa a conexão no NodePort. Nesse caso, o monitor TCP falha e o LB tira o membro. A checagem de aplicação fica no Kubernetes; o LB só verifica a conexão. Teste ([evidencias/12-lb-sem-endpoints.txt](evidencias/12-lb-sem-endpoints.txt)): com a cpu-bound escalada para 0, `curl 10.5.11.212:8001` foi recusado em 0 ms. O membro `g14-cpu-vm` ficou ERROR em ~30 s e voltou a ONLINE ~20 s depois de reescalar para 2.

O security group da VM já libera 8001-8003 para `0.0.0.0/0`, o que inclui o endereço do amphora do LB na rede provider.

## Limpeza da Atividade 4

A listagem só de leitura ([evidencias/06-lb-listagem-g14.txt](evidencias/06-lb-listagem-g14.txt)) mostrou quatro listeners do grupo 14, de 2026-10-29: `ssh-grupo14` (2214), `app-cpu-grupo14` (14001), `app-memory-grupo14` (14002) e `app-io-grupo14` (14003). Os pools e health monitors deles apontavam para 10.5.10.184, a VM antiga, que já não existe; os membros estavam em ERROR. Se esse IP fosse reatribuído a outra VM, os listeners passariam a mandar tráfego para ela.

`./infra/openstack/lb-g14.sh cleanup-a4` apagou esses recursos pelo UUID, na ordem health monitors → pools (os membros vão junto) → listeners. Antes de cada delete, o script confere se o nome contém `grupo14` e aborta se não contiver. Entre as operações, espera o LB voltar a `provisioning_status=ACTIVE`, porque o Octavia recusa mudanças com 409 enquanto ele está `PENDING_UPDATE`. Saída: [evidencias/07-lb-cleanup-a4.txt](evidencias/07-lb-cleanup-a4.txt).

## Pelo openstack CLI

```bash
source ~/Provisionamento-openrc.sh         # credenciais fora do repositório
./infra/openstack/lb-g14.sh status         # só leitura
./infra/openstack/lb-g14.sh create         # cria os 3 conjuntos g14-*
./infra/openstack/lb-g14.sh delete         # apaga só os g14-*
```

O `create` ([`infra/openstack/lb-g14.sh`](../infra/openstack/lb-g14.sh)) roda, para cada app (exemplo da cpu), sempre esperando o LB ficar ACTIVE entre os passos:

```bash
LB=57c2b14a-b746-4f34-8719-d0627e409609
SUBNET=17de9c72-e5dc-4da0-ae0a-013f7e42400e     # provider-sub
openstack loadbalancer listener create --name g14-cpu --protocol TCP --protocol-port 14001 $LB
openstack loadbalancer pool create --name g14-cpu-pool --listener g14-cpu --protocol TCP --lb-algorithm ROUND_ROBIN
openstack loadbalancer member create --name g14-cpu-vm --address 10.5.11.212 --subnet-id $SUBNET --protocol-port 8001 g14-cpu-pool
openstack loadbalancer healthmonitor create --name g14-cpu-hm --type TCP --delay 10 --timeout 5 \
  --max-retries 3 --max-retries-down 3 g14-cpu-pool
```

A criação dos três levou ~10 min, porque a API do Octavia estava lenta. Ao fim, os três listeners estavam ACTIVE e os membros e monitores ONLINE ([evidencias/08-lb-create.txt](evidencias/08-lb-create.txt)).

## Pelo painel (equivalente)

**Rede → Balanceadores de Carga →** abra o `poi-atividades` com VIP **10.5.8.242**. Há dois com o mesmo nome; confira o VIP. Na aba **Listeners → Criar Listener**, o assistente tem quatro etapas:

1. **Detalhes do listener:** nome `g14-cpu`, protocolo `TCP`, porta `14001`.
2. **Detalhes do pool:** nome `g14-cpu-pool`, algoritmo `ROUND_ROBIN`, protocolo `TCP`.
3. **Membros do pool:** em "Membros externos" (ou adicionando a instância `vm-k8s-grupo-14`), endereço `10.5.11.212`, subnet `provider-sub`, porta `8001`, peso 1. Nome `g14-cpu-vm`.
4. **Detalhes do monitor:** nome `g14-cpu-hm`, tipo `TCP`, atraso 10, tempo limite 5, máx. tentativas 3, máx. tentativas até inativo 3.

Repita para `g14-mem` (14002 → 8002) e `g14-io` (14003 → 8003). Espere o LB voltar a "Ativo" entre um listener e outro.

> **[PRINT]** Painel do LB `poi-atividades` (VIP 10.5.8.242): listeners `g14-cpu`, `g14-mem` e `g14-io`.

> **[PRINT]** Pool `g14-cpu-pool`: membro 10.5.11.212:8001 ONLINE e health monitor TCP.

## Acesso pelo LB, de fora

```bash
curl http://150.165.85.77:14001/health
curl http://150.165.85.77:14002/health
curl http://150.165.85.77:14003/health
curl "http://150.165.85.77:14001/work?iterations=100000"
curl "http://150.165.85.77:14002/work?size_mb=128&passes=4&hold_ms=400"
curl "http://150.165.85.77:14003/work?size_kb=1024"
./scripts/verify.sh 150.165.85.77 14001 14002 14003     # os seis de uma vez
```

Saída ([evidencias/09-lb-acesso.txt](evidencias/09-lb-acesso.txt)):

```
# 150.165.85.77  cpu:14001  mem:14002  io:14003
OK    cpu/health  0.030s  {"status":"ok","app":"cpu-bound","pid":1,"cpus":4}
OK    cpu/work    0.160s  {"iterations":100000,"digest":"34393940dc86f3df","service_ms":130.907,"pid":1}
OK    mem/health  0.030s  {"status":"ok","app":"memory-bound","pid":1,"cpus":4,"max_inflight_per_worker":8}
OK    mem/work    0.432s  {"size_mb":128,"passes":4,"hold_ms":400,"checksum":65536,"service_ms":402.376,"cpu_ms":107.433,"rss_held_mb":127.9,"pid":1}
OK    io/health   0.029s  {"status":"ok","app":"io-bound","pid":1,"cpus":4,"max_inflight_per_worker":8,"data_dir":"/var/tmp/poi-io"}
OK    io/work     0.098s  {"size_kb":1024,"ok":true,"service_ms":69.579,"write_ms":51.965,"read_ms":17.614,"cpu_ms":7.2,"disk_read_kb":1024,"disk_write_kb":1024,"pid":1}
```

Enquanto o membro está DOWN (por exemplo, durante o reboot da VM), o LB aceita a conexão e a fecha sem resposta: `curl: (52) Empty reply from server`.

> **[PRINT]** `curl` de fora nos três `/health` pelo 150.165.85.77.
