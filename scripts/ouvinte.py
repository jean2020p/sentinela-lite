#!/usr/bin/env python3
"""Ouvinte dos agentes das UBS (nginx-acesso-restrito-ip) - Linux.

O agente de cada UBS envia, assinado com o token da unidade, o IP público da
unidade. O ouvinte mantém a lista de zonas dinâmicas (listas/zonas-dinamicas.conf):
  - IP igual ao atual: só renova a validade (NADA muda no nginx, nada no log);
  - IP novo/diferente: atualiza a lista, recarrega o nginx de forma graciosa
    (nenhuma conexão cai) e registra no log;
  - sem sinal por AGENTE_EXPIRA segundos: o IP sai da lista (registrado).
Segurança: HMAC-SHA256 por unidade (token), janela de 5 min, nonce (anti-replay),
comparação em tempo constante, corpo de no máximo 4 KB, escuta só em 127.0.0.1
(o nginx encaminha /__ar/sinal e aplica limite por IP). Falha = 404 genérico.

Assinatura:  HMAC(token, "POST\\n/__ar/sinal\\n" + sha256(corpo) + "\\n" + ts + "\\n" + unidade)
Cabeçalhos:  X-AR-Unidade, X-AR-Ts (unix), X-AR-Assinatura (hex)
Corpo JSON:  {"unidade": "UBS_CENTRO", "ip": "<IP público visto pelo agente>", "nonce": "<hex>", "maquina": "<id da máquina>"}
Só biblioteca padrão do Python 3.
"""
import fcntl, hashlib, hmac, ipaddress, json, os, re, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONF_DIR = os.environ.get("CONF_DIR", "/etc/nginx/acesso-restrito")
L = os.path.join(CONF_DIR, "listas")
PORTA = int(os.environ.get("OUVINTE_PORTA", "18090"))
EXPIRA = int(os.environ.get("AGENTE_EXPIRA", "1800"))
AGENTES, DIN = os.path.join(L, "agentes.conf"), os.path.join(L, "zonas-dinamicas.conf")
ESTADO, LOG, TRAVA = os.path.join(L, "agentes-estado.json"), os.path.join(L, "agentes.log"), os.path.join(L, ".trava")
VINCULOS = os.path.join(L, "agentes-maquinas.json")   # unidade -> máquina vinculada
REMOTO = os.path.join(CONF_DIR, "redes-confiaveis.sh")
RX_UN = re.compile(r"^[A-Z][A-Z0-9_]{1,30}$")
JANELA = 300
nonces, nonces_lock = {}, threading.Lock()
falhas, falhas_lock = {}, threading.Lock()   # limita o registro de falhas (não enche o disco)


def registrar(msg):
    msg = re.sub(r"[\x00-\x08\x0a-\x1f\x7f]", "?", msg)   # nada de quebra de linha forjada no log
    fd = os.open(LOG, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o640)
    with os.fdopen(fd, "a", encoding="utf-8") as f:
        f.write(time.strftime("%d/%m/%Y %H:%M:%S") + "\t" + msg + "\n")


def registrar_falha(chave, msg):
    """No máximo um registro por minuto para cada unidade/origem."""
    with falhas_lock:
        agora = time.time()
        for k in [k for k, v in falhas.items() if agora - v > 60]: del falhas[k]
        if chave in falhas:
            return
        falhas[chave] = agora
    registrar(msg)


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
    os.chmod(tmp, 0o640); os.replace(tmp, arq)


