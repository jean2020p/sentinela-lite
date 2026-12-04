"""Hora oficial de Brasília, independente do relógio desta máquina.

O relógio do servidor pode estar errado (bateria da placa, sincronização do Windows
desligada, máquina virtual restaurada). O Sentinela não depende dele: consulta a hora na
internet em várias fontes (Google, Microsoft, Cloudflare e NTP.br, a hora legal do Brasil,
do Observatório Nacional), usa a mediana das que concordam entre si e corrige o relógio
SÓ dentro do Sentinela (o relógio do sistema não é alterado).

- agora(): segundos Unix pela hora oficial (assinaturas, código de 2 etapas, validades);
- local(ts): struct_time no horário de Brasília (UTC-3; sem horário de verão desde 2019),
  para time.strftime, qualquer que seja o fuso configurado na máquina.

Sem internet: usa o relógio da máquina (desvio 0) e informa em estado().
A medição roda em segundo plano (iniciar()), no início e a cada ATUALIZAR segundos.
O ouvinte.py (Linux) tem uma cópia de medir()/consenso() (ele roda sozinho, sem o painel):
um teste garante que as duas continuam iguais.
"""
import threading
import time

BRASILIA = -3 * 3600     # UTC-3 o ano todo
ATUALIZAR = 6 * 3600     # nova medição a cada 6 h
REPETIR = 300            # sem consenso: tenta de novo em 5 min

# --- início da medição (igual no ouvinte.py) ---
FONTES = ("https://www.google.com", "https://www.microsoft.com", "https://www.cloudflare.com", "https://ntp.br")
CONCORDA = 10            # segundos: fontes mais distantes que isso da mediana não contam


def _consultar(url, limite):
    """Desvio (s, float) entre a hora da fonte (cabeçalho Date) e este relógio; None se falhar."""
    import email.utils
    import urllib.error
    import urllib.request
    req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "Sentinela-Lite"})
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=limite) as r:
            data = r.headers.get("Date")
    except urllib.error.HTTPError as x:      # 3xx/4xx também trazem a hora
        data = x.headers.get("Date")
    except Exception:
        return None
    t1 = time.time()
    try:
        fonte = email.utils.parsedate_to_datetime(data).timestamp() + 0.5   # Date vem em segundos inteiros
    except Exception:
        return None
    return fonte - (t0 + t1) / 2


def consenso(desvios):
    """(desvio inteiro ou None, quantas fontes concordam). Precisa de pelo menos 2 concordando."""
    v = sorted(d for d in desvios if d is not None)
    if not v:
        return None, 0
    med = v[(len(v) - 1) // 2]
    bons = [d for d in v if abs(d - med) <= CONCORDA]
    if len(bons) < 2:
        return None, len(bons)
    return int(round(sum(bons) / len(bons))), len(bons)


def medir(limite=4, fontes=FONTES):
    """Consulta as fontes em paralelo -> (desvio ou None, fontes que concordam, total)."""
    res = [None] * len(fontes)

    def um(i, u):
        res[i] = _consultar(u, limite)
    ts = [threading.Thread(target=um, args=(i, u), daemon=True) for i, u in enumerate(fontes)]
    for t in ts:
        t.start()
    for t in ts:
        t.join(limite + 2)
    d, n = consenso(list(res))
    return d, n, len(fontes)
# --- fim da medição ---


_trava = threading.Lock()
_estado = {"desvio": 0, "medido": False, "fontes": 0, "total": len(FONTES), "quando": 0.0, "tentou": 0.0}


def agora():
    return time.time() + _estado["desvio"]


def local(ts=None):
    """struct_time no horário de Brasília (para time.strftime)."""
    return time.gmtime(int(agora() if ts is None else ts) + BRASILIA)


def de_local(st):
    """struct_time de uma data/hora de Brasília (time.strptime) -> segundos Unix."""
    import calendar
    return calendar.timegm(st) - BRASILIA


def texto(ts=None, formato="%d/%m/%Y %H:%M:%S"):
    return time.strftime(formato, local(ts))


def atualizar(limite=4):
    """Mede agora (bloqueia até ~limite s). Guarda só se houver consenso."""
    d, n, total = medir(limite)
    with _trava:
        _estado["tentou"], _estado["total"], _estado["fontes"] = time.time(), total, n
        if d is not None:
            _estado.update(desvio=d, medido=True, quando=time.time())
    return d


def estado():
    """Cópia do estado: desvio, medido (houve consenso alguma vez), fontes, total, quando."""
    with _trava:
        return dict(_estado)


def iniciar():
    """Thread que mede no início e depois periodicamente (não atrasa o painel)."""
    def ciclo():
        while True:
            try:
                ok = atualizar() is not None
            except Exception:
                ok = False
            time.sleep(ATUALIZAR if ok else REPETIR)
    threading.Thread(target=ciclo, name="hora-oficial", daemon=True).start()
