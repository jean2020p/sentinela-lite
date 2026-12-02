#!/usr/bin/env python3
"""Faixas de IP por país (Sentinela Lite): baixa as listas OFICIAIS dos cinco registros
regionais da internet (LACNIC, ARIN, RIPE NCC, APNIC, AFRINIC; "delegated-*-extended-latest",
atualizadas todo dia, sem token e sem limite) e grava, na pasta das listas:

  paises-permitidos.conf  faixas dos países permitidos (GEO_PAISES), no formato do nginx
                          ("<faixa> 1;"). O nginx bloqueia quem não está nelas (GEOBLOQUEIO=1).
  paises.db               todas as faixas com o país ("4|6 <início> <fim> <PAÍS>"), para o
                          painel mostrar de onde vêm os acessos.

Segurança: se algum download falha, nada é trocado (fica a lista anterior). Sem lista
anterior, o arquivo dos permitidos libera TODOS (ninguém é bloqueado por país por falta de
dado). Depois de trocar, roda "nginx -t" e recarrega; se o nginx recusar, volta o anterior.

Uso:  geo-paises.py --listas <pasta> --paises BR[,PT...] [--fonte <pasta com os 5 arquivos>]
      [--sem-recarregar]
Só biblioteca padrão do Python 3."""
import argparse
import ipaddress
import os
import shutil
import subprocess
import sys
import time
import urllib.request

FONTES = {
    "lacnic": "https://ftp.lacnic.net/pub/stats/lacnic/delegated-lacnic-extended-latest",
    "arin": "https://ftp.arin.net/pub/stats/arin/delegated-arin-extended-latest",
    "ripencc": "https://ftp.ripe.net/pub/stats/ripencc/delegated-ripencc-extended-latest",
    "apnic": "https://ftp.apnic.net/stats/apnic/delegated-apnic-extended-latest",
    "afrinic": "https://ftp.afrinic.net/pub/stats/afrinic/delegated-afrinic-extended-latest",
}
LIBERA_TUDO = ("# Sem a lista de países ainda: NINGUÉM é bloqueado por país (falha aberta).\n"
               "0.0.0.0/0 1;\n::/0 1;\n")
REDES_LOCAIS = ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "127.0.0.1/32", "169.254.0.0/16",
                "::1/128", "fc00::/7", "fe80::/10")


def baixar(url, tentativas=3):
    erro = None
    for t in range(tentativas):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "sentinela-lite-geo/1.2"})
            with urllib.request.urlopen(req, timeout=180) as r:
                return r.read().decode("ascii", "replace")
        except Exception as x:   # noqa: BLE001 (rede: qualquer falha conta)
            erro = x
            time.sleep(5 * (t + 1))
    raise RuntimeError(f"não consegui baixar {url}: {erro}")


def ler_registro(texto):
    """Linhas "reg|PAIS|ipv4|inicio|quantidade|data|status|..." -> [(versão, início_int, fim_int, PAÍS)]."""
    saida = []
    for linha in texto.splitlines():
        if not linha or linha[0] == "#":
            continue
        p = linha.split("|")
        if len(p) < 7 or p[2] not in ("ipv4", "ipv6") or p[6] not in ("allocated", "assigned"):
            continue
        cc = p[1].upper()
        if len(cc) != 2 or not cc.isalpha():
            continue
        try:
            if p[2] == "ipv4":
                ini = int(ipaddress.IPv4Address(p[3]))
                saida.append((4, ini, ini + int(p[4]) - 1, cc))
            else:
                rede = ipaddress.IPv6Network(f"{p[3]}/{int(p[4])}", strict=False)
                saida.append((6, int(rede.network_address), int(rede.broadcast_address), cc))
        except ValueError:
            continue
    return saida


def juntar(faixas):
    """Ordena e junta faixas vizinhas do mesmo país (a lista fica bem menor)."""
    faixas.sort()
    saida = []
    for v, a, b, cc in faixas:
        if saida and saida[-1][0] == v and saida[-1][3] == cc and saida[-1][2] + 1 >= a:
            if b > saida[-1][2]:
                saida[-1] = (v, saida[-1][1], b, cc)
        else:
            saida.append((v, a, b, cc))
    return saida


def para_cidr(v, a, b):
    cls = ipaddress.IPv4Address if v == 4 else ipaddress.IPv6Address
    return [str(r) for r in ipaddress.summarize_address_range(cls(a), cls(b))]


