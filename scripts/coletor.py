#!/usr/bin/env python3
"""Coletor de métricas do cluster durante os testes de carga (roda na VM do cluster).

A cada INTERVALO segundos grava, no diretório de saída:
  pods.csv   um registro por pod do namespace poi: fase, pronto, CPU e memória medidas (API de métricas),
             requests e limits atuais (spec do pod, que reflete redimensionamentos do VPA) e reinícios;
  hpa.csv    réplicas atuais e desejadas e valor atual de cada métrica, por HPA;
  vpa.csv    recomendação do VPA (target, lowerBound, upperBound) de CPU e memória, por VPA;
  no.csv     CPU e memória do nó.

    python3 scripts/coletor.py DIR_SAIDA --duracao 1000 [--intervalo 5]

Termina sozinho depois de --duracao segundos, ou ao receber SIGTERM.
"""
import argparse
import csv
import json
import signal
import subprocess
import sys
import time
from pathlib import Path

NS = "poi"
parar = False


def kubectl_json(*args):
    r = subprocess.run(["kubectl", *args, "-o", "json"], capture_output=True, text=True, timeout=20)
    return json.loads(r.stdout) if r.returncode == 0 and r.stdout else {}


def raw(path):
    r = subprocess.run(["kubectl", "get", "--raw", path], capture_output=True, text=True, timeout=20)
    return json.loads(r.stdout) if r.returncode == 0 and r.stdout else {}


def cpu_m(v):
    if v is None or v == "":
        return ""
    v = str(v)
    if v.endswith("n"):
        return round(int(v[:-1]) / 1e6, 1)
    if v.endswith("u"):
        return round(int(v[:-1]) / 1e3, 1)
    if v.endswith("m"):
        return float(v[:-1])
    return float(v) * 1000


def mem_mi(v):
    if v is None or v == "":
        return ""
    v = str(v)
    for suf, mult in (("Ki", 1 / 1024), ("Mi", 1), ("Gi", 1024), ("k", 1e3 / 2**20), ("M", 1e6 / 2**20),
                      ("G", 1e9 / 2**20)):
        if v.endswith(suf):
            return round(float(v[: -len(suf)]) * mult, 1)
    return round(float(v) / 2**20, 1)


def app_de(labels):
    return (labels or {}).get("app.kubernetes.io/name", "")


def amostra(ts, w):
    pods = kubectl_json("-n", NS, "get", "pods").get("items", [])
    uso = {p["metadata"]["name"]: p["containers"][0]["usage"]
           for p in raw(f"/apis/metrics.k8s.io/v1beta1/namespaces/{NS}/pods").get("items", []) if p.get("containers")}
    for p in pods:
        nome = p["metadata"]["name"]
        c = p["spec"]["containers"][0]
        res = c.get("resources", {})
        st = (p.get("status", {}).get("containerStatuses") or [{}])[0]
        pronto = any(x["type"] == "Ready" and x["status"] == "True" for x in p.get("status", {}).get("conditions", []))
        u = uso.get(nome, {})
        w["pods"].writerow([ts, app_de(p["metadata"].get("labels")), nome, p.get("status", {}).get("phase", ""),
                            int(pronto), cpu_m(u.get("cpu")), mem_mi(u.get("memory")),
                            cpu_m(res.get("requests", {}).get("cpu")), cpu_m(res.get("limits", {}).get("cpu")),
                            mem_mi(res.get("requests", {}).get("memory")), mem_mi(res.get("limits", {}).get("memory")),
                            st.get("restartCount", 0), "terminating" if p["metadata"].get("deletionTimestamp") else ""])

    for h in kubectl_json("-n", NS, "get", "hpa").get("items", []):
        s = h.get("status", {})
        atuais = []
        for m in s.get("currentMetrics") or []:
            r = m.get("resource", {})
            atuais.append(f"{r.get('name')}={r.get('current', {}).get('averageUtilization', '')}%")
        w["hpa"].writerow([ts, app_de(h["metadata"].get("labels")), h["metadata"]["labels"].get("poi/politica", ""),
                           s.get("currentReplicas", ""), s.get("desiredReplicas", ""), " ".join(atuais)])

    for v in kubectl_json("-n", NS, "get", "vpa").get("items", []):
        recs = (v.get("status", {}).get("recommendation") or {}).get("containerRecommendations") or [{}]
        r = recs[0]
        w["vpa"].writerow([ts, app_de(v["metadata"].get("labels")), v["metadata"]["labels"].get("poi/politica", ""),
                           cpu_m(r.get("target", {}).get("cpu")), mem_mi(r.get("target", {}).get("memory")),
                           cpu_m(r.get("lowerBound", {}).get("cpu")), mem_mi(r.get("lowerBound", {}).get("memory")),
                           cpu_m(r.get("upperBound", {}).get("cpu")), mem_mi(r.get("upperBound", {}).get("memory"))])

    for n in raw("/apis/metrics.k8s.io/v1beta1/nodes").get("items", []):
        w["no"].writerow([ts, n["metadata"]["name"], cpu_m(n["usage"]["cpu"]), mem_mi(n["usage"]["memory"])])


def main():
    global parar
    ap = argparse.ArgumentParser()
    ap.add_argument("saida")
    ap.add_argument("--duracao", type=float, default=1200)
    ap.add_argument("--intervalo", type=float, default=5)
    a = ap.parse_args()
    out = Path(a.saida)
    out.mkdir(parents=True, exist_ok=True)

    cab = {
        "pods": ["ts", "app", "pod", "fase", "pronto", "cpu_m", "mem_mi", "req_cpu_m", "lim_cpu_m", "req_mem_mi",
                 "lim_mem_mi", "reinicios", "estado"],
        "hpa": ["ts", "app", "politica", "replicas_atuais", "replicas_desejadas", "metricas"],
        "vpa": ["ts", "app", "politica", "alvo_cpu_m", "alvo_mem_mi", "min_cpu_m", "min_mem_mi", "max_cpu_m",
                "max_mem_mi"],
        "no": ["ts", "no", "cpu_m", "mem_mi"],
    }
    arquivos = {k: open(out / f"{k}.csv", "w", newline="") for k in cab}
    w = {k: csv.writer(f) for k, f in arquivos.items()}
    for k, c in cab.items():
        w[k].writerow(c)

    def sair(*_):
        global parar
        parar = True

    signal.signal(signal.SIGTERM, sair)
    signal.signal(signal.SIGINT, sair)

    fim = time.time() + a.duracao
    prox = time.time()
    while not parar and time.time() < fim:
        ts = round(time.time(), 1)
        try:
            amostra(ts, w)
        except Exception as e:  # uma amostra perdida não interrompe a coleta
            print(f"{ts}: erro na amostra: {e}", file=sys.stderr)
        for f in arquivos.values():
            f.flush()
        prox += a.intervalo
        time.sleep(max(0, prox - time.time()))
    for f in arquivos.values():
        f.close()


if __name__ == "__main__":
    main()
