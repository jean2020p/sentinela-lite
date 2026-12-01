#!/usr/bin/env python3
"""Confere todos os links internos da documentação (.md): o arquivo existe e, quando o
link aponta para uma seção (#âncora), a seção existe (âncoras geradas como o GitHub faz).
Uso: python3 testes/ci/links_docs.py   (na raiz do repositório)"""
import os
import re
import subprocess
import sys

LINK = re.compile(r'\]\(([^)\s]+)\)')


def slug(t):
    t = re.sub(r'<[^>]+>', '', t).strip().lower()
    t = re.sub(r'[^\w\s-]', '', t, flags=re.UNICODE)
    return t.replace(' ', '-')


def ancoras(caminho):
    vistos, res, codigo = {}, set(), False
    for l in open(caminho, encoding='utf-8').read().split('\n'):
        if l.startswith('```'):
            codigo = not codigo
        m = None if codigo else re.match(r'^#{1,6} (.+)$', l)
        if m:
            s = slug(m.group(1))
            if s in vistos:
                vistos[s] += 1; s = f'{s}-{vistos[s]}'
            else:
                vistos[s] = 0
            res.add(s)
    return res


arquivos = [f for f in subprocess.run(['git', 'ls-files', '*.md'], capture_output=True, text=True).stdout.split()]
cache, quebrados = {}, 0
for p in arquivos:
    codigo = False
    for n, l in enumerate(open(p, encoding='utf-8').read().split('\n'), 1):
        if l.startswith('```'):
            codigo = not codigo
        if codigo:
            continue
        for alvo in LINK.findall(l):
            if re.match(r'^[a-z]+:', alvo):
                continue
            caminho, _, a = alvo.partition('#')
            destino = p if not caminho else os.path.normpath(os.path.join(os.path.dirname(p), caminho))
            if not os.path.exists(destino):
                print(f'  [FALHOU] {p}:{n}: {alvo} (arquivo não existe)'); quebrados += 1; continue
            if a and destino.endswith('.md'):
                cache.setdefault(destino, ancoras(destino))
                if a not in cache[destino]:
                    print(f'  [FALHOU] {p}:{n}: {alvo} (seção não existe)'); quebrados += 1
print(f'  {len(arquivos)} arquivos .md conferidos, {quebrados} link(s) quebrado(s)')
sys.exit(1 if quebrados else 0)
