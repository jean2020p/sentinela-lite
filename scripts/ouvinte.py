#!/usr/bin/env python3
"""Ouvinte dos agentes das UBS (nginx-acesso-restrito-ip) - Linux.

O agente de cada UBS envia, assinado com o token da unidade, o IP público da
unidade. O ouvinte mantém a lista de zonas dinâmicas (listas/zonas-dinamicas.conf):
  - IP igual ao atual: só renova a validade (NADA muda no nginx, nada no log);
  - IP novo/diferente: atualiza a lista, recarrega o nginx de forma graciosa
    (nenhuma conexão cai) e registra no log;
  - sem sinal por AGENTE_EXPIRA segundos: o IP sai da lista (registrado).
/__ar/teste: mesmo protocolo e mesma assinatura (com o caminho /__ar/teste), mas NÃO
altera nada (nem vínculo, nem zonas, nem nginx): só confirma que o token está certo e
responde o IP visto e a situação do vínculo. Usado pelo botão "Testar" do agente.
Eventos (agentes-eventos.jsonl, uma linha JSON por evento): cada pedido na rota dos
agentes, aceito ou recusado, com categoria. Repetições do mesmo IP/categoria/unidade
dentro de 1 min viram um contador (um robô não enche o disco).
Segurança: HMAC-SHA256 por unidade (token), janela de 5 min, nonce (anti-replay),
comparação em tempo constante, corpo de no máximo 4 KB, escuta só em 127.0.0.1
(o nginx encaminha /__ar/sinal e aplica limite por IP). Falha = 404 genérico.

Assinatura:  HMAC(token, "POST\\n/__ar/sinal\\n" + sha256(corpo) + "\\n" + ts + "\\n" + unidade)
Cabeçalhos:  X-AR-Unidade, X-AR-Ts (unix), X-AR-Assinatura (hex)
Corpo JSON:  {"unidade": "UBS_CENTRO", "ip": "<IP público visto pelo agente>", "nonce": "<hex>", "maquina": "<id da máquina>",
             "versao": "1.2.0" (opcional; agentes 1.0/1.1 não mandam)}
Bloqueio automático (AUTOBLOQUEIO=1): o IP que erra a rota dos agentes
AUTOBLOQUEIO_LIMITE vezes em 10 min (unidade inexistente, assinatura inválida, replay:
robô varrendo) é bloqueado por AUTOBLOQUEIO_HORAS (0 = sem validade) pela ferramenta
acesso-restrito, com a mesma proteção contra autobloqueio: agente, zona, rede interna,
o servidor e falsos positivos já revertidos NUNCA são bloqueados sozinhos. No máximo
AUTOBLOQUEIO_MAX_HORA bloqueios por hora (um ataque de muitos IPs não enche a lista).
Só biblioteca padrão do Python 3.
"""
import collections, fcntl, glob, hashlib, hmac, ipaddress, json, os, queue, re, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONF_DIR = os.environ.get("CONF_DIR", "/etc/nginx/acesso-restrito")
L = os.path.join(CONF_DIR, "listas")
PORTA = int(os.environ.get("OUVINTE_PORTA", "18090"))
EXPIRA = int(os.environ.get("AGENTE_EXPIRA", "1800"))
try:   # o painel administrativo (conta sentinela-painel) lê o estado dos agentes; os tokens, nunca
    import grp
    GID_PAINEL = grp.getgrnam("sentinela-painel").gr_gid
except (ImportError, KeyError):
    GID_PAINEL = -1


def _grupo_painel(alvo):
    """Arquivo (caminho ou descritor) legível pelo grupo do painel, se o painel estiver instalado."""
    if GID_PAINEL >= 0:
        try:
            (os.fchown if isinstance(alvo, int) else os.chown)(alvo, -1, GID_PAINEL)
        except OSError:
            pass
AGENTES, DIN = os.path.join(L, "agentes.conf"), os.path.join(L, "zonas-dinamicas.conf")
ESTADO, LOG, TRAVA = os.path.join(L, "agentes-estado.json"), os.path.join(L, "agentes.log"), os.path.join(L, ".trava")
VINCULOS = os.path.join(L, "agentes-maquinas.json")   # unidade -> máquina vinculada
REMOTO = os.path.join(CONF_DIR, "redes-confiaveis.sh")
EVENTOS = os.path.join(L, "agentes-eventos.jsonl")
HORA_DESVIO = os.path.join(L, "hora-desvio")
EVENTOS_MAX = int(os.environ.get("AGENTE_EVENTOS_MAX_MB", "20")) * 1024 * 1024   # depois disso, gira (.1)
RX_UN = re.compile(r"^[A-Z][A-Z0-9_]{1,30}$")
JANELA = 300
nonces, nonces_lock = {}, threading.Lock()
falhas, falhas_lock = {}, threading.Lock()   # limita o registro de falhas (não enche o disco)
agreg, agreg_lock = {}, threading.Lock()     # eventos repetidos: (categoria, ip, unidade) -> contador
RX_VERSAO = re.compile(r"^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$")

