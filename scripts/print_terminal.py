#!/usr/bin/env python3
"""Gera um PNG com aparência de terminal a partir da saída real de um comando.

    python scripts/print_terminal.py SAIDA.txt IMAGEM.png --prompt 'ubuntu@vm-k8s-grupo-14:~$' --cmd 'kubectl get pods'

O texto de SAIDA.txt é desenhado sem alterações, abaixo da linha do prompt com o comando.
Usado para registrar cada passo da Atividade 5.2 em docs/prints/.
"""
import argparse
import re
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

FONTES = ["C:/Windows/Fonts/consola.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
          "C:/Windows/Fonts/cour.ttf"]
FUNDO, TEXTO, PROMPT, COMANDO, BARRA = "#1e1e1e", "#d4d4d4", "#6a9955", "#ffffff", "#323233"
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def fonte(tamanho):
    for f in FONTES:
        if Path(f).exists():
            return ImageFont.truetype(f, tamanho)
    return ImageFont.load_default()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("saida")
    ap.add_argument("imagem")
    ap.add_argument("--prompt", default="ubuntu@vm-k8s-grupo-14:~$")
    ap.add_argument("--cmd", required=True)
    ap.add_argument("--titulo", default="")
    ap.add_argument("--tamanho", type=int, default=15)
    ap.add_argument("--max-colunas", type=int, default=200)
    a = ap.parse_args()

    texto = ANSI.sub("", Path(a.saida).read_text(encoding="utf-8", errors="replace"))
    linhas = [l.replace("\t", "    ")[: a.max_colunas] for l in texto.rstrip("\n").splitlines()]
    f = fonte(a.tamanho)
    larg_c = f.getbbox("M")[2]
    alt_l = int(a.tamanho * 1.35)
    # comando longo quebrado em linhas (largura da saída, mínimo 80 colunas), para a imagem caber na página
    largura_cols = max([len(l) for l in linhas] + [80])
    cmd_linhas, resto, primeira = [], a.cmd, True
    while resto:
        cab = (len(a.prompt) + 1) if primeira else 2
        cabe = largura_cols - cab
        if len(resto) <= cabe:
            corte = len(resto)
        else:
            corte = resto.rfind(" ", 0, cabe - 2)
            corte = corte if corte > 0 else cabe - 2
        trecho, resto = resto[:corte], resto[corte:].lstrip()
        cmd_linhas.append(trecho + (" \\" if resto else ""))
        primeira = False
    colunas = max([len(a.prompt) + 1 + len(cmd_linhas[0])] + [len(l) for l in linhas] + [60])
    margem, barra = 14, 30
    largura = margem * 2 + colunas * larg_c
    altura = barra + margem * 2 + alt_l * (len(linhas) + len(cmd_linhas))

    img = Image.new("RGB", (largura, altura), FUNDO)
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, largura, barra], fill=BARRA)
    for i, cor in enumerate(["#ff5f57", "#febc2e", "#28c840"]):
        d.ellipse([12 + i * 20, 9, 24 + i * 20, 21], fill=cor)
    if a.titulo:
        d.text((80, 7), a.titulo, font=fonte(13), fill="#cccccc")

    y = barra + margem
    d.text((margem, y), a.prompt, font=f, fill=PROMPT)
    d.text((margem + (len(a.prompt) + 1) * larg_c, y), cmd_linhas[0], font=f, fill=COMANDO)
    for c in cmd_linhas[1:]:
        y += alt_l
        d.text((margem + 2 * larg_c, y), c, font=f, fill=COMANDO)
    for l in linhas:
        y += alt_l
        d.text((margem, y), l, font=f, fill=TEXTO)
    img.save(a.imagem)


if __name__ == "__main__":
    main()
