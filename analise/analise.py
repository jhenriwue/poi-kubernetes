#!/usr/bin/env python3
"""Análise dos testes de carga da Atividade 5.2.

Lê resultados/<app>-<cenario>/ (k6 na VM de carga, coletor na VM do cluster) e gera, em docs/graficos/:
  <app>-atendimento.png      vazão, latência p95 e demanda não atendida ao longo do teste, uma linha
                             por cenário;
  <app>-recursos.png         réplicas prontas, CPU reservada, CPU usada e memória ao longo do teste;
  <app>-comparacao.png       latência p95, erros e CPU reservada por degrau de carga, por cenário;
  piloto-<app>.png           piloto em rampa: vazão e latência em função da taxa oferecida;
  resumo.csv / resumo.md     métricas por app, cenário e degrau.

    python analise/analise.py [--resultados resultados] [--saida docs/graficos]

Dependências: pandas, matplotlib (analise/requirements.txt).
"""
import argparse
import gzip
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
import numpy as np  # noqa: E402
import pandas as pd  # noqa: E402

APPS = {"cpu": "cpu-bound", "mem": "memory-bound", "io": "io-bound"}
CENARIOS = ["ref", "hpa-1", "hpa-2", "vpa-1", "vpa-2"]
NOMES = {
    "ref": "Referência (2 réplicas fixas)",
    "hpa-1": "HPA 1 (conservadora)",
    "hpa-2": "HPA 2 (agressiva)",
    "vpa-1": "VPA 1 (Recreate)",
    "vpa-2": "VPA 2 (InPlaceOrRecreate)",
}
# referência em cinza neutro; políticas nos slots categóricos 1-4, em ordem fixa
CORES = {"ref": "#666666", "hpa-1": "#257de0", "hpa-2": "#f47230", "vpa-1": "#00b894", "vpa-2": "#f2a600"}
ESTILO = {"ref": "-", "hpa-1": "-", "hpa-2": "-", "vpa-1": "--", "vpa-2": "--"}
# perfil "degraus" de loadtest/carga.js: (nome, início s, fim s, fração da REF)
ESTAGIOS = [("ocioso", 0, 120, 0.1), ("baixa", 120, 300, 0.25), ("média", 300, 480, 0.5),
            ("alta", 480, 660, 1.0), ("pico", 660, 840, 1.5), ("descida", 840, 960, 0.25)]
RAMPA = 20     # s de transição no início de cada degrau, fora das médias
JANELA = 10    # s por ponto nas linhas do tempo
TEXTO, TEXTO2, GRADE = "#191919", "#666666", "#e6e6e6"

plt.rcParams.update({
    "font.size": 11, "axes.edgecolor": "#bbbbbb", "axes.labelcolor": TEXTO2, "xtick.color": TEXTO2,
    "ytick.color": TEXTO2, "axes.titlesize": 11, "axes.titleweight": "bold", "axes.titlecolor": TEXTO,
    "axes.grid": True, "grid.color": GRADE, "grid.linewidth": 0.8, "axes.spines.top": False,
    "axes.spines.right": False, "legend.frameon": False, "figure.dpi": 110, "lines.linewidth": 2,
})


def ler_k6(d):
    arq = d / "carga" / "k6.csv.gz"
    with gzip.open(arq, "rt") as f:
        df = pd.read_csv(f, usecols=["metric_name", "timestamp", "metric_value", "expected_response"])
    df["ok"] = df.expected_response.astype(str).str.lower().eq("true")
    return df[df.metric_name.isin(["http_req_duration", "http_reqs", "http_req_failed", "dropped_iterations"])]


def ler_ref(d):
    for linha in (d / "carga" / "k6.log").read_text(errors="replace").splitlines():
        if "REF=" in linha:
            return float(linha.split("REF=")[1].split(":")[0])
    return np.nan


def ler_vmstat(d):
    arq = d / "carga" / "gerador-vmstat.txt"
    if not arq.exists():
        return pd.Series(dtype=float)
    linhas = [l.split() for l in arq.read_text().splitlines()[2:] if l.strip() and l.split()[0].isdigit()]
    # colunas do vmstat -t: ... us sy id wa st [gu] data hora; "id" é a 15ª coluna
    return pd.Series([100 - float(l[14]) for l in linhas], dtype=float)