# ---- hora oficial de Brasília ----------------------------------------------------------
# O relógio deste servidor pode estar errado: a janela das assinaturas (5 min) usa a hora
# oficial da internet (Google, Microsoft, Cloudflare, NTP.br; mediana das que concordam),
# medida no início e a cada 6 h. O relógio do sistema não é alterado. Sem internet: usa o
# relógio da máquina. Mesma medição do painel (sentinela/hora.py; um teste confere).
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


DESVIO = [0]                 # hora oficial - relógio desta máquina (s)


def hora_agora():
    return time.time() + DESVIO[0]


def local(ts=None):
    """struct_time no horário de Brasília (UTC-3), qualquer que seja o fuso da máquina."""
    return time.gmtime(int(hora_agora() if ts is None else ts) - 3 * 3600)


def hora_oficial():
    gravado = None
    while True:
        try:
            d, n, total = medir()
        except Exception:
            d, n, total = None, 0, 0
        if d is not None:
            if abs(d) > 60 and abs(d - DESVIO[0]) > 5:
                registrar(f"RELOGIO\to relógio deste servidor está {abs(d)} s {'atrasado' if d > 0 else 'adiantado'} "
                          f"em relação à hora oficial ({n} de {total} fontes); compensado nas assinaturas")
            DESVIO[0] = d
            if d != gravado or not os.path.exists(HORA_DESVIO):
                try:
                    gravar(HORA_DESVIO, f"{int(d)}\n")
                    gravado = d
                except OSError:
                    pass
        time.sleep(6 * 3600 if d is not None else 300)


# ---- bloqueio automático ---------------------------------------------------------------
def _num(nome, padrao, minimo, maximo):
    try:
        v = int(os.environ.get(nome, padrao))
    except ValueError:
        v = padrao
    return min(max(v, minimo), maximo)


AUTO = os.environ.get("AUTOBLOQUEIO", "1") == "1"
AUTO_LIMITE = _num("AUTOBLOQUEIO_LIMITE", 20, 5, 1000)      # tentativas suspeitas ...
AUTO_JANELA = 600                                            # ... em 10 min
AUTO_HORAS = _num("AUTOBLOQUEIO_HORAS", 24, 0, 8760)         # validade (0 = permanente)
AUTO_MAX_HORA = _num("AUTOBLOQUEIO_MAX_HORA", 30, 1, 1000)
FERRAMENTA = os.environ.get("AR_FERRAMENTA", "/usr/local/sbin/acesso-restrito")
BLQ = os.path.join(L, "bloqueados.conf")
SUSPEITAS = ("DESCONHECIDO", "FALHA", "REPETIDO")   # ALERTA/IP_DIVERGENTE/relógio: quem tem o token
suspeitos, susp_lock = {}, threading.Lock()   # ip -> deque de horários
tentados = {}                                 # ip -> quando tentou bloquear (não repete por 1 h)
bloqueios_hora = collections.deque()
fila_auto = queue.Queue()


def contar_suspeito(cat, ip):
    """Conta a tentativa suspeita; ao passar do limite, põe o IP na fila do bloqueio."""
    if not AUTO or cat not in SUSPEITAS or not ip or ip == "?":
        return
    agora = hora_agora()
    with susp_lock:
        d = suspeitos.setdefault(ip, collections.deque())
        d.append(agora)
        while d and agora - d[0] > AUTO_JANELA:
            d.popleft()
        if len(d) < AUTO_LIMITE or agora - tentados.get(ip, 0) < 3600:
            return
        tentados[ip] = agora
        n = len(d)
        if len(suspeitos) > 5000:   # memória limitada: esquece quem parou
            for k in [k for k, v in suspeitos.items() if not v or agora - v[-1] > AUTO_JANELA]:
                del suspeitos[k]
    fila_auto.put((ip, n, cat))


