"""De onde vêm os acessos: país de cada IP (tabela paises.db, gerada todo dia pelo geo-paises a
partir das listas oficiais dos registros regionais) e o resumo do registro de acessos do nginx
(acesso-restrito-access.log, formato ar_auditoria).

Consulta opcional ao ipinfo.io (PAINEL_IPINFO_TOKEN) só para detalhar um IP (cidade, provedor):
o país vem sempre da tabela local, sem mandar o IP para fora."""
import bisect
import datetime
import ipaddress
import json
import os
import re
import threading
import time
import urllib.request

from . import hora

NOMES = {
    "BR": "Brasil", "PT": "Portugal", "AR": "Argentina", "UY": "Uruguai", "PY": "Paraguai", "CL": "Chile", "BO": "Bolívia",
    "PE": "Peru", "CO": "Colômbia", "VE": "Venezuela", "EC": "Equador", "MX": "México", "US": "Estados Unidos", "CA": "Canadá",
    "GB": "Reino Unido", "IE": "Irlanda", "FR": "França", "DE": "Alemanha", "NL": "Países Baixos", "BE": "Bélgica",
    "ES": "Espanha", "IT": "Itália", "CH": "Suíça", "AT": "Áustria", "SE": "Suécia", "NO": "Noruega", "FI": "Finlândia",
    "DK": "Dinamarca", "PL": "Polônia", "CZ": "Tchéquia", "RO": "Romênia", "BG": "Bulgária", "UA": "Ucrânia", "RU": "Rússia",
    "TR": "Turquia", "IL": "Israel", "IR": "Irã", "IN": "Índia", "PK": "Paquistão", "BD": "Bangladesh", "CN": "China",
    "HK": "Hong Kong", "TW": "Taiwan", "JP": "Japão", "KR": "Coreia do Sul", "SG": "Singapura", "VN": "Vietnã",
    "TH": "Tailândia", "ID": "Indonésia", "MY": "Malásia", "PH": "Filipinas", "AU": "Austrália", "NZ": "Nova Zelândia",
    "ZA": "África do Sul", "NG": "Nigéria", "EG": "Egito", "MA": "Marrocos", "AO": "Angola", "MZ": "Moçambique",
    "SC": "Seicheles", "LT": "Lituânia", "LV": "Letônia", "EE": "Estônia", "HU": "Hungria", "GR": "Grécia", "SA": "Arábia Saudita",
    "AE": "Emirados Árabes", "KZ": "Cazaquistão", "BY": "Belarus", "MD": "Moldávia", "--": "Desconhecido", "LO": "Rede local",
}


# redes locais/privadas (as mesmas que o geo-paises nunca bloqueia)
LOCAIS = [ipaddress.ip_network(r) for r in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "127.0.0.0/8",
                                            "169.254.0.0/16", "::1/128", "fc00::/7", "fe80::/10")]


def nome_pais(cc):
    return NOMES.get(cc, cc)


class Paises:
    """paises.db em memória (recarrega quando o arquivo muda); busca binária por IP."""
    def __init__(self, arq):
        self.arq, self.mtime, self.t = arq, None, {4: ([], [], []), 6: ([], [], [])}
        self.trava = threading.Lock()

    def _carregar(self):
        try:
            m = os.path.getmtime(self.arq)
        except OSError:
            return False
        if m == self.mtime:
            return True
        t = {4: ([], [], []), 6: ([], [], [])}
        with open(self.arq, encoding="ascii", errors="replace") as f:
            for linha in f:
                if linha[:1] not in ("4", "6"):
                    continue
                p = linha.split()
                if len(p) == 4:
                    v = int(p[0])
                    t[v][0].append(int(p[1]))
                    t[v][1].append(int(p[2]))
                    t[v][2].append(p[3])
        self.t, self.mtime = t, m
        return True

    def disponivel(self):
        with self.trava:
            return self._carregar() and bool(self.t[4][0])

    def pais(self, ip):
        try:
            a = ipaddress.ip_address(ip)
        except ValueError:
            return "--"
        if any(a in r for r in LOCAIS if r.version == a.version):
            return "LO"
        with self.trava:
            if not self._carregar():
                return "--"
            ini, fim, cc = self.t[a.version]
            n = int(a)
            i = bisect.bisect_right(ini, n) - 1
            return cc[i] if i >= 0 and fim[i] >= n else "--"


RX_LOG = re.compile(r'^(\S+) \[([^\]]+)\] "([^"]*)" "[^"]*" (\d{3}) id=\S* interna=(\d) zona=(\S*) bloq=(\d)(?: pais=(\d))?')
MESES = {m: i for i, m in enumerate(("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"), 1)}


