"""Listas de bloqueio e de exceção: ler, validar, comparar e exportar.

Formatos de arquivo (importar e exportar):
  JSON   {"formato": "sentinela-lista", "versao": 1, "tipo": "bloqueio|excecao",
          "lista": "TODOS", "itens": [{"ip": "198.51.100.7", "motivo": "...", "expira": "2026-12-31"}]}
         Também aceita uma lista simples de IPs (["1.2.3.4", "5.6.7.0/24"]) ou de objetos.
  texto  um IP ou faixa por linha; o que vem depois de "#" é o motivo; linhas vazias e
         só com comentário são ignoradas.
  CSV    cabeçalho com a coluna "ip" (obrigatória) e, se quiser, "motivo" e "expira";
         separador vírgula ou ponto e vírgula (o Excel em português usa ponto e vírgula).

Formato das listas do nginx (bloqueados.conf, zonas.conf):
  <IP ou faixa>  <valor>;   # dd/mm/aaaa [hh:mm] quem: motivo [expira dd/mm/aaaa hh:mm exp=<unix>]

Regras (as mesmas da ferramenta acesso-restrito): IP ou faixa válidos; nada de /0, de
faixa mais larga que /8 (IPv4) ou /16 (IPv6) nem do próprio servidor (127.0.0.1, ::1).
No máximo 5 MB e 50 000 itens por arquivo. Nada é gravado aqui: o resultado da leitura
vira uma prévia; quem aplica é o executor."""
import csv
import io
import ipaddress
import json
import re
import time

from . import hora

MAX_BYTES = 5 * 1024 * 1024
MAX_ITENS = 50000
MIN_PREFIXO = {4: 8, 6: 16}
TIPOS = ("bloqueio", "excecao")
RX_LISTA = re.compile(r"^[A-Z][A-Z0-9_]{1,30}$")
RX_CONF = re.compile(r"^\s*([0-9A-Fa-f:./]{2,})\s+([A-Za-z0-9_]+)\s*;\s*(?:#\s*(.*))?$")
RX_EXP = re.compile(r"\s*\[expira [^\]]* exp=([0-9]{1,12})\]\s*$")
RX_CAB = re.compile(r"^([0-9]{2}/[0-9]{2}/[0-9]{4}(?: [0-9]{2}:[0-9]{2})?) ([^:]{1,40}): (.*)$")


class ErroArquivo(Exception):
    """O arquivo inteiro não serve (tamanho, formato). Erros de linha vão no resultado."""


def limpar_motivo(t):
    t = re.sub(r"[\x00-\x1f\x7f;{}\[\]]", "", str(t or "")).strip()
    # nunca começa com "-": a ferramenta leria "--confirmar", "--cliente X", "-Ip"... como opção
    return t.lstrip("-‐‑‒–—− ")[:120]


def rede(texto):
    """(rede normalizada em texto, problema). A faixa com bits de host ("10.0.0.5/24") é
    corrigida para a rede ("10.0.0.0/24") e isso vira aviso, não erro."""
    t = str(texto or "").strip()
    if not t or not re.fullmatch(r"[0-9A-Fa-f:./]{2,49}", t):
        return "", "não é um IP nem uma faixa"
    try:
        r = ipaddress.ip_network(t, strict=False)
    except ValueError:
        return "", "não é um IP nem uma faixa"
    if r.prefixlen == 0:
        return "", "faixa /0 (a internet inteira) não é permitida"
    if r.prefixlen < MIN_PREFIXO[r.version]:
        return "", f"faixa larga demais (/{r.prefixlen}); o mínimo é /{MIN_PREFIXO[r.version]}"
    for proprio in ("127.0.0.1", "::1"):
        p = ipaddress.ip_address(proprio)
        if p.version == r.version and p in r:
            return "", "inclui o próprio servidor (a proxy usa 127.0.0.1 e ::1 internamente)"
    if r.is_multicast or r.network_address.is_unspecified:
        return "", "endereço reservado (multicast ou não especificado)"
    # IP sozinho fica sem /32 (/128), como nas listas de hoje
    if r.prefixlen == r.max_prefixlen:
        return str(r.network_address), ""
    return str(r), ""


