# Origem do código das apps

Cópia sem alterações, só para consulta e apresentação. O cluster usa as imagens já publicadas no Docker Hub; nada é construído na VM.

| | |
|---|---|
| Repositório | https://github.com/lucas-s-p/poi_experimentos |
| Branch | `docker` |
| Commit | `a5e7269b76a95d0cc546e8c5d77abb7c595669c5` (".gitignore: ignora *.ova") |
| Arquivos | `docker/entrypoint.sh`, `.dockerignore`, `<app>/app/`, `<app>/Dockerfile`, `<app>/requirements.txt` |

| App | Imagem | Porta |
|---|---|---|
| `cpu-bound/` | `lucassousapereira/poi-cpu:1.0` | 8001 |
| `memory-bound/` | `lucassousapereira/poi-mem:1.0` | 8002 |
| `io-bound/` | `lucassousapereira/poi-io:1.0` | 8003 |

O layout é o mesmo do repositório de origem. O contexto de build é este diretório (`apps/`), por exemplo:

```bash
docker build -f cpu-bound/Dockerfile -t lucassousapereira/poi-cpu:1.0 .
```

Para conferir que a cópia é idêntica:

```bash
git clone -b docker https://github.com/lucas-s-p/poi_experimentos /tmp/poi_experimentos
git -C /tmp/poi_experimentos checkout a5e7269
for f in docker/entrypoint.sh .dockerignore $(cd apps && find cpu-bound memory-bound io-bound -type f); do
  cmp "/tmp/poi_experimentos/$f" "apps/$f"; done
```