def montar_din(est):
    cab = "".join(l for l in open(DIN, encoding="utf-8") if l.startswith("#")) if os.path.exists(DIN) else ""
    linhas = [f"{d['ip']:<40} {un};   # agente: desde {time.strftime('%d/%m/%Y %H:%M', time.localtime(d['desde']))}\n"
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
        if self.path != "/__ar/sinal":
            return self.responder(404)
        try:
            n = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            return self.responder(404)
        if n <= 0 or n > 4096:
            return self.responder(404)
        corpo = self.rfile.read(n)
        un = self.headers.get("X-AR-Unidade", ""); ts = self.headers.get("X-AR-Ts", "")
        sig = self.headers.get("X-AR-Assinatura", ""); origem = ip_normal(self.headers.get("X-Real-IP", ""))
        if not RX_UN.match(un) or not re.fullmatch(r"[0-9]{1,12}", ts) or not re.fullmatch(r"[0-9a-f]{64}", sig) or not origem:
            return self.responder(404)
        token = ler_tokens().get(un)
        if token is None or abs(time.time() - int(ts)) > JANELA:
            return self.responder(404)
        msg = f"POST\n/__ar/sinal\n{hashlib.sha256(corpo).hexdigest()}\n{ts}\n{un}".encode()
        if not hmac.compare_digest(hmac.new(token, msg, hashlib.sha256).hexdigest(), sig):
            registrar_falha(un + origem, f"FALHA\t{un}\tassinatura inválida vinda de {origem}")
            return self.responder(404)
        try:
            dados = json.loads(corpo)
            nonce = str(dados.get("nonce", "")); informado = str(dados.get("ip", ""))
            maquina = str(dados.get("maquina", ""))
            nome = re.sub(r"[^A-Za-z0-9_.-]", "", str(dados.get("nome", "")))[:40] or "?"
            placa = re.sub(r"[^A-Za-z0-9 *]", "", str(dados.get("placa", "")))[:24] or "?"
        except (ValueError, AttributeError):
            return self.responder(404)
        if dados.get("unidade") != un or not re.fullmatch(r"[0-9a-f]{16,64}", nonce) or not re.fullmatch(r"[0-9a-f]{16,64}", maquina):
            return self.responder(404)
        with nonces_lock:
            agora = time.time()
            for k in [k for k, v in nonces.items() if agora - v > 2 * JANELA]: del nonces[k]
            if nonce in nonces:
                return self.responder(404)   # sinal repetido (replay)
            nonces[nonce] = agora
        # O IP informado faz parte do que foi assinado: se veio de OUTRO endereço, o sinal
        # foi capturado e reenviado por terceiros (ou há um proxy no caminho). Recusado.
        if informado and ip_normal(informado) != origem:
            informado = re.sub(r"[^0-9A-Fa-f:.]", "", informado)[:45]
            registrar_falha(un + origem, f"AVISO\t{un}\to agente assinou {informado}, mas o sinal veio de {origem}; recusado")
            return self.responder(404)
        mudou = False
        with Trava():
            # relê o token aqui dentro: se a unidade foi revogada enquanto o sinal era
            # conferido, ele não pode recriar a zona
            if ler_tokens().get(un) != token:
                return self.responder(404)
            # horário sempre crescente por unidade (gravado: vale mesmo depois de reiniciar,
            # quando a memória dos nonces se perde)
            est = ler_estado(); atual = est.get(un)
            if atual and int(ts) <= int(atual.get("ts", 0)):
                return self.responder(404)
            # Cada unidade fica VINCULADA à máquina do primeiro sinal válido: o token
            # copiado para outro computador é recusado (alerta no log). O vínculo
            # sobrevive à expiração; trocar o PC da UBS: acesso-restrito agente desvincular
            vinc = ler_json(VINCULOS)
            atual_v = vinc.get(un); id_v = atual_v.get("maquina") if isinstance(atual_v, dict) else atual_v
            if not id_v:
                vinc[un] = {"maquina": maquina, "nome": nome, "placa": placa, "desde": time.time()}; gravar(VINCULOS, json.dumps(vinc))
                registrar(f"VINCULADO\t{un}\tmáquina {maquina[:12]} ({nome}, placa {placa})")
            elif id_v != maquina:
                registrar(f"ALERTA\t{un}\toutra máquina ({maquina[:12]}, {nome}, placa {placa}) usou o token da unidade, vinda de {origem}; recusado")
                return self.responder(404)
            if atual and atual.get("ip") == origem:
                atual["ultimo"] = time.time(); atual["ts"] = int(ts); gravar(ESTADO, json.dumps(est))   # nada muda no nginx
            else:
                anterior = open(DIN, encoding="utf-8").read() if os.path.exists(DIN) else ""
                velho = atual.get("ip") if atual else None
                est[un] = {"ip": origem, "desde": time.time(), "ultimo": time.time(), "ts": int(ts)}
                if aplicar(est, anterior):
                    gravar(ESTADO, json.dumps(est)); mudou = True
                    registrar(f"MUDOU\t{un}\tde {velho} para {origem}" if velho else f"NOVO\t{un}\t{origem}")
                else:
                    return self.responder(503)
        self.responder(200, json.dumps({"ok": True, "unidade": un, "ip": origem, "mudou": mudou, "expira_em": EXPIRA}).encode() + b"\n",
                       "application/json")


def varredura():
    while True:
        time.sleep(60)
        try:
            with Trava():
                est = ler_estado(); agora = time.time()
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
    threading.Thread(target=varredura, daemon=True).start()
    srv = ThreadingHTTPServer(("127.0.0.1", PORTA), Handler)
    print(f"ouvinte em 127.0.0.1:{PORTA} (expira em {EXPIRA}s)", flush=True)
    srv.serve_forever()