def expira_para_unix(texto, agora=None):
    """'' -> 0 (sem validade); '2026-12-31', '2026-12-31T10:00', '31/12/2026', '31/12/2026 10:00'
    ou unix -> segundos. Devolve (valor, problema)."""
    t = str(texto or "").strip()
    if not t:
        return 0, ""
    agora = hora.agora() if agora is None else agora
    if re.fullmatch(r"[0-9]{9,12}", t):
        v = int(t)
    else:
        v = None
        for fmt in ("%Y-%m-%d", "%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M", "%Y-%m-%dT%H:%M:%S", "%d/%m/%Y", "%d/%m/%Y %H:%M"):
            try:
                st = time.strptime(t, fmt)
            except ValueError:
                continue
            if fmt in ("%Y-%m-%d", "%d/%m/%Y"):   # só a data: vale até o fim do dia
                v = int(hora.de_local(st)) + 86399
            else:
                v = int(hora.de_local(st))
            break
        if v is None:
            return 0, "validade inválida (use 2026-12-31 ou 31/12/2026 10:00)"
    if v <= agora:
        return 0, "validade já passou"
    return v, ""


def _itens_json(texto):
    try:
        d = json.loads(texto)
    except ValueError as ex:
        raise ErroArquivo(f"JSON inválido ({ex.msg}, linha {ex.lineno})")
    meta = {}
    if isinstance(d, dict):
        if d.get("formato") not in (None, "sentinela-lista"):
            raise ErroArquivo("o JSON não é uma lista do Sentinela (campo \"formato\")")
        if d.get("versao") not in (None, 1):
            raise ErroArquivo(f"versão {d.get('versao')} do formato não suportada (esta versão lê a 1)")
        meta = {k: d.get(k) for k in ("tipo", "lista") if d.get(k)}
        itens = d.get("itens")
        if not isinstance(itens, list):
            raise ErroArquivo("o JSON precisa ter \"itens\" (uma lista)")
    elif isinstance(d, list):
        itens = d
    else:
        raise ErroArquivo("o JSON precisa ser um objeto com \"itens\" ou uma lista de IPs")
    saida = []
    for n, x in enumerate(itens, 1):
        if isinstance(x, str):
            saida.append((n, {"ip": x}))
        elif isinstance(x, dict):
            saida.append((n, {k: x.get(k, "") for k in ("ip", "motivo", "expira")}))
        else:
            saida.append((n, {"ip": "", "_erro": "item não é texto nem objeto"}))
    return saida, meta


def _itens_csv(texto):
    amostra = texto[:4096]
    sep = ";" if amostra.count(";") > amostra.count(",") else ","
    leitor = csv.reader(io.StringIO(texto), delimiter=sep)
    try:
        cab = [c.strip().lower().lstrip("﻿") for c in next(leitor)]
    except StopIteration:
        return [], {}
    if "ip" not in cab:
        raise ErroArquivo("o CSV precisa de uma coluna \"ip\" no cabeçalho")
    pos = {k: cab.index(k) for k in ("ip", "motivo", "expira") if k in cab}
    saida = []
    for n, linha in enumerate(leitor, 2):
        if not any(c.strip() for c in linha):
            continue
        x = {k: (linha[i] if i < len(linha) else "") for k, i in pos.items()}
        if re.match(r"^'[=+\-@]", x.get("motivo", "")):   # apóstrofo que a exportação pôs contra fórmula
            x["motivo"] = x["motivo"][1:]
        saida.append((n, x))
    return saida, {}


def _itens_texto(texto):
    saida = []
    for n, linha in enumerate(texto.splitlines(), 1):
        s = linha.strip()
        if not s or s.startswith("#"):
            continue
        ip, _, motivo = s.partition("#")
        ip = ip.strip().rstrip(";").split()
        saida.append((n, {"ip": ip[0] if ip else "", "motivo": motivo.strip()}))
    return saida, {}


def detectar(texto, nome=""):
    n = (nome or "").lower()
    if n.endswith(".json"):
        return "json"
    if n.endswith(".csv"):
        return "csv"
    if n.endswith(".txt") or n.endswith(".conf"):
        return "texto"
    s = texto.lstrip("﻿ \t\r\n")
    if s[:1] in "{[":
        return "json"
    primeira = s.splitlines()[0].lower() if s else ""
    if re.match(r"^\"?ip\"?\s*[,;]", primeira):
        return "csv"
    return "texto"


