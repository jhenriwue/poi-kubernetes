#!/usr/bin/env python3
"""Gera versões recortadas dos prints de describe para o relatório da Atividade 5.2.

Os describes completos têm linhas de até 180 colunas, e a imagem fica ilegível na largura da página. O recorte
mantém só os blocos discutidos no texto, na ordem original, compacta o alinhamento das primeiras linhas e corta as
linhas longas em LARGURA colunas, marcando o corte com "…". Linhas omitidas aparecem como "  [...]".

    python scripts/recortar_print.py

Lê docs/prints/<nome>.txt e grava docs/prints/recortes/<nome>.txt e .png (via scripts/print_terminal.py).
"""
import re
import subprocess
import sys
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
PRINTS = RAIZ / "docs" / "prints"
LARGURA = 100

# nome -> (comando mostrado no print, lista de blocos (regex de início, regex de fim inclusive))
HPA = [(r"^Reference:", r"^Max replicas:"), (r"^(Deployment|StatefulSet) pods:", None),
       (r"^Conditions:", None), (r"^Events:", None)]
VPA = [(r"^      Max Allowed:", r"^      Min Allowed:"), (r"^    Update Mode:", None),
       (r"^  Recommendation:", None), (r"^Events:", None)]
RECORTES = {
    "cpu-hpa-2-05b-describe-hpa": ("kubectl -n poi describe hpa poi-cpu", HPA),
    "mem-hpa-1-05b-describe-hpa": ("kubectl -n poi describe hpa poi-mem", HPA),
    "io-hpa-2-05b-describe-hpa": ("kubectl -n poi describe hpa poi-io", HPA),
    "cpu-vpa-1-05b-describe-vpa": ("kubectl -n poi describe vpa poi-cpu", VPA),
}


def recuo(l):
    return len(l) - len(l.lstrip())


def recortar(linhas, blocos):
    """Cada bloco vai da linha que casa com o início até a que casa com o fim (ou só a do início) e inclui as
    linhas mais indentadas que vêm logo abaixo, que são os valores da última chave."""
    manter = [False] * len(linhas)
    for ini, fim in blocos:
        i = next(k for k, l in enumerate(linhas) if re.search(ini, l))
        j = i if fim is None else next(k for k in range(i, len(linhas)) if re.search(fim, linhas[k]))
        while j + 1 < len(linhas) and linhas[j + 1].strip() and recuo(linhas[j + 1]) > recuo(linhas[i]):
            j += 1
        for k in range(i, j + 1):
            manter[k] = True
    saida, pulou = [], False
    for l, m in zip(linhas, manter):
        if not m:
            pulou = True
            continue
        if pulou and saida:
            saida.append("  [...]")
        pulou = False
        l = re.sub(r"^(\S[^:]*:)\s{3,}", r"\1  ", l)  # compacta o alinhamento de "Chave:      valor"
        saida.append(l if len(l) <= LARGURA else l[: LARGURA - 1] + "…")
    return saida


def main():
    destino = PRINTS / "recortes"
    destino.mkdir(exist_ok=True)
    for nome, (cmd, blocos) in RECORTES.items():
        linhas = (PRINTS / f"{nome}.txt").read_text(encoding="utf-8").rstrip("\n").splitlines()
        txt = destino / f"{nome}.txt"
        txt.write_text("\n".join(recortar(linhas, blocos)) + "\n", encoding="utf-8")
        subprocess.run([sys.executable, str(RAIZ / "scripts" / "print_terminal.py"), str(txt),
                        str(destino / f"{nome}.png"), "--prompt", "ubuntu@vm-k8s-grupo-14:~/poi-kubernetes$",
                        "--cmd", cmd, "--titulo", f"{nome} (recorte)", "--max-colunas", str(LARGURA)], check=True)
        print(destino / f"{nome}.png")


if __name__ == "__main__":
    main()