def _quando(t):
    """"02/Dec/2026:19:24:01 -0300" -> unix (com o fuso da própria linha)."""
    try:
        d, mes, resto = t.split("/", 2)
        tz = resto[14:19]
        desvio = (int(tz[1:3]) * 3600 + int(tz[3:5]) * 60) * (1 if tz[0] == "+" else -1)
        dt = datetime.datetime(int(resto[:4]), MESES[mes], int(d), int(resto[5:7]), int(resto[8:10]), int(resto[11:13]),
                               tzinfo=datetime.timezone(datetime.timedelta(seconds=desvio)))
        return int(dt.timestamp())
    except (ValueError, KeyError, IndexError):
        return 0


def ler_log(arq, desde, max_bytes=40 * 1024 * 1024):
    """Linhas do registro de acessos a partir de "desde" (lê só o fim do arquivo, até max_bytes)."""
    try:
        tam = os.path.getsize(arq)
        f = open(arq, "rb")
    except OSError:
        return
    with f:
        if tam > max_bytes:
            f.seek(tam - max_bytes)
            f.readline()
        for bruto in f:
            m = RX_LOG.match(bruto.decode("utf-8", "replace"))
            if not m:
                continue
            q = _quando(m.group(2))
            if q < desde:
                continue
            yield {"ip": m.group(1), "quando": q, "host": m.group(3), "status": int(m.group(4)),
                   "interna": m.group(5) == "1", "zona": m.group(6), "bloq": m.group(7) == "1",
                   "pais_ok": m.group(8) != "0"}


def resumo(arq_log, paises, horas=24, agora=None):
    agora = hora.agora() if agora is None else agora
    por_pais, por_ip, por_host = {}, {}, {}
    total = 0
    for x in ler_log(arq_log, agora - horas * 3600):
        total += 1
        cc = paises.pais(x["ip"])
        geo = not x["pais_ok"] and not x["interna"] and not x["zona"] and x["status"] in (403, 404, 444)
        lista = x["bloq"]
        p = por_pais.setdefault(cc, {"cc": cc, "nome": nome_pais(cc), "acessos": 0, "ips": set(), "geo": 0, "lista": 0})
        p["acessos"] += 1
        p["ips"].add(x["ip"])
        p["geo"] += geo
        p["lista"] += lista
        i = por_ip.setdefault(x["ip"], {"ip": x["ip"], "cc": cc, "acessos": 0, "ultimo": 0, "hosts": {}, "negados": 0,
                                         "interna": x["interna"], "zona": x["zona"]})
        i["acessos"] += 1
        i["ultimo"] = max(i["ultimo"], x["quando"])
        i["hosts"][x["host"]] = i["hosts"].get(x["host"], 0) + 1
        i["negados"] += x["status"] in (403, 404, 429, 444)
        h = por_host.setdefault(x["host"], {"host": x["host"], "acessos": 0, "negados": 0})
        h["acessos"] += 1
        h["negados"] += x["status"] in (403, 404, 429, 444)
    paises_l = sorted(por_pais.values(), key=lambda p: -p["acessos"])
    for p in paises_l:
        p["ips"] = len(p["ips"])
    ips = sorted(por_ip.values(), key=lambda i: -i["acessos"])
    for i in ips:
        i["host"] = max(i["hosts"], key=i["hosts"].get) if i["hosts"] else "-"
    return {"total": total, "paises": paises_l, "ips": ips, "hosts": sorted(por_host.values(), key=lambda h: -h["acessos"])}


# ---- detalhe opcional pelo ipinfo.io (cidade, provedor) ------------------------------------
_cache, _cache_trava = {}, threading.Lock()


def ipinfo(ip, token):
    """{"cidade", "regiao", "pais", "provedor"} ou None. Cache de 24 h; nunca para IP privado."""
    if not token:
        return None
    try:
        a = ipaddress.ip_address(ip)
    except ValueError:
        return None
    if a.is_private or a.is_loopback:
        return None
    with _cache_trava:
        c = _cache.get(ip)
        if c and hora.agora() - c[0] < 86400:
            return c[1]
    try:
        req = urllib.request.Request(f"https://ipinfo.io/{a.compressed}/json", headers={"Authorization": f"Bearer {token}",
                                                                                     "Accept": "application/json"})
        with urllib.request.urlopen(req, timeout=5) as r:
            d = json.loads(r.read().decode("utf-8", "replace"))
        info = {"cidade": str(d.get("city", ""))[:80], "regiao": str(d.get("region", ""))[:80],
                "pais": str(d.get("country", ""))[:2], "provedor": str(d.get("org", ""))[:120]}
    except Exception:   # noqa: BLE001 (rede: sem detalhe, a tela segue)
        info = None
    with _cache_trava:
        if len(_cache) > 5000:
            _cache.clear()
        _cache[ip] = (hora.agora(), info)
    return info