def ler(conteudo, nome="", tipo_esperado="", agora=None):
    """Lê um arquivo de lista. Devolve um dict:
        formato, tipo, lista (do arquivo, se houver), itens [{ip, motivo, expira}],
        erros [(linha, ip, problema)], avisos [(linha, ip, aviso)].
    Levanta ErroArquivo se o arquivo inteiro não serve."""
    if isinstance(conteudo, str):
        conteudo = conteudo.encode("utf-8")
    if len(conteudo) > MAX_BYTES:
        raise ErroArquivo(f"arquivo grande demais ({len(conteudo) // 1024} KB; o limite é {MAX_BYTES // 1024 // 1024} MB)")
    try:
        texto = conteudo.decode("utf-8-sig")
    except UnicodeDecodeError:
        texto = conteudo.decode("latin-1")   # CSV salvo pelo Excel em ANSI
    if "\x00" in texto:
        raise ErroArquivo("o arquivo não é texto (JSON, CSV ou um IP por linha)")
    formato = detectar(texto, nome)
    brutos, meta = {"json": _itens_json, "csv": _itens_csv, "texto": _itens_texto}[formato](texto)
    if len(brutos) > MAX_ITENS:
        raise ErroArquivo(f"itens demais ({len(brutos)}; o limite é {MAX_ITENS})")
    tipo = meta.get("tipo", "")
    if tipo and tipo not in TIPOS:
        raise ErroArquivo(f"tipo \"{tipo}\" desconhecido (use bloqueio ou excecao)")
    if tipo and tipo_esperado and tipo != tipo_esperado:
        nomes = {"bloqueio": "de bloqueio", "excecao": "de exceção"}
        raise ErroArquivo(f"o arquivo é uma lista {nomes[tipo]}, mas foi enviado como lista {nomes[tipo_esperado]}")
    lista = str(meta.get("lista", "") or "").upper()
    if lista and not RX_LISTA.match(lista):
        lista = ""
    itens, erros, avisos, vistos = [], [], [], {}
    for n, x in brutos:
        bruto_ip = str(x.get("ip", "") or "").strip()
        if x.get("_erro"):
            erros.append((n, bruto_ip, x["_erro"])); continue
        r, prob = rede(bruto_ip)
        if prob:
            erros.append((n, bruto_ip[:60], prob)); continue
        exp, prob = expira_para_unix(x.get("expira", ""), agora)
        if prob:
            erros.append((n, r, prob)); continue
        if r in vistos:
            avisos.append((n, r, f"repetido (igual à linha {vistos[r]}); fica só uma vez")); continue
        if "/" in bruto_ip and r != bruto_ip and r.split("/")[0] != str(ipaddress.ip_address(bruto_ip.split("/")[0])):
            avisos.append((n, r, f"faixa corrigida de {bruto_ip} para {r}"))
        vistos[r] = n
        itens.append({"ip": r, "motivo": limpar_motivo(x.get("motivo", "")), "expira": exp})
    return {"formato": formato, "tipo": tipo, "lista": lista, "itens": itens, "erros": erros, "avisos": avisos}


def _contida(a, b):
    """a (texto) está dentro de b (texto)?"""
    ra, rb = ipaddress.ip_network(a, strict=False), ipaddress.ip_network(b, strict=False)
    return ra.version == rb.version and ra.subnet_of(rb)


def previa(atuais, novos, substituir=False):
    """O que a importação faria, sem gravar nada.
    atuais/novos: listas de {ip, motivo, expira}. Devolve dict com:
      entram (novos), ja_existem (mesmo IP/faixa), cobertos (dentro de uma faixa já cadastrada:
      entram mesmo assim, só aviso), saem (com substituir=True, os atuais que não vêm no arquivo)."""
    ips_atuais = {a["ip"].lower(): a for a in atuais}
    ips_novos = {n["ip"].lower() for n in novos}
    entram, ja, cobertos = [], [], []
    for n in novos:
        if n["ip"].lower() in ips_atuais:
            ja.append(n); continue
        dono = next((a["ip"] for a in atuais if "/" in a["ip"] and _contida(n["ip"], a["ip"])), "")
        if dono:
            cobertos.append(dict(n, faixa=dono))
        entram.append(n)
    saem = [a for a in atuais if a["ip"].lower() not in ips_novos] if substituir else []
    return {"entram": entram, "ja_existem": ja, "cobertos": cobertos, "saem": saem}