def gravar(arq, texto):
    tmp = arq + ".novo"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(texto)
    return tmp


def recarregar_nginx():
    if os.name == "nt" or not shutil.which("nginx"):
        return True
    if subprocess.run(["nginx", "-t"], capture_output=True).returncode != 0:
        return False
    if subprocess.run(["systemctl", "reload", "nginx"], capture_output=True).returncode != 0:
        subprocess.run(["nginx", "-s", "reload"], capture_output=True)
    return True


def principal():
    ap = argparse.ArgumentParser()
    ap.add_argument("--listas", required=True)
    ap.add_argument("--paises", default="BR")
    ap.add_argument("--fonte", default="")
    ap.add_argument("--sem-recarregar", action="store_true")
    a = ap.parse_args()
    paises = sorted({x.strip().upper() for x in a.paises.split(",") if x.strip()})
    if not paises or any(len(x) != 2 or not x.isalpha() for x in paises):
        print("ERRO: GEO_PAISES inválido (use códigos de 2 letras, ex.: BR ou BR,PT)", file=sys.stderr)
        return 2
    perm = os.path.join(a.listas, "paises-permitidos.conf")
    db = os.path.join(a.listas, "paises.db")
    try:
        faixas = []
        for nome, url in FONTES.items():
            if a.fonte:
                arq = os.path.join(a.fonte, nome)
                texto = open(arq, encoding="ascii", errors="replace").read() if os.path.isfile(arq) else ""
            else:
                texto = baixar(url)
            itens = ler_registro(texto)
            if not a.fonte and len(itens) < 1000:   # arquivo truncado ou página de erro: não confia
                raise RuntimeError(f"lista do {nome} veio incompleta ({len(itens)} faixas)")
            faixas += itens
    except RuntimeError as x:
        if not os.path.isfile(perm):
            open(perm, "w", encoding="utf-8", newline="\n").write(LIBERA_TUDO)
        print(f"ERRO: {x}. Nada foi trocado (continua a lista anterior).", file=sys.stderr)
        return 1
    faixas = juntar(faixas)
    agora = time.strftime("%d/%m/%Y %H:%M")
    linhas_db = [f"# Sentinela Lite: faixas de IP por país ({len(faixas)} faixas, registros regionais, {agora})"]
    linhas_db += [f"{v} {x} {y} {cc}" for v, x, y, cc in faixas]
    permitidas = [f for f in faixas if f[3] in paises]
    if permitidas:
        corpo = [f"# Países permitidos: {', '.join(paises)} ({agora}). GERADO todo dia; não edite."]
        corpo += [f"{c} 1;" for v, x, y, _ in permitidas for c in para_cidr(v, x, y)]
        corpo += ["# redes locais/privadas nunca são bloqueadas por país"] + [f"{r} 1;" for r in REDES_LOCAIS]
        texto_perm = "\n".join(corpo) + "\n"
    else:
        texto_perm = f"# Nenhuma faixa encontrada para {', '.join(paises)}: ninguém é bloqueado por país.\n" + LIBERA_TUDO
    novo_db = gravar(db, "\n".join(linhas_db) + "\n")
    os.replace(novo_db, db)
    antigo = open(perm, encoding="utf-8").read() if os.path.isfile(perm) else ""
    corpo_antigo = "\n".join(l for l in antigo.splitlines() if not l.startswith("#"))
    corpo_novo = "\n".join(l for l in texto_perm.splitlines() if not l.startswith("#"))
    if corpo_antigo == corpo_novo:
        print(f"OK: lista de países sem mudança ({len(permitidas)} faixas de {', '.join(paises)}).")
        return 0
    if os.path.isfile(perm):
        shutil.copy2(perm, perm + ".anterior")
    os.replace(gravar(perm, texto_perm), perm)
    if not a.sem_recarregar and not recarregar_nginx():
        if os.path.isfile(perm + ".anterior"):
            os.replace(perm + ".anterior", perm)
        print("ERRO: o nginx recusou a lista nova; a anterior voltou.", file=sys.stderr)
        return 1
    print(f"OK: lista de países atualizada ({len(permitidas)} faixas de {', '.join(paises)}; {len(faixas)} no total).")
    return 0


if __name__ == "__main__":
    sys.exit(principal())