# ---- demonstração ------------------------------------------------------------------------
DEMO_FAIXAS = [("198.51.100.0", "198.51.100.255", "BR"), ("203.0.113.0", "203.0.113.255", "BR"), ("192.0.2.0", "192.0.2.255", "BR"),
               ("177.20.0.0", "177.20.255.255", "BR"), ("200.1.0.0", "200.1.255.255", "BR"), ("104.28.0.0", "104.28.255.255", "US"),
               ("185.220.101.0", "185.220.101.255", "DE"), ("45.155.205.0", "45.155.205.255", "RU"),
               ("91.92.240.0", "91.92.240.255", "NL"), ("61.177.172.0", "61.177.172.255", "CN"), ("190.2.0.0", "190.2.255.255", "AR"),
               ("89.152.0.0", "89.152.255.255", "PT")]


def criar_demonstracao(conf_dir, agora=None):
    """paises.db pequeno e um registro de acessos de 3 dias (vários países) para a demonstração."""
    import random
    agora = int(hora.agora() if agora is None else agora)
    rnd = random.Random(7)
    linhas = ["# Sentinela Lite: faixas de IP por país (demonstração)"]
    for a, b, cc in sorted(DEMO_FAIXAS, key=lambda x: int(ipaddress.ip_address(x[0]))):
        linhas.append(f"4 {int(ipaddress.ip_address(a))} {int(ipaddress.ip_address(b))} {cc}")
    os.makedirs(os.path.join(conf_dir, "listas"), exist_ok=True)
    with open(os.path.join(conf_dir, "listas", "paises.db"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(linhas) + "\n")
    origens = ([("198.51.100.%d" % i, "BR", 0) for i in range(10, 30)] + [("203.0.113.21", "BR", 0), ("203.0.113.35", "BR", 0)]
               + [("177.20.%d.%d" % (i, i * 3), "BR", 0) for i in range(1, 15)] + [("200.1.%d.9" % i, "BR", 0) for i in range(1, 10)]
               + [("104.28.%d.12" % i, "US", 1) for i in range(1, 6)] + [("185.220.101.47", "DE", 1), ("185.220.101.12", "DE", 1)]
               + [("45.155.205.%d" % i, "RU", 1) for i in range(30, 36)] + [("91.92.240.13", "NL", 1)]
               + [("61.177.172.%d" % i, "CN", 1) for i in range(100, 104)] + [("190.2.4.%d" % i, "AR", 1) for i in range(1, 4)]
               + [("89.152.10.2", "PT", 1)])
    pesos = [40 if cc == "BR" else 6 for _, cc, _ in origens]
    hosts = ["esus.itabuna.exemplo", "esus.ilheus.exemplo", "relatorios.exemplo", "portal.exemplo"]
    caminhos = ["/", "/api/graphql", "/reset", "/static/app.js", "/login", "/.env", "/wp-login.php"]
    meses = ("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
    saida = []
    for n in range(2500):
        ip, cc, estrangeiro = rnd.choices(origens, pesos)[0]
        q = agora - int(rnd.random() ** 1.6 * 3 * 86400)
        t = hora.local(q)
        off = -time.altzone if t.tm_isdst > 0 else -time.timezone
        tz = f"{'+' if off >= 0 else '-'}{abs(off) // 3600:02d}{abs(off) % 3600 // 60:02d}"
        quando = f"{t.tm_mday:02d}/{meses[t.tm_mon - 1]}/{t.tm_year}:{t.tm_hour:02d}:{t.tm_min:02d}:{t.tm_sec:02d} {tz}"
        caminho = rnd.choice(caminhos[5:] if estrangeiro and rnd.random() < .5 else caminhos[:5])
        bloq = 1 if ip in ("185.220.101.47", "45.155.205.30", "45.155.205.31", "203.0.113.200") else 0
        pais_ok = 0 if estrangeiro else 1
        status = 404 if bloq or (estrangeiro and rnd.random() < .7) else rnd.choice((200, 200, 200, 304, 302))
        if status == 404 and not bloq:
            pais_ok = 0
        saida.append((q, f'{ip} [{quando}] "{rnd.choice(hosts)}" "GET {caminho} HTTP/1.1" {status} id=x interna=0 '
                         f'zona={"ITABUNA__UBS_CENTRO" if ip.startswith("203.0.113.2") else ""} bloq={bloq} pais={pais_ok} '
                         f'up=- rt=0.0{rnd.randint(1, 9)} "Mozilla/5.0"'))
    saida.sort()
    with open(os.path.join(conf_dir, "acesso-restrito-access.log"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(x for _, x in saida) + "\n")