# ---- listas do nginx ---------------------------------------------------------------------
def ler_conf(texto):
    """Linhas "<ip> <valor>; # comentário" -> [{ip, valor, quando, quem, motivo, expira}]."""
    saida = []
    for linha in texto.splitlines():
        m = RX_CONF.match(linha)
        if not m:
            continue
        com = (m.group(3) or "").strip()
        exp = 0
        me = RX_EXP.search(com)
        if me:
            exp = int(me.group(1)); com = com[:me.start()]
        quando = quem = ""
        mc = RX_CAB.match(com)
        if mc:
            quando, quem, com = mc.group(1), mc.group(2), mc.group(3)
        saida.append({"ip": m.group(1), "valor": m.group(2), "quando": quando, "quem": quem,
                      "motivo": com.strip(), "expira": exp})
    return saida


def linha_conf(item, valor, quem, agora=None):
    """Uma linha no formato das listas do nginx (o mesmo da ferramenta acesso-restrito)."""
    agora = hora.agora() if agora is None else agora
    fim = ""
    if item.get("expira"):
        fim = f" [expira {time.strftime('%d/%m/%Y %H:%M', hora.local(item['expira']))} exp={int(item['expira'])}]"
    quem = re.sub(r"[^A-Za-z0-9_.@/ áéíóúâêôãõçÁÉÍÓÚÂÊÔÃÕÇ-]", "", quem or "")[:40] or "painel"
    return f"{item['ip']:<22} {valor};   # {time.strftime('%d/%m/%Y %H:%M', hora.local(agora))} {quem}: {limpar_motivo(item.get('motivo')) or 'sem motivo'}{fim}"


# ---- exportar ----------------------------------------------------------------------------
def _data_iso(v):
    return time.strftime("%Y-%m-%dT%H:%M", hora.local(v)) if v else ""


def exportar(itens, formato, tipo="bloqueio", lista="TODOS"):
    """itens: [{ip, motivo, expira}] -> bytes no formato pedido (json, csv ou texto)."""
    if tipo not in TIPOS:
        raise ValueError("tipo inválido")
    if formato == "json":
        d = {"formato": "sentinela-lista", "versao": 1, "tipo": tipo, "lista": lista,
             "exportado_em": time.strftime("%Y-%m-%dT%H:%M:%S", hora.local()),
             "itens": [{"ip": i["ip"], "motivo": i.get("motivo", ""), "expira": _data_iso(i.get("expira"))} for i in itens]}
        return (json.dumps(d, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    if formato == "csv":
        b = io.StringIO()
        w = csv.writer(b, delimiter=";", lineterminator="\r\n")
        w.writerow(["ip", "motivo", "expira"])
        for i in itens:
            # =, +, -, @ no começo viram fórmula no Excel: um apóstrofo desarma
            motivo = i.get("motivo", "")
            if motivo[:1] in ("=", "+", "-", "@"):
                motivo = "'" + motivo
            w.writerow([i["ip"], motivo, _data_iso(i.get("expira"))])
        return ("﻿" + b.getvalue()).encode("utf-8")   # BOM: o Excel abre os acentos certos
    if formato == "texto":
        linhas = [f"# Sentinela Lite: lista de {'bloqueio' if tipo == 'bloqueio' else 'exceção'} {lista}",
                  f"# exportada em {time.strftime('%d/%m/%Y %H:%M', hora.local())}; um IP ou faixa por linha, motivo depois do #"]
        for i in itens:
            m = i.get("motivo", "")
            linhas.append(f"{i['ip']}" + (f"  # {m}" if m else ""))
        return ("\n".join(linhas) + "\n").encode("utf-8")
    raise ValueError("formato inválido (json, csv ou texto)")