def autobloqueador():
    while True:
        ip, n, cat = fila_auto.get()
        try:
            agora = hora_agora()
            while bloqueios_hora and agora - bloqueios_hora[0] > 3600:
                bloqueios_hora.popleft()
            if len(bloqueios_hora) >= AUTO_MAX_HORA:
                evento("AUTOBLOQUEIO_RECUSADO", ip, "", f"limite de {AUTO_MAX_HORA} bloqueios automáticos por hora atingido", janela=600)
                continue
            motivo = f"robô na rota dos agentes ({n} tentativas suspeitas em {AUTO_JANELA // 60} min, ex.: {cat})"
            cmd = [FERRAMENTA, "bloquear", ip, motivo, "--automatico"]
            if AUTO_HORAS:
                cmd.append(f"--expira={AUTO_HORAS}h")
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
            if r.returncode == 0:
                bloqueios_hora.append(agora)
                validade = f"por {AUTO_HORAS} h" if AUTO_HORAS else "sem validade"
                registrar(f"BLOQUEADO\t-\t{ip} bloqueado automaticamente {validade}: {motivo}")
                evento("BLOQUEADO_AUTO", ip, "", f"{validade}; {n} tentativas em {AUTO_JANELA // 60} min", janela=0)
            elif r.returncode != 3:   # 3 = já estava bloqueado
                det = " ".join((r.stderr or r.stdout).replace("ERRO:", "").split())[:200]
                registrar(f"AVISO\t-\t{ip} não foi bloqueado automaticamente: {det}")
                evento("AUTOBLOQUEIO_RECUSADO", ip, "", det, janela=0)
        except Exception as e:   # nunca derruba o ouvinte
            registrar(f"ERRO\tbloqueio automático de {ip}: {e}")