def carregar(d, app):
    k6 = ler_k6(d)
    t0 = k6.timestamp.min()
    k6 = k6.assign(t=k6.timestamp - t0)
    pods = pd.read_csv(d / "cluster" / "pods.csv")
    pods = pods[(pods.app == f"poi-{app}")].assign(t=lambda x: x.ts - t0)
    vivos = pods[(pods.fase == "Running") & (pods.estado.isna())]
    por_ts = vivos.groupby("t").agg(prontas=("pronto", "sum"), cpu_res=("req_cpu_m", "sum"),
                                    cpu_uso=("cpu_m", "sum"), mem_res=("req_mem_mi", "sum"),
                                    mem_uso=("mem_mi", "sum"), pods=("pod", "count")).reset_index()
    reinicios = pods.groupby("pod").reinicios.max().sum() - pods.groupby("pod").reinicios.min().sum()
    return k6, por_ts, int(reinicios), ler_vmstat(d), ler_ref(d)


def serie_temporal(k6, por_ts):
    b = lambda t: (t // JANELA) * JANELA  # noqa: E731
    dur = k6[(k6.metric_name == "http_req_duration") & k6.ok]
    reqs = k6[(k6.metric_name == "http_reqs") & k6.ok]
    falhas = k6[k6.metric_name == "http_req_failed"]
    s = pd.DataFrame({
        "vazao": reqs.groupby(b(reqs.t)).size() / JANELA,
        "p95": dur.groupby(b(dur.t)).metric_value.quantile(0.95),
    })
    # demanda não atendida: respostas com erro + requisições que o k6 não chegou a enviar (dropped_iterations)
    drop = k6[k6.metric_name == "dropped_iterations"]
    nf = falhas.groupby(b(falhas.t)).metric_value.agg(["sum", "count"])
    nd = drop.groupby(b(drop.t)).metric_value.sum()
    nf = nf.join(nd.rename("drop"), how="outer").fillna(0)
    s["erros"] = (nf["sum"] + nf["drop"]) / (nf["count"] + nf["drop"]).replace(0, np.nan) * 100
    c = por_ts.groupby(b(por_ts.t))[["prontas", "cpu_res", "cpu_uso", "mem_res", "mem_uso"]].mean()
    return s.join(c, how="outer").sort_index()


def taxa(ref, frac):
    """Taxa de cada degrau como o carga.js calcula: Math.max(1, Math.round(REF * fração)). O Math.round do
    JavaScript arredonda 0,5 para cima (22,5 vira 23), diferente do round do Python, que arredonda para o par."""
    return max(1, int(np.floor(ref * frac + 0.5)))


def resumo_estagios(app, cen, k6, por_ts, reinicios, cpu_gerador, ref):
    dur = k6[(k6.metric_name == "http_req_duration") & k6.ok]
    reqs = k6[(k6.metric_name == "http_reqs") & k6.ok]
    falhas = k6[k6.metric_name == "http_req_failed"]
    drop = k6[k6.metric_name == "dropped_iterations"]
    linhas = []
    for nome, a, b, frac in ESTAGIOS:
        ini = a + (RAMPA if a else 0)
        sel = lambda df: df[(df.t >= ini) & (df.t < b)]  # noqa: E731
        d, r, f, c = sel(dur), sel(reqs), sel(falhas), sel(por_ts)
        linhas.append({
            "app": APPS[app], "cenario": cen, "degrau": nome, "taxa_oferecida": taxa(ref, frac),
            "vazao_req_s": round(len(r) / (b - ini), 2),
            "p50_ms": round(d.metric_value.quantile(0.5), 1) if len(d) else np.nan,
            "p95_ms": round(d.metric_value.quantile(0.95), 1) if len(d) else np.nan,
            "p99_ms": round(d.metric_value.quantile(0.99), 1) if len(d) else np.nan,
            "erros_pct": round((f.metric_value.sum() + sel(drop).metric_value.sum()) * 100
                               / (len(f) + sel(drop).metric_value.sum()), 2) if len(f) else np.nan,
            "descartadas": int(sel(drop).metric_value.sum()),
            "replicas_prontas": round(c.prontas.mean(), 2), "cpu_reservada_m": round(c.cpu_res.mean()),
            "cpu_usada_m": round(c.cpu_uso.mean()), "mem_reservada_mi": round(c.mem_res.mean()),
            "mem_usada_mi": round(c.mem_uso.mean()), "reinicios_no_teste": reinicios,
            "cpu_gerador_max_pct": round(cpu_gerador.max(), 1) if len(cpu_gerador) else np.nan,
        })
    return linhas


def faixas(ax, rotulos=False):
    for i, (nome, a, b, _) in enumerate(ESTAGIOS):
        if i % 2:
            ax.axvspan(a / 60, b / 60, color="#f5f5f5", zorder=0, lw=0)
        if rotulos:
            ax.text((a + b) / 120, 1.02, nome, transform=ax.get_xaxis_transform(), ha="center", va="bottom",
                    fontsize=9, color=TEXTO2)


PARTES = {
    "atendimento": ("atendimento da demanda",
                    [("vazao", "Vazão atendida: respostas com sucesso (req/s)", False),
                     ("p95", "Latência p95 das respostas com sucesso (ms, escala log)", True),
                     ("erros", "Demanda não atendida: erros + não enviadas (%)", False)]),
    "recursos": ("réplicas e recursos",
                 [("prontas", "Réplicas prontas", False),
                  ("cpu_res", "CPU reservada pela app (requests, milicores)", False),
                  ("cpu_uso", "CPU usada pela app (milicores)", False),
                  ("mem", "", False)]),
}


def grafico_linha_do_tempo(app, series, ref, saida):
    """Duas figuras por app: <app>-atendimento.png e <app>-recursos.png."""
    for parte, (subtitulo, paineis) in PARTES.items():
        paineis = [(("mem_uso", "Memória em uso (MiB)", False) if app != "mem" else
                    ("mem_res", "Memória reservada pela app (requests, MiB)", False)) if c == "mem" else (c, t, lg)
                   for c, t, lg in paineis]
        fig, eixos = plt.subplots(len(paineis), 1, figsize=(8, 2.25 * len(paineis) + 0.9), sharex=True)
        for i, (ax, (col, titulo, log)) in enumerate(zip(eixos, paineis)):
            faixas(ax, rotulos=(i == 0))
            for cen in CENARIOS:
                if cen in series:
                    s = series[cen][col].dropna()
                    ax.plot(s.index / 60, s.values, ESTILO[cen], color=CORES[cen], label=NOMES[cen],
                            lw=1.6 if col in ("vazao", "p95") else 2)
            if col == "vazao":
                x, y = [], []
                for _, a, b, frac in ESTAGIOS:
                    x += [a / 60, b / 60]
                    y += [taxa(ref, frac)] * 2
                ax.plot(x, y, ":", color=TEXTO, lw=1.5, label="Taxa oferecida")
            if log:
                ax.set_yscale("log")
            ax.set_title(titulo, loc="left", pad=18 if i == 0 else 6)
            ax.set_ylim(bottom=0 if not log else None)
        eixos[-1].set_xlabel("Tempo desde o início do teste (min)")
        eixos[-1].set_xlim(0, (ESTAGIOS[-1][2] + 180) / 60)
        h, l = eixos[0].get_legend_handles_labels()
        fig.legend(h, l, loc="upper center", ncol=2, bbox_to_anchor=(0.5, 1.0))
        fig.suptitle(f"{APPS[app]}: {subtitulo} ao longo do teste de carga", y=1.05, fontweight="bold", color=TEXTO)
        fig.tight_layout(rect=(0, 0, 1, 0.9 if parte == "atendimento" else 0.92))
        fig.savefig(saida / f"{app}-{parte}.png", bbox_inches="tight", dpi=150)
        plt.close(fig)


def grafico_comparacao(app, tab, saida):
    t = tab[tab.app == APPS[app]]
    cens = [c for c in CENARIOS if c in set(t.cenario)]
    graus = [e[0] for e in ESTAGIOS]
    medidas = [("p95_ms", "Latência p95 por degrau (ms, escala log)", True),
               ("erros_pct", "Demanda não atendida por degrau: erros + não enviadas (%)", False),
               ("cpu_reservada_m", "CPU reservada média por degrau (milicores)", False)]
    fig, eixos = plt.subplots(len(medidas), 1, figsize=(8, 2.7 * len(medidas) + 0.6))
    larg = 0.8 / len(cens)
    x = np.arange(len(graus))
    for ax, (col, titulo, log) in zip(eixos, medidas):
        for i, cen in enumerate(cens):
            v = t[t.cenario == cen].set_index("degrau").reindex(graus)[col]
            ax.bar(x + (i - (len(cens) - 1) / 2) * larg, v.values, larg * 0.92, color=CORES[cen], label=NOMES[cen])
        ax.set_xticks(x, [f"{g}\n{int(o)} req/s" for g, o in
                          zip(graus, t[t.cenario == cens[0]].set_index("degrau").reindex(graus).taxa_oferecida)])
        if log:
            ax.set_yscale("log")
        ax.set_title(titulo, loc="left")
        ax.grid(axis="x", visible=False)
    h, l = eixos[0].get_legend_handles_labels()
    fig.legend(h, l, loc="upper center", ncol=3, bbox_to_anchor=(0.5, 1.0))
    fig.suptitle(f"{APPS[app]}: comparação entre cenários", y=1.035, fontweight="bold", color=TEXTO)
    fig.tight_layout(rect=(0, 0, 1, 0.95))
    fig.savefig(saida / f"{app}-comparacao.png", bbox_inches="tight", dpi=150)
    plt.close(fig)


def grafico_piloto(app, d, saida):
    k6, por_ts, _, cpu_g, ref = carregar(d, app)
    s = serie_temporal(k6, por_ts)
    s = s[s.index < 360]
    oferecida = 1 + (ref * 3 - 1) * (s.index + JANELA / 2) / 360
    fig, eixos = plt.subplots(3, 1, figsize=(9, 8), sharex=True)
    eixos[0].plot(oferecida, s.vazao, color=CORES["ref"], label="Vazão atendida (respostas com sucesso)")
    eixos[0].plot(oferecida, oferecida, ":", color=TEXTO, lw=1.5, label="Taxa oferecida")
    eixos[0].set_title("Vazão atendida (req/s)", loc="left")
    eixos[0].legend(loc="upper left")
    eixos[1].plot(oferecida, s.p95, color=CORES["ref"])
    eixos[1].set_yscale("log")
    eixos[1].set_title("Latência p95 das respostas com sucesso (ms, escala log)", loc="left")
    eixos[2].plot(oferecida, s.erros, color=CORES["ref"])
    eixos[2].set_title("Demanda não atendida: erros + não enviadas (%)", loc="left")
    eixos[2].set_ylim(0, 100)
    eixos[2].set_xlabel("Taxa oferecida (req/s)")
    fig.suptitle(f"Piloto {APPS[app]}: 2 réplicas fixas, carga em rampa até {int(ref * 3)} req/s",
                 fontweight="bold", color=TEXTO)
    fig.tight_layout()
    fig.savefig(saida / f"piloto-{app}.png", bbox_inches="tight", dpi=130)
    plt.close(fig)
    return s.assign(oferecida=oferecida.values), cpu_g


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--resultados", default="resultados")
    ap.add_argument("--saida", default="docs/graficos")
    a = ap.parse_args()
    res, saida = Path(a.resultados), Path(a.saida)
    saida.mkdir(parents=True, exist_ok=True)

    for app in APPS:
        d = res / f"{app}-ref-rampa"
        if (d / "carga" / "k6.csv.gz").exists():
            s, cpu_g = grafico_piloto(app, d, saida)
            s.round(1).to_csv(saida / f"piloto-{app}.csv")
            print(f"piloto {app}: CPU máx. do gerador {cpu_g.max():.0f}%")

    linhas, series = [], {}
    for app in APPS:
        series[app] = {}
        for cen in CENARIOS:
            d = res / f"{app}-{cen}"
            if not (d / "carga" / "k6.csv.gz").exists():
                continue
            k6, por_ts, rein, cpu_g, ref = carregar(d, app)
            series[app][cen] = serie_temporal(k6, por_ts)
            linhas += resumo_estagios(app, cen, k6, por_ts, rein, cpu_g, ref)
            series[app]["_ref"] = ref
    if not linhas:
        return
    tab = pd.DataFrame(linhas)
    tab.to_csv(saida / "resumo.csv", index=False)
    try:
        md = tab.to_markdown(index=False)
    except ImportError:  # to_markdown depende do pacote tabulate
        md = tab.to_string(index=False)
    (saida / "resumo.md").write_text(md, encoding="utf-8")
    for app, s in series.items():
        ref = s.pop("_ref", None)
        if s:
            grafico_linha_do_tempo(app, s, ref, saida)
            grafico_comparacao(app, tab, saida)
    print(tab.to_string(index=False))


if __name__ == "__main__":
    main()