def expirar_bloqueios():
    """Bloqueios com validade vencida saem (a ferramenta confere e recarrega o nginx), na
    lista geral e na de cada cliente (listas/bloqueados-<C>.conf)."""
    texto = ""
    for arq in [BLQ] + sorted(glob.glob(os.path.join(L, "bloqueados-*.conf"))):
        try:
            texto += open(arq, encoding="utf-8").read()
        except OSError:
            pass
    agora = hora_agora()
    if any(int(x) <= agora for x in re.findall(r"exp=([0-9]{1,12})\]", texto)):
        r = subprocess.run([FERRAMENTA, "expirar"], capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
        if r.returncode == 0:
            registrar("EXPIROU\t-\tbloqueio(s) com validade vencida removido(s)")
            evento("BLOQUEIO_EXPIROU", "-", "", "validade vencida", janela=0)
        else:
            registrar("ERRO\tnão consegui tirar os bloqueios vencidos: " + " ".join((r.stderr or "").split())[:200])


def registrar(msg):
    msg = re.sub(r"[\x00-\x08\x0a-\x1f\x7f]", "?", msg)   # nada de quebra de linha forjada no log
    fd = os.open(LOG, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o640)
    with os.fdopen(fd, "a", encoding="utf-8") as f:
        f.write(time.strftime("%d/%m/%Y %H:%M:%S", local()) + "\t" + msg + "\n")


def registrar_falha(chave, msg):
    """No máximo um registro por minuto para cada unidade/origem."""
    with falhas_lock:
        agora = hora_agora()
        for k in [k for k, v in falhas.items() if agora - v > 60]: del falhas[k]
        if chave in falhas:
            return
        falhas[chave] = agora
    registrar(msg)


def _gravar_evento(reg):
    linha = json.dumps(reg, ensure_ascii=True, separators=(",", ":")) + "\n"
    try:
        if os.path.exists(EVENTOS) and os.path.getsize(EVENTOS) > EVENTOS_MAX:
            os.replace(EVENTOS, EVENTOS + ".1")
        fd = os.open(EVENTOS, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o640)
        _grupo_painel(fd)
        with os.fdopen(fd, "a", encoding="ascii") as f:
            f.write(linha)
    except OSError:
        pass   # registrar eventos nunca derruba o ouvinte


def evento(cat, ip, un="", det="", janela=60):
    """Um evento da rota dos agentes. Categorias: AUTENTICADO, TESTE, FALHA, ALERTA,
    REPETIDO, FORA_DA_JANELA, IP_DIVERGENTE, DESCONHECIDO (unidade inexistente ou
    pedido malformado: típico de robô varrendo). Repetições do mesmo (categoria, IP,
    unidade) dentro da janela viram um contador; o sinal de rotina usa janela de 1 h."""
    un = re.sub(r"[^A-Za-z0-9_]", "", un or "")[:31]
    ip = re.sub(r"[^0-9A-Fa-f:.]", "", ip or "")[:45] or "?"
    det = re.sub(r"[\x00-\x1f\x7f]", "?", det or "")[:200]
    contar_suspeito(cat, ip)
    k = (cat, ip, un); agora = hora_agora()
    with agreg_lock:
        a = agreg.get(k)
        if a and agora - a["t"] < a["j"]:
            a["n"] += 1; return
        agreg[k] = {"t": agora, "n": 0, "j": janela}
    _gravar_evento({"quando": int(agora), "cat": cat, "ip": ip, "unidade": un, "det": det})


def eventos_pendentes(forcar=False):
    """Grava o contador das repetições que passaram de 1 min (chamado pela varredura)."""
    agora = hora_agora(); saida = []
    with agreg_lock:
        for k, a in list(agreg.items()):
            if forcar or agora - a["t"] >= a["j"]:
                if a["n"]: saida.append((k, a))
                del agreg[k]
    for (cat, ip, un), a in saida:
        _gravar_evento({"quando": int(agora), "cat": cat, "ip": ip, "unidade": un,
                        "det": f"repetido {a['n']} vez(es) desde {time.strftime('%H:%M:%S', local(a['t']))}",
                        "repeticoes": a["n"]})


class Trava:  # exclusão mútua com a ferramenta acesso-restrito (flock)
    def __enter__(self):
        self.f = open(TRAVA, "a"); fcntl.flock(self.f, fcntl.LOCK_EX); return self
    def __exit__(self, *a):
        fcntl.flock(self.f, fcntl.LOCK_UN); self.f.close()


def ler_tokens():
    t = {}
    try:
        for linha in open(AGENTES, encoding="utf-8"):
            m = re.match(r"^\s*([A-Z][A-Z0-9_]{1,30})\s+([0-9a-f]{64})\b", linha)
            if m: t[m.group(1)] = bytes.fromhex(m.group(2))
    except FileNotFoundError:
        pass
    return t


def ler_json(arq):
    try:
        return json.load(open(arq, encoding="utf-8"))
    except (FileNotFoundError, ValueError):
        return {}


def ler_estado():
    return ler_json(ESTADO)


def gravar(arq, texto):
    tmp = arq + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f: f.write(texto)
    os.chmod(tmp, 0o640); _grupo_painel(tmp); os.replace(tmp, arq)


def montar_din(est):
    cab = "".join(l for l in open(DIN, encoding="utf-8") if l.startswith("#")) if os.path.exists(DIN) else ""
    linhas = [f"{d['ip']:<40} {un};   # agente: desde {time.strftime('%d/%m/%Y %H:%M', local(d['desde']))}\n"
              for un, d in sorted(est.items())]
    return cab + "".join(linhas)


def aplicar(est, anterior):
    """Grava a lista dinâmica e recarrega o nginx (gracioso). Volta se o nginx recusar."""
    gravar(DIN, montar_din(est))
    t = subprocess.run(["nginx", "-t"], capture_output=True, text=True)
    if t.returncode != 0:
        gravar(DIN, anterior)
        erro = [l for l in t.stderr.splitlines() if "[emerg]" in l or "[crit]" in l] or t.stderr.strip().splitlines()[-1:]
        registrar("ERRO\tnginx -t recusou a lista dinâmica; mantida a anterior: " + " | ".join(erro)[:500])
        return False
    if subprocess.run(["systemctl", "reload", "nginx"], capture_output=True).returncode != 0:
        subprocess.run(["nginx", "-s", "reload"], capture_output=True)
    if os.access(REMOTO, os.X_OK):   # o firewall restrito acompanha as redes confiáveis
        subprocess.run([REMOTO, "aplicar", "--automatico"], capture_output=True)
    return True


def ip_normal(t):
    """IP na forma canônica, ou "" se não serve. Recusa "scope-id" (fe80::1%x): o texto
    depois do % é livre e iria parar na lista do nginx."""
    if not re.fullmatch(r"[0-9A-Fa-f:.]{2,45}", t or ""):
        return ""
    try:
        ip = ipaddress.ip_address(t)
    except ValueError:
        return ""
    # 127.0.0.1/::1 ja e sempre interno; outros 127.x so saem do proprio servidor (testes)
    if ip.compressed in ("127.0.0.1", "::1") or ip.is_unspecified or ip.is_multicast:
        return ""
    return ip.compressed


class Handler(BaseHTTPRequestHandler):
    server_version = "ar"; sys_version = ""

    def log_message(self, *a):  # silencioso: o nginx já registra o acesso
        pass

    def responder(self, cod, corpo=b"nao encontrado\n", tipo="text/plain"):
        self.send_response(cod); self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(corpo))); self.end_headers(); self.wfile.write(corpo)

    def do_GET(self):
        self.responder(404)

    def do_POST(self):
        rota = self.path
        if rota not in ("/__ar/sinal", "/__ar/teste"):
            return self.responder(404)
        origem = ip_normal(self.headers.get("X-Real-IP", ""))
        un = self.headers.get("X-AR-Unidade", "")

        def nega(cat, det=""):
            evento(cat, origem or self.headers.get("X-Real-IP", ""), un, det)
            return self.responder(404)
        try:
            n = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            return nega("DESCONHECIDO", "tamanho inválido")
        if n <= 0 or n > 4096:
            return nega("DESCONHECIDO", "corpo vazio ou grande demais")
        corpo = self.rfile.read(n)
        ts = self.headers.get("X-AR-Ts", ""); sig = self.headers.get("X-AR-Assinatura", "")
        if not RX_UN.match(un) or not re.fullmatch(r"[0-9]{1,12}", ts) or not re.fullmatch(r"[0-9a-f]{64}", sig) or not origem:
            return nega("DESCONHECIDO", "cabeçalhos ausentes ou inválidos")
        token = ler_tokens().get(un)
        if token is None:
            return nega("DESCONHECIDO", "unidade inexistente")
        if abs(hora_agora() - int(ts)) > JANELA:
            return nega("FORA_DA_JANELA", f"relógio do agente {int(ts) - int(hora_agora()):+d} s")
        msg = f"POST\n{rota}\n{hashlib.sha256(corpo).hexdigest()}\n{ts}\n{un}".encode()
        if not hmac.compare_digest(hmac.new(token, msg, hashlib.sha256).hexdigest(), sig):
            registrar_falha(un + origem, f"FALHA\t{un}\tassinatura inválida vinda de {origem}")
            return nega("FALHA", "assinatura inválida (token errado?)")
        try:
            dados = json.loads(corpo)
            nonce = str(dados.get("nonce", "")); informado = str(dados.get("ip", ""))
            maquina = str(dados.get("maquina", ""))
            nome = re.sub(r"[^A-Za-z0-9_.-]", "", str(dados.get("nome", "")))[:40] or "?"
            placa = re.sub(r"[^A-Za-z0-9 *]", "", str(dados.get("placa", "")))[:24] or "?"
            versao = str(dados.get("versao", ""))
        except (ValueError, AttributeError):
            return nega("FALHA", "corpo inválido")
        versao = versao if RX_VERSAO.match(versao) else ""
        if dados.get("unidade") != un or not re.fullmatch(r"[0-9a-f]{16,64}", nonce) or not re.fullmatch(r"[0-9a-f]{16,64}", maquina):
            return nega("FALHA", "corpo inválido")
        with nonces_lock:
            agora = hora_agora()
            for k in [k for k, v in nonces.items() if agora - v > 2 * JANELA]: del nonces[k]
            if nonce in nonces:
                return nega("REPETIDO", "sinal repetido (replay)")
            nonces[nonce] = agora
        # O IP informado faz parte do que foi assinado: se veio de OUTRO endereço, o sinal
        # foi capturado e reenviado por terceiros (ou há um proxy no caminho). Recusado.
        if informado and ip_normal(informado) != origem:
            informado = re.sub(r"[^0-9A-Fa-f:.]", "", informado)[:45]
            registrar_falha(un + origem, f"AVISO\t{un}\to agente assinou {informado}, mas o sinal veio de {origem}; recusado")
            return nega("IP_DIVERGENTE", f"assinou {informado}")
        if rota == "/__ar/teste":
            # Teste: NADA muda (vínculo, zonas, estado, nginx). Só responde se está tudo certo.
            vinc = ler_json(VINCULOS)
            atual_v = vinc.get(un); id_v = atual_v.get("maquina") if isinstance(atual_v, dict) else atual_v
            situacao = "livre" if not id_v else ("este" if id_v == maquina else "outro")
            evento("TESTE", origem, un, f"vínculo {situacao}" + (f"; agente {versao}" if versao else ""))
            return self.responder(200, json.dumps({"ok": True, "teste": True, "unidade": un, "ip": origem, "vinculo": situacao,
                                                   "hora_servidor": int(hora_agora()), "expira_em": EXPIRA}).encode() + b"\n",
                                  "application/json")
        mudou = False
        with Trava():
            # relê o token aqui dentro: se a unidade foi revogada enquanto o sinal era
            # conferido, ele não pode recriar a zona
            if ler_tokens().get(un) != token:
                return nega("FALHA", "unidade revogada durante o sinal")
            # horário sempre crescente por unidade (gravado: vale mesmo depois de reiniciar,
            # quando a memória dos nonces se perde)
            est = ler_estado(); atual = est.get(un)
            if atual and int(ts) <= int(atual.get("ts", 0)):
                return nega("REPETIDO", "horário repetido ou anterior ao último sinal")
            # Cada unidade fica VINCULADA à máquina do primeiro sinal válido: o token
            # copiado para outro computador é recusado (alerta no log). O vínculo
            # sobrevive à expiração; trocar o PC da UBS: acesso-restrito agente desvincular
            vinc = ler_json(VINCULOS)
            atual_v = vinc.get(un); id_v = atual_v.get("maquina") if isinstance(atual_v, dict) else atual_v
            if not id_v:
                vinc[un] = {"maquina": maquina, "nome": nome, "placa": placa, "desde": hora_agora()}; gravar(VINCULOS, json.dumps(vinc))
                registrar(f"VINCULADO\t{un}\tmáquina {maquina[:12]} ({nome}, placa {placa})")
            elif id_v != maquina:
                registrar(f"ALERTA\t{un}\toutra máquina ({maquina[:12]}, {nome}, placa {placa}) usou o token da unidade, vinda de {origem}; recusado")
                return nega("ALERTA", f"token usado em outra máquina ({nome})")
            if atual and atual.get("ip") == origem:
                atual["ultimo"] = hora_agora(); atual["ts"] = int(ts)   # nada muda no nginx
                if versao: atual["versao"] = versao
                gravar(ESTADO, json.dumps(est))
                evento("AUTENTICADO", origem, un, "mesmo IP", janela=3600)   # rotina: 1 linha por hora
            else:
                anterior = open(DIN, encoding="utf-8").read() if os.path.exists(DIN) else ""
                velho = atual.get("ip") if atual else None
                est[un] = {"ip": origem, "desde": hora_agora(), "ultimo": hora_agora(), "ts": int(ts)}
                if versao: est[un]["versao"] = versao
                if aplicar(est, anterior):
                    gravar(ESTADO, json.dumps(est)); mudou = True
                    registrar(f"MUDOU\t{un}\tde {velho} para {origem}" if velho else f"NOVO\t{un}\t{origem}")
                    evento("AUTENTICADO", origem, un, f"IP mudou (antes {velho})" if velho else "IP novo")
                else:
                    return self.responder(503)
        self.responder(200, json.dumps({"ok": True, "unidade": un, "ip": origem, "mudou": mudou, "expira_em": EXPIRA}).encode() + b"\n",
                       "application/json")


def varredura():
    while True:
        time.sleep(60)
        eventos_pendentes()
        try:
            expirar_bloqueios()
        except Exception as e:
            registrar(f"ERRO\texpirar bloqueios: {e}")
        try:
            with Trava():
                est = ler_estado(); agora = hora_agora()
                vencidos = [un for un, d in est.items() if agora - d.get("ultimo", 0) > EXPIRA]
                if not vencidos:
                    continue
                anterior = open(DIN, encoding="utf-8").read() if os.path.exists(DIN) else ""
                for un in vencidos: registrar(f"EXPIROU\t{un}\t{est[un]['ip']} (sem sinal há mais de {EXPIRA // 60} min)"); del est[un]
                if aplicar(est, anterior): gravar(ESTADO, json.dumps(est))
        except Exception as e:  # nunca derruba o ouvinte
            registrar(f"ERRO\tvarredura: {e}")


if __name__ == "__main__":
    os.makedirs(L, exist_ok=True)
    threading.Thread(target=hora_oficial, daemon=True).start()
    threading.Thread(target=varredura, daemon=True).start()
    threading.Thread(target=autobloqueador, daemon=True).start()
    srv = ThreadingHTTPServer(("127.0.0.1", PORTA), Handler)
    auto = (f"bloqueio automático: {AUTO_LIMITE} tentativas em {AUTO_JANELA // 60} min, "
            + (f"por {AUTO_HORAS} h" if AUTO_HORAS else "sem validade")) if AUTO else "bloqueio automático desligado"
    print(f"ouvinte em 127.0.0.1:{PORTA} (expira em {EXPIRA}s; {auto})", flush=True)
    srv.serve_forever()
