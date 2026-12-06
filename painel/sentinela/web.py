"""Servidor HTTP do painel. Escuta SÓ em 127.0.0.1; de fora, chega-se pelo nginx (domínio
próprio, HTTPS, limite de taxa no /login), que repassa X-Real-IP e X-AR-Interna (1 quando
a origem é da rede interna/gestão). Acesso direto em 127.0.0.1 (o assistente aberto pelo
instalador no próprio servidor) conta como interno.

Proteções em toda resposta: CSP estrita sem 'unsafe-inline', nosniff, sem referrer, sem
cache, sem moldura (frame). Todo POST confere a origem (Origin/Referer) e o token CSRF da
sessão (no login, um token "pre" de cookie + formulário). Cookie __Host-, Secure,
HttpOnly, SameSite=Strict."""
import email.parser
import email.policy
import hmac
import json
import http.cookies
import ipaddress
import os
import re
import shutil
import sys
import time
import traceback
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import (auditoria, cifra, contas, executor, hora, identidade, implantar, origem, paginas, qr, saude, servidor, setup, telas,
               telas_backups, telas_config, totp)
from .banco import Banco
from .paginas import e

COOKIE = "__Host-sentinela"
COOKIE_PRE = "__Host-sentinela-pre"
# rede interna por HTTP (http://<IP do servidor>:porta, sem certificado): o navegador não guarda
# cookie "Secure" fora do HTTPS, então ali a sessão usa estes nomes (sem Secure)
COOKIE_INT = "sentinela-sessao"
COOKIE_INT_PRE = "sentinela-pre"
ESTATICO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "estatico")
CSP = ("default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; form-action 'self'; "
       "frame-ancestors 'none'; base-uri 'none'; connect-src 'self'")


class Config:
    def __init__(self, env=None):
        env = os.environ if env is None else env
        padrao = (os.path.join(os.environ.get("ProgramData", r"C:\ProgramData"), "nginx-acesso-restrito-ip", "painel")
                  if os.name == "nt" else "/var/lib/sentinela-painel")
        self.dados = env.get("PAINEL_DADOS") or padrao
        self.porta = int(env.get("PAINEL_PORTA") or 18091)
        self.exige_2fa = (env.get("PAINEL_2FA") or "0") == "1"
        self.inatividade = max(5, min(480, int(env.get("PAINEL_SESSAO_MIN") or 15))) * 60
        self.escutar = env.get("PAINEL_ESCUTAR") or "127.0.0.1"   # testes usam outro 127.x
        # listas da proxy (só leitura) e quem executa as ações (lista fechada)
        self.executor = env.get("PAINEL_EXECUTOR") or "ferramenta"          # ferramenta | simulado
        self.hora_oficial = (env.get("PAINEL_HORA_OFICIAL") or "1") == "1"  # 0: só o relógio da máquina
        self.conf_dir = env.get("PAINEL_CONF_DIR") or (
            os.path.join(self.dados, "demonstracao") if self.executor == "simulado" else servidor.conf_dir_padrao())
        self.ferramenta = env.get("PAINEL_FERRAMENTA") or None
        self.agente_expira = int(env.get("AGENTE_EXPIRA") or 1800)
        # registro de acessos do nginx (origem dos acessos) e token opcional do ipinfo.io (cidade/provedor)
        padrao_log = (os.path.join(self.conf_dir, "acesso-restrito-access.log") if self.executor == "simulado"
                      else os.path.join(servidor.PASTA_WINDOWS, "logs", "acesso-restrito-access.log") if os.name == "nt"
                      else "/var/log/nginx/acesso-restrito-access.log")
        self.log_acesso = env.get("PAINEL_LOG_ACESSO") or padrao_log
        self.ipinfo_token = env.get("PAINEL_IPINFO_TOKEN") or ""
        # o nginx da frente se identifica com este segredo (cabeçalho X-AR-Proxy); sem ele, os
        # cabeçalhos X-Real-IP e X-AR-Interna NÃO valem (qualquer um poderia mandá-los)
        self.segredo_proxy = env.get("PAINEL_SEGREDO_PROXY") or ""
        # onde o segredo fica no disco (a mesma fonte do arquivo que o nginx inclui): se o nginx mandar
        # outro valor (o serviço do painel ficou com uma cópia antiga), o painel relê e acompanha
        self.segredo_arquivos = [a for a in (env.get("PAINEL_SEGREDO_ARQ") or (
            os.path.join(os.environ.get("ProgramData", r"C:\ProgramData"), "nginx-acesso-restrito-ip", "painel-segredo")
            if os.name == "nt" else "/etc/sentinela-lite/painel-segredo"),
            os.path.join(self.conf_dir, "painel-segredo.conf")) if a]
        # domínios pelos quais o painel é aberto (pelo nginx); acesso direto só por 127.0.0.1/localhost
        self.dominios = [d.strip().lower() for d in (env.get("PAINEL_DOMINIO") or "").split(",") if d.strip()]


def _trocar_banco_restaurado(dados):
    """Restauração de um backup do Sentinela: a ferramenta deixa o banco das contas (e a chave do 2FA)
    em <dados>/restaurar; o painel troca ao iniciar (com o banco aberto não dá). O atual fica guardado."""
    r = os.path.join(dados, "restaurar")
    novo = os.path.join(r, "painel.db")
    if not os.path.isfile(novo):
        return
    guarda = os.path.join(dados, "antes-de-restaurar-" + time.strftime("%Y%m%d-%H%M%S", hora.local()))
    os.makedirs(guarda, exist_ok=True)

    def mover(de, para):
        # no Windows, um arquivo aberto por outro processo (o painel anterior terminando, um antivírus
        # lendo o arquivo recém-copiado) não pode ser movido: tenta de novo por até 30 s
        for i in range(60):
            try:
                os.replace(de, para)
                return
            except PermissionError:
                if i == 59:
                    raise
                time.sleep(0.5)
    try:
        for n in ("painel.db", "painel.db-wal", "painel.db-shm", "chave-2fa"):
            a = os.path.join(dados, n)
            if os.path.isfile(a):
                mover(a, os.path.join(guarda, n))
        mover(novo, os.path.join(dados, "painel.db"))
    except OSError as x:
        # não derruba o painel: as contas em uso voltam para o lugar e a troca fica para o próximo início
        for n in ("painel.db", "painel.db-wal", "painel.db-shm", "chave-2fa"):
            if os.path.isfile(os.path.join(guarda, n)) and not os.path.exists(os.path.join(dados, n)):
                try:
                    os.replace(os.path.join(guarda, n), os.path.join(dados, n))
                except OSError:
                    pass
        print(f"AVISO: não consegui trocar as contas do painel pelas do backup ({x}); tento de novo ao reiniciar",
              file=sys.stderr, flush=True)
        return
    if os.path.isfile(os.path.join(r, "chave-2fa")):
        os.replace(os.path.join(r, "chave-2fa"), os.path.join(dados, "chave-2fa"))
    shutil.rmtree(r, ignore_errors=True)
    print(f"contas do painel restauradas do backup (as anteriores ficaram em {guarda})", file=sys.stderr, flush=True)


class Painel:
    def __init__(self, cfg):
        self.cfg = cfg
        os.makedirs(cfg.dados, exist_ok=True)
        _trocar_banco_restaurado(cfg.dados)
        self.banco = Banco(os.path.join(cfg.dados, "painel.db"))
        self.mestra = cifra.carregar_chave(os.path.join(cfg.dados, "chave-2fa"))
        self.segredo_proxy = cfg.segredo_proxy or _segredo_arquivo(os.path.join(cfg.dados, "segredo-proxy"))
        self._releitura = self._aviso_segredo = 0.0
        self.servidor = servidor.Servidor(cfg.conf_dir, cfg.agente_expira)
        self.paises = origem.Paises(os.path.join(cfg.conf_dir, "listas", "paises.db"))
        if cfg.executor == "simulado":
            if not self.servidor.instalado():
                executor.criar_demonstracao(cfg.conf_dir)
            executor.garantir_env_demonstracao(cfg.conf_dir)
            if not os.path.isfile(os.path.join(cfg.conf_dir, "acesso-restrito-access.log")):
                origem.criar_demonstracao(cfg.conf_dir)
            self.executor = executor.Simulado(cfg.conf_dir)
            paginas.DEMO = True
        else:
            self.executor = executor.Ferramenta(cfg.ferramenta)
        self.saude = saude.Saude(self.executor)   # "operando normalmente?" (em segundo plano)
        # rodapé (só depois de entrar): a versão instalada
        paginas.VERSAO = _versao_instalada(cfg.conf_dir)


_RX_SERVER_NAME = re.compile(r"(?m)^\s*server_name\s+([^;]+);")


def _dominios_painel(painel):
    """Domínio do painel em uso: o do nginx (conf/painel/painel.conf), relido no máximo a cada 5 s. O
    domínio muda pelo próprio painel, sem reiniciar o serviço; sem o arquivo, vale o do ambiente."""
    agora = time.monotonic()
    c = getattr(painel, "_doms_cache", None)
    if c and agora - c[0] < 5:
        return c[1]
    doms = list(painel.cfg.dominios)
    arq = os.path.join(painel.cfg.conf_dir, "painel", "painel.conf")
    if painel.cfg.executor != "simulado" and os.path.isdir(painel.cfg.conf_dir):
        try:
            with open(arq, encoding="utf-8", errors="replace") as f:
                doms = sorted({d.lower() for m in _RX_SERVER_NAME.findall(f.read()) for d in m.split() if d != "_"})
        except FileNotFoundError:
            doms = []          # sem domínio próprio (acesso de fora desligado)
        except OSError:
            pass               # sem permissão de leitura: fica o do ambiente
    painel._doms_cache = (agora, doms)
    return doms


def _conferir_segredo(painel, recebido):
    """O segredo que o nginx mandou confere? Se não, relê a fonte no disco (no máximo a cada 5 s): o
    nginx inclui um arquivo gerado dela, e o serviço do painel pode ter ficado com uma cópia antiga
    (reinstalação, segredo recriado). Só arquivos que apenas o administrador/SYSTEM gravam."""
    if _igual(recebido, painel.segredo_proxy):
        return True
    agora = time.monotonic()
    if agora - painel._releitura < 5:
        return False
    painel._releitura = agora
    for arq in painel.cfg.segredo_arquivos:
        try:
            with open(arq, encoding="utf-8", errors="replace") as f:
                m = re.search(r"(?<![0-9a-f])([0-9a-f]{64})(?![0-9a-f])", f.read())
        except OSError:
            continue
        if m and _igual(recebido, m.group(1)):
            painel.segredo_proxy = m.group(1)
            print(f"painel: segredo do nginx atualizado a partir de {arq}", file=sys.stderr, flush=True)
            return True
    if agora - painel._aviso_segredo > 60:
        painel._aviso_segredo = agora
        print("painel: pedido pelo nginx com segredo (X-AR-Proxy) diferente do configurado; reaplique a configuração",
              file=sys.stderr, flush=True)
    return False


def _versao_instalada(conf_dir):
    """Versão do Sentinela Lite: a instalada (versao.env) ou a do pacote do painel (VERSION)."""
    aqui = os.path.dirname(os.path.abspath(__file__))
    for arq, rx in ((os.path.join(conf_dir, "versao.env"), r"(?m)^VERSAO=([0-9]+\.[0-9]+\.[0-9]+)"),
                    (os.path.join(aqui, "..", "..", "VERSION"), r"^\s*([0-9]+\.[0-9]+\.[0-9]+)"),
                    ("/usr/local/lib/sentinela-lite/pacote/VERSION", r"^\s*([0-9]+\.[0-9]+\.[0-9]+)")):
        try:
            with open(arq, encoding="utf-8") as f:
                m = re.search(rx, f.read())
            if m:
                return "v" + m.group(1)
        except OSError:
            pass
    return ""


def _segredo_arquivo(caminho):
    """Segredo compartilhado com o nginx da frente (texto, permissão 600); cria se faltar."""
    try:
        with open(caminho, encoding="ascii") as f:
            s = f.read().strip()
        if re.fullmatch(r"[0-9a-f]{64}", s):
            return s
        raise ValueError(f"segredo do proxy inválido em {caminho}")
    except FileNotFoundError:
        s = os.urandom(32).hex()
        fd = os.open(caminho, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="ascii") as f:
            f.write(s + "\n")
        return s


def _igual(a, b):
    """Comparação em tempo constante que não quebra com acentos (compare_digest só aceita ASCII em str)."""
    return hmac.compare_digest((a or "").encode("utf-8", "replace"), (b or "").encode("utf-8", "replace"))


RX_VOLTA = re.compile(r"/[A-Za-z0-9/_.\-]*(\?[A-Za-z0-9_.=&%:+,~\-]*)?")


def caminho_interno(volta, padrao="/"):
    """Só caminhos do próprio painel (nada de //, \\, esquema, TAB/CR/LF): sem redirecionamento aberto."""
    return volta if (volta and len(volta) <= 300 and RX_VOLTA.fullmatch(volta) and not volta.startswith("//")) else padrao


def _ip_valido(t):
    try:
        return ipaddress.ip_address(t).compressed
    except ValueError:
        return ""


class Handler(BaseHTTPRequestHandler):
    server_version = "sentinela"
    sys_version = ""
    protocol_version = "HTTP/1.1"
    timeout = 30   # conexão parada não prende uma thread para sempre
    painel: Painel = None
    _avisos = {}   # mensagem depois de uma ação (POST -> redireciona -> GET mostra), por sessão

    def log_message(self, *a):   # o nginx registra os acessos; erros vão para a auditoria/stderr
        pass

    # ------------------------------------------------------------ requisição
    def _preparar(self):
        self.id_req = os.urandom(8).hex()
        self.novos_cookies = []
        self.corpo_lido = False
        par = self.client_address[0]
        local = par.startswith("127.") or par == "::1"
        xr = _ip_valido(self.headers.get("X-Real-IP", "").strip())
        segredo = self.headers.get("X-AR-Proxy", "")
        self.host_ok = True
        pelo_nginx = False
        if local and segredo and xr and _conferir_segredo(self.painel, segredo):
            # pelo nginx da frente (provou o segredo): o IP, a rede interna e o protocolo que ELE informou
            pelo_nginx = True
            self.ip = xr
            self.interna = self.headers.get("X-AR-Interna", "") == "1"
            self.proto = "http" if self.headers.get("X-Forwarded-Proto", "") == "http" else "https"
            if self.proto == "http":   # HTTP só dentro da rede; de fora, só pelo domínio com HTTPS
                self.host_ok = self.interna
            else:
                doms = _dominios_painel(self.painel)
                self.host_ok = not doms or self._host_sem_porta() in doms
        elif segredo or xr or "X-AR-Interna" in self.headers:
            # cabeçalhos de proxy sem o segredo: alguém tentando se passar pelo nginx. Vale como de fora.
            self.ip = xr or par
            self.interna = False
            self.proto = "https"
            self.host_ok = False
        else:   # acesso direto no próprio servidor (assistente, túnel SSH): só pelo endereço local
            self.ip = par
            self.proto = "http"
            self.host_ok = self._host_local()
            self.interna = local and self.host_ok
        # cookie "Secure" (e o prefixo __Host-) só onde o navegador aceita: HTTPS e o próprio servidor (localhost)
        self.cookie_seguro = not (pelo_nginx and self.proto == "http")
        self.ck, self.ck_pre = (COOKIE, COOKIE_PRE) if self.cookie_seguro else (COOKIE_INT, COOKIE_INT_PRE)
        self.cookies = {}
        try:
            c = http.cookies.SimpleCookie()
            c.load(self.headers.get("Cookie", ""))
            self.cookies = {k: v.value for k, v in c.items()}
        except http.cookies.CookieError:
            pass
        self.caminho = urllib.parse.urlsplit(self.path).path

    def _host_sem_porta(self):
        h = self.headers.get("Host", "").strip().lower()
        return h[:h.rindex(":")] if ":" in h and not h.endswith("]") else h

    def _host_local(self):
        """Acesso direto: o Host tem de ser o endereço local do painel (contra DNS rebinding)."""
        porta = self.server.server_address[1]
        h = self.headers.get("Host", "").strip().lower()
        nomes = {"127.0.0.1", "localhost", "[::1]", self.painel.cfg.escutar}
        return h in {f"{n}:{porta}" for n in nomes} | ({"127.0.0.1", "localhost"} if porta == 80 else set())

    def _form(self):
        try:
            n = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            n = -1
        self.arquivos = {}
        if self.caminho in ROTAS_ARQUIVO and "multipart/form-data" in self.headers.get("Content-Type", ""):
            return self._multipart(n)
        if n < 0 or n > 65536:
            raise ValueError("corpo grande demais")
        bruto = self.rfile.read(n).decode("utf-8", "replace") if n else ""
        self.corpo_lido = True
        if "application/x-www-form-urlencoded" not in self.headers.get("Content-Type", ""):
            raise ValueError("tipo de conteúdo inesperado")
        q = urllib.parse.parse_qs(bruto, keep_blank_values=True, max_num_fields=40)
        return {k: v[0] for k, v in q.items()}

    def _multipart(self, n):
        """multipart/form-data (só nas rotas de ROTAS_ARQUIVO): campos em self.f, arquivos em self.arquivos."""
        if n < 0 or n > ARQUIVO_MAX:
            raise ValueError("arquivo grande demais")
        bruto = self.rfile.read(n) if n else b""
        self.corpo_lido = True
        msg = email.parser.BytesParser(policy=email.policy.HTTP).parsebytes(
            b"Content-Type: " + self.headers.get("Content-Type", "").encode("latin-1", "replace") + b"\r\n\r\n" + bruto)
        if not msg.is_multipart():
            raise ValueError("formulário inválido")
        campos = {}
        for i, parte in enumerate(msg.iter_parts()):
            nome = parte.get_param("name", header="content-disposition")
            if i >= 20 or not nome:
                raise ValueError("formulário inválido")
            conteudo = parte.get_payload(decode=True) or b""
            if parte.get_filename() is not None:
                self.arquivos[nome] = conteudo
            else:
                campos[nome] = conteudo.decode("utf-8", "replace")
        return campos

    def _origem_ok(self):
        """POST só do próprio painel: Origin (ou Referer) igual ao endereço do painel."""
        host = self.headers.get("Host", "")
        esperado = f"{self.proto}://{host}"
        o = self.headers.get("Origin")
        if o is not None:
            return _igual(o, esperado)
        r = self.headers.get("Referer", "")
        return bool(r) and (r == esperado or r.startswith(esperado + "/"))

    # ------------------------------------------------------------ resposta
    def _cabecalhos(self, cod, tipo, tamanho, extra=None, csp=CSP):
        self.send_response(cod)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(tamanho))
        self.send_header("Content-Security-Policy", csp)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "same-origin")   # no-referrer faria o navegador mandar Origin: null nos POST
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("Permissions-Policy", "camera=(), microphone=(), geolocation=(), payment=()")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Request-Id", self.id_req)
        for c in self.novos_cookies:
            self.send_header("Set-Cookie", c)
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()

    def avisar(self, aviso="", erro=""):
        if self.sessao:
            self._avisos[self.sessao["token_hash"]] = (aviso, erro, hora.agora())

    def pegar_aviso(self):
        a = self._avisos.pop(self.sessao["token_hash"], None) if self.sessao else None
        if len(self._avisos) > 200:   # sessões que nunca voltaram
            for k in [k for k, v in list(self._avisos.items()) if hora.agora() - v[2] > 600]:
                self._avisos.pop(k, None)
        return (a[0], a[1]) if a else ("", "")

    def html(self, corpo, cod=200):
        tema = self.cookies.get("tema", "")
        if tema in paginas.TEMAS and tema != "auto":
            corpo = corpo.replace('<html lang="pt-BR" data-tema="auto">', f'<html lang="pt-BR" data-tema="{tema}">', 1)
        if paginas.MARCA_SAUDE in corpo:
            logado = getattr(self, "sessao", None) and self.sessao["etapa"] == "ok"
            corpo = corpo.replace(paginas.MARCA_SAUDE, telas.faixa_saude(self) if logado else "", 1)
        b = corpo.encode("utf-8")
        self._cabecalhos(cod, "text/html; charset=utf-8", len(b))
        if self.command != "HEAD":
            self.wfile.write(b)

    def html_previa(self, corpo):
        """Página de terceiros só para VER (a de bloqueio, com estilo embutido): sem script, sem
        formulário, sem rede; só o estilo dela."""
        b = corpo.encode("utf-8")
        self._cabecalhos(200, "text/html; charset=utf-8", len(b),
                         csp="default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; "
                             "frame-ancestors 'none'; base-uri 'none'")
        if self.command != "HEAD":
            self.wfile.write(b)

    def ir(self, destino):
        if any(c in destino for c in "\r\n\t\0") or not destino.startswith("/"):
            destino = "/"   # nunca: cabeçalho injetado nem redirecionamento para fora
        self._cabecalhos(303, "text/plain; charset=utf-8", 0, {"Location": destino})

    def erro(self, cod):
        self.html(paginas.pagina_erro(cod, self.id_req), cod)

    def send_error(self, code, message=None, explain=None):
        """Erros do próprio http.server (linha inválida, método não suportado): mesma página e
        mesmos cabeçalhos de segurança das outras respostas; e fecha a conexão."""
        self.close_connection = True
        if not hasattr(self, "id_req"):
            self.id_req = os.urandom(8).hex()
        self.novos_cookies, self.cookies = [], getattr(self, "cookies", {})
        try:
            self.html(paginas.pagina_erro(code if code in (400, 403, 404, 429) else 400, self.id_req), code)
        except Exception:
            super().send_error(code, message, explain)

    def do_PUT(self):
        self.send_error(405)

    do_DELETE = do_PATCH = do_OPTIONS = do_TRACE = do_CONNECT = do_PUT

    def cookie(self, nome, valor, max_age=None, preferencia=False):
        seguro = " Secure;" if self.cookie_seguro else ""
        a = f"{nome}={valor}; Path=/;{seguro} HttpOnly; SameSite=Strict"
        if preferencia:   # só a escolha do tema: nada de sessão
            a = f"{nome}={valor}; Path=/; SameSite=Lax"
        if max_age is not None:
            a += f"; Max-Age={max_age}"
        self.novos_cookies.append(a)

    def audit(self, acao, resultado, alvo="", detalhes=None):
        u = self.sessao
        quem = (identidade.mascarar(u["login_tipo"], u["login"]) if u and u["login_tipo"] != "nome" else (u["login"] if u else ""))
        auditoria.registrar(self.painel.banco, acao, resultado, usuario=quem, ip=self.ip, alvo=alvo,
                            detalhes=detalhes, id_req=self.id_req)

    # ------------------------------------------------------------ despacho
    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        self._tratar("GET")

    def do_POST(self):
        self._tratar("POST")

    def _tratar(self, metodo):
        try:
            self._preparar()
            if "Transfer-Encoding" in self.headers:   # só Content-Length (nada de corpo em pedaços)
                self.close_connection = True
                return self.erro(400)
            if not self.host_ok:
                self.close_connection = True
                return self.erro(403)
            if self.caminho.startswith("/estatico/") and metodo == "GET":
                return self._estatico()
            self.sessao = contas.sessao(self.painel.banco, self.cookies.get(self.ck, ""), self.painel.cfg.inatividade)
            if self.sessao and self.sessao["etapa"] != "ok" and self.sessao["ip"] != self.ip:
                # etapa do login (código do 2FA) presa ao IP de onde veio a senha
                contas.encerrar(self.painel.banco, self.cookies.get(self.ck, ""))
                self.sessao = None
            if self.sessao and not self.interna and not self.sessao["tem_2fa"]:
                # sessão aberta de dentro, sem 2FA, usada de fora (cookie levado/roubado): cai
                contas.encerrar(self.painel.banco, self.cookies.get(self.ck, ""))
                self.sessao = None
            if metodo == "POST":
                if not self._origem_ok():
                    self.close_connection = True
                    return self.erro(403)
                if self.caminho not in ("/login", "/setup"):
                    if not self.sessao:
                        self.close_connection = True
                        return self.erro(403)
                    if self.caminho in ("/backups/importar", "/backups/exportar") and (
                            not self.interna or self.sessao["etapa"] != "ok"):
                        self.close_connection = True
                        return self.erro(403)
                try:
                    self.f = self._form()
                except ValueError:
                    self.close_connection = True
                    return self.erro(400)
                if self.caminho not in ("/login", "/setup"):   # sem sessão ainda: token "pre" de cookie + formulário
                    if not _igual(self.f.get("csrf", ""), self.sessao["csrf"]):
                        return self.erro(403)
            rota = ROTAS.get((metodo, self.caminho))
            if not rota:
                return self.erro(404)
            etapa_exigida = rota[1]
            if etapa_exigida == "ok" and (not self.sessao or self.sessao["etapa"] != "ok"):
                return self.ir("/login")
            if (etapa_exigida == "ok" and self.sessao["trocar_senha"]
                    and self.caminho not in ("/trocar-senha", "/sair")):
                return self.ir("/trocar-senha")   # senha provisória do instalador: antes de qualquer outra tela
            if etapa_exigida in ("2fa", "cadastro2fa") and (not self.sessao or self.sessao["etapa"] != etapa_exigida):
                return self.ir("/login")
            rota[0](self)
        except Exception:
            self.close_connection = True
            traceback.print_exc(file=sys.stderr)
            try:
                self.erro(500)
            except Exception:
                pass

    def _estatico(self):
        nome = self.caminho[len("/estatico/"):]
        if not re.fullmatch(r"[a-z0-9-]+\.(css|js)", nome):
            return self.erro(404)
        arq = os.path.join(ESTATICO, nome)
        if not os.path.isfile(arq):
            return self.erro(404)
        with open(arq, "rb") as f:
            b = f.read()
        tipo = "text/css; charset=utf-8" if nome.endswith(".css") else "text/javascript; charset=utf-8"
        self._cabecalhos(200, tipo, len(b))
        if self.command != "HEAD":
            self.wfile.write(b)


# ============================================================ rotas
def _usuario(h):
    return h.painel.banco.um("SELECT * FROM usuarios WHERE id = ?", h.sessao["usuario_id"])


def _setup_aberto(h):
    """A tela /setup só existe de dentro da rede, sem administrador e com uma chave válida esperando."""
    return h.interna and not contas.admin(h.painel.banco) and setup.pendente(h.painel.cfg.dados)


def login_get(h):
    if h.sessao and h.sessao["etapa"] == "ok":
        return h.ir("/")
    if _sem_admin_dentro(h):   # painel recém-instalado: primeiro cria o administrador (ou gera chave nova)
        return h.ir("/setup")
    pre = os.urandom(24).hex()
    h.cookie(h.ck_pre, pre, 600)
    h.html(paginas.login(pre))


def login_post(h):
    pre_c, pre_f = h.cookies.get(h.ck_pre, ""), h.f.get("pre", "")
    if not pre_c or not _igual(pre_c, pre_f):
        return h.erro(403)
    b = h.painel.banco
    if not contas.admin(b):
        return h.html(paginas.login(pre_c, "O painel ainda não tem administrador. Abra o endereço mostrado no fim da "
                                           "instalação ou, no servidor: acesso-restrito painel setup"), 403)
    texto = h.f.get("login", "")
    try:
        etapa, alvo = contas.entrar(b, texto, h.f.get("senha", ""), h.ip, h.interna, h.painel.cfg.exige_2fa)
    except contas.ErroConta as x:
        return h.html(paginas.login(pre_c, str(x), texto), 401)
    if h.sessao:
        contas.encerrar(b, h.cookies.get(h.ck, ""))
    tok = contas.criar_sessao(b, alvo["id"], h.ip, h.headers.get("User-Agent", ""), etapa)
    h.cookie(h.ck, tok)
    h.cookie(h.ck_pre, "", 0)
    if etapa == "ok":
        contas.concluir_login(b, alvo, h.ip, alvo["login"])
        return h.ir("/")
    h.ir("/2fa" if etapa == "2fa" else "/2fa/cadastro")


def _sem_admin_dentro(h):
    """Painel ainda sem administrador, aberto de dentro (rede liberada, túnel ou o próprio servidor)."""
    return h.interna and not contas.admin(h.painel.banco)


def setup_get(h, erro="", login_valor="admin", cod=200):
    if not _setup_aberto(h):
        if _sem_admin_dentro(h):   # a chave venceu, foi usada ou errada demais: explica como gerar outra
            return h.html(paginas.setup_sem_chave())
        return h.erro(404)
    pre = os.urandom(24).hex()
    h.cookie(h.ck_pre, pre, 1800)
    h.html(paginas.setup(pre, erro, login_valor), cod)


def setup_post(h):
    pre_c, pre_f = h.cookies.get(h.ck_pre, ""), h.f.get("pre", "")
    if not pre_c or not _igual(pre_c, pre_f):
        return h.erro(403)
    if not _setup_aberto(h):
        return h.erro(404)
    b, dados = h.painel.banco, h.painel.cfg.dados
    texto = h.f.get("login", "").strip() or "admin"
    if not setup.conferir(dados, h.f.get("chave", "")):
        auditoria.registrar(b, "setup", "negado", ip=h.ip, detalhes={"motivo": "chave"}, id_req=h.id_req)
        if not setup.pendente(dados):   # tentativas demais: a chave foi apagada
            return h.html(paginas.setup_sem_chave()) if _sem_admin_dentro(h) else h.erro(404)
        return setup_get(h, "Chave de instalação incorreta ou vencida.", texto, 403)
    if h.f.get("senha", "") != h.f.get("senha2", ""):
        return setup_get(h, "As duas senhas não são iguais.", texto, 400)
    try:
        contas.criar_admin(b, texto, h.f.get("senha", ""), "setup (navegador)")
    except contas.ErroConta as x:
        return setup_get(h, str(x)[:1].upper() + str(x)[1:], texto, 400)
    setup.apagar(dados)
    u = contas.admin(b)
    auditoria.registrar(b, "setup", "ok", usuario=_conta_rotulo(u), ip=h.ip, id_req=h.id_req)
    if h.sessao:
        contas.encerrar(b, h.cookies.get(h.ck, ""))
    etapa = "cadastro2fa" if h.painel.cfg.exige_2fa else "ok"
    tok = contas.criar_sessao(b, u["id"], h.ip, h.headers.get("User-Agent", ""), etapa)
    h.cookie(h.ck, tok)
    h.cookie(h.ck_pre, "", 0)
    if etapa != "ok":
        return h.ir("/2fa/cadastro")
    contas.concluir_login(b, u, h.ip, u["login"])
    if implantar.sem_sistema(h):   # instalação nova: primeiro o HTTPS do painel (opcional), depois o primeiro sistema
        h._avisos[contas._h(tok)] = ("Administrador criado. Primeiro: o painel com HTTPS e domínio próprio (pode ficar para "
                                     "depois).", "", hora.agora())
        return h.ir("/implantar/acesso")
    h._avisos[contas._h(tok)] = ("Administrador criado. Configure o resto por aqui; recomendado: ligue a verificação "
                                 "em duas etapas em Minha conta.", "", hora.agora())
    h.ir("/")


def dois_fatores_get(h):
    h.html(paginas.segundo_fator(h.sessao["csrf"]))


def dois_fatores_post(h):
    b = h.painel.banco
    try:
        ok = contas.conferir_segundo_fator(b, h.painel.mestra, h.sessao["usuario_id"], h.f.get("codigo", ""), h.ip, h.interna)
    except contas.ErroConta as x:
        return h.html(paginas.segundo_fator(h.sessao["csrf"], str(x)), 429)
    if not ok:
        if contas.falha_na_sessao(b, h.cookies[h.ck]):   # erros demais nesta sessão: recomeça do login
            contas.encerrar(b, h.cookies[h.ck])
            h.cookie(h.ck, "", 0)
            return h.ir("/login")
        return h.html(paginas.segundo_fator(h.sessao["csrf"], contas.MSG_CODIGO), 401)
    novo = contas.trocar_token(b, h.cookies[h.ck], "ok")
    h.cookie(h.ck, novo)
    u = _usuario(h)
    contas.concluir_login(b, u, h.ip, u["login"])
    h.ir("/")


def _conta_rotulo(u):
    return u["login"] if u["login_tipo"] != "cpf" else identidade.mascarar("cpf", u["login"])


def _segredo_pendente(h):
    b = h.painel.banco
    s = b.um("SELECT totp_pendente FROM sessoes WHERE token_hash = ?", contas._h(h.cookies[h.ck]))
    if s and s["totp_pendente"]:
        return cifra.decifrar(h.painel.mestra, s["totp_pendente"]).decode()
    seg = totp.novo_segredo()
    b.exec("UPDATE sessoes SET totp_pendente = ? WHERE token_hash = ?", cifra.cifrar(h.painel.mestra, seg.encode()), contas._h(h.cookies[h.ck]))
    return seg


def cadastro_get(h, acao="/2fa/cadastro", pedir_senha=False, erro=""):
    u = _usuario(h)
    seg = _segredo_pendente(h)
    logado = h.sessao["etapa"] == "ok"   # pela Minha conta: com o menu e o "Cancelar"
    h.html(paginas.cadastro_2fa(h.sessao["csrf"], qr.svg(totp.uri(seg, _conta_rotulo(u))), seg, acao, pedir_senha, erro,
                                usuario=u if logado else None, volta="/conta"), 400 if erro else 200)


def _csrf_novo(h, token):
    """Depois de trocar o token da sessão, o CSRF também é outro: lê de novo."""
    s = contas.sessao(h.painel.banco, token, h.painel.cfg.inatividade)
    return s["csrf"] if s else ""


def cadastro_post(h):
    seg = _segredo_pendente(h)
    try:
        cods = contas.cadastrar_2fa(h.painel.banco, h.painel.mestra, h.sessao["usuario_id"], seg, h.f.get("codigo", ""), h.ip)
    except contas.ErroConta as x:
        return cadastro_get(h, erro=str(x))
    novo = contas.trocar_token(h.painel.banco, h.cookies[h.ck], "ok")
    h.cookie(h.ck, novo)
    u = _usuario(h)
    contas.concluir_login(h.painel.banco, u, h.ip, u["login"])
    h.html(paginas.codigos_recuperacao(cods))


def sair(h):
    contas.encerrar(h.painel.banco, h.cookies.get(h.ck, ""))
    h.audit("sair", "ok")
    h.cookie(h.ck, "", 0)
    h.ir("/login")


def tema(h):
    q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.path).query))
    v = q.get("v", "")
    volta = caminho_interno(q.get("volta", "/"))
    if v in paginas.TEMAS:
        h.cookie("tema", v, 31536000, preferencia=True)
    h.ir(volta)


ROTULO_ACAO = {
    "login": "Entrada no painel", "sair": "Saída do painel", "criar-admin": "Administrador criado",
    "redefinir-senha": "Senha redefinida (no servidor)", "redefinir-2fa": "2FA apagado (no servidor)",
    "desbloquear-login": "Esperas de login zeradas", "trocar-login": "Login trocado", "trocar-senha": "Senha trocada",
    "2fa-cadastrado": "2FA ligado", "codigo-recuperacao-usado": "Código de recuperação usado",
    "codigos-recuperacao-novos": "Novos códigos de recuperação", "confirmar-identidade": "Identidade confirmada",
    "encerrar-sessoes": "Outras sessões encerradas",
    "liberar": "Exceção criada", "bloquear": "Bloqueio", "remover": "Exceção removida", "desbloquear": "Desbloqueio",
    "falso-positivo-remover": "Falso positivo removido", "agente-novo": "Agente criado", "agente-revogar": "Agente revogado",
    "agente-desvincular": "Agente trocou de PC", "diagnostico": "Diagnóstico",
    "config-rascunho": "Configuração: rascunho salvo", "config-rascunho-descartado": "Configuração: rascunho descartado",
    "config-aplicar": "Configuração aplicada", "config-confirmar": "Configuração mantida", "config-reverter": "Configuração desfeita",
    "backups-guardar": "Backup guardado", "backups-restaurar": "Backup restaurado", "backups-exportar": "Pacote de migração baixado",
    "backups-importar": "Pacote de migração restaurado", "sistema-ajustar": "Sistema ajustado", "sistema-reverter": "Sistema voltou ao original",
}
_ROTULO_RESULTADO = {"ok": ("ok", "ok"), "falha": ("falhou", "perigo"), "negado": ("negado", "perigo"), "recusado": ("recusado", "perigo"),
                     "erro": ("erro", "perigo"), "confirmar": ("pediu confirmação", "aviso")}
_PAGINAS_CONFIG = {"/config/hosts": "Hosts", "/config/rede": "Rede e acesso", "/config/recursos": "Recursos",
                   "/config/pagina": "Página de bloqueio", "/clientes": "Clientes"}


def _alvo_auditoria(alvo):
    if not alvo or alvo == "-":
        return ""
    return f'<span class="sub">{e(_PAGINAS_CONFIG.get(alvo, alvo))}</span>'


def _resultado_auditoria(r):
    t, tipo = _ROTULO_RESULTADO.get(r, (r, "neutro"))
    return paginas.selo(t, tipo)


def _detalhe_auditoria(txt):
    """JSON dos detalhes -> texto curto; listas longas ficam recolhidas ("ver as N alterações")."""
    if not txt or txt == "{}":
        return '<span class="miudo">-</span>'
    try:
        d = json.loads(txt)
    except ValueError:
        return e(txt[:200])
    if not isinstance(d, dict):
        return e(str(d)[:200])
    partes, extra = [], ""
    for k in ("resumo", "motivo", "saida"):
        v = d.get(k)
        if v:
            v = re.sub(r"PENDENTE ([0-9]{14}) ([0-9]{9,12})",
                       lambda m: f"aguardando confirmação até {time.strftime('%H:%M', hora.local(int(m.group(2))))}", str(v)).strip()
            partes.append(e(v if len(v) <= 160 else v[:157] + "..."))
    alts = d.get("alteracoes")
    if isinstance(alts, list) and alts:
        itens = "".join(f"<li class='mono'>{e(x)}</li>" for x in alts[:80])
        extra = (f'<details class="recolhido"><summary>ver as {len(alts)} alteração(ões)</summary>'
                 f'<ul class="lista-chaves">{itens}</ul></details>')
    for k, v in d.items():
        if k not in ("resumo", "motivo", "saida", "alteracoes", "codigo"):
            partes.append(f'{e(k)}: {e(str(v)[:80])}')
    return "<br>".join(partes) + extra or '<span class="miudo">-</span>'


def auditoria_get(h):
    q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.path).query))
    acao = q.get("acao", "")[:40]
    sql, args = "SELECT * FROM auditoria", []
    if acao:
        sql += " WHERE acao = ?"
        args.append(acao)
    total = h.painel.banco.um(sql.replace("SELECT *", "SELECT COUNT(*) n", 1), *args)["n"]
    pag, _ = paginas.pagina_de(q, total)
    rs = h.painel.banco.todos(sql + f" ORDER BY id DESC LIMIT {paginas.POR_PAGINA} OFFSET {(pag - 1) * paginas.POR_PAGINA}", *args)
    acoes = [r["acao"] for r in h.painel.banco.todos("SELECT DISTINCT acao FROM auditoria ORDER BY acao")]
    linhas = [f"<tr><td class='data'>{paginas.data(r['quando'])}</td>"
              f"<td>{e(r['usuario'] or '-')}<span class='sub mono'>{e(r['ip'] or '')}</span></td>"
              f"<td><strong>{e(ROTULO_ACAO.get(r['acao'], r['acao']))}</strong>{_alvo_auditoria(r['alvo'])}</td>"
              f"<td>{_resultado_auditoria(r['resultado'])}</td>"
              f"<td class='texto'>{_detalhe_auditoria(r['detalhes'])}</td></tr>" for r in rs]
    ok, msg = auditoria.conferir(h.painel.banco)
    filtro = ('<form method="get" action="/auditoria" class="filtro">'
              + paginas.escolha("acao", "Ação", [("", "todas")] + sorted(((x, ROTULO_ACAO.get(x, x)) for x in acoes), key=lambda t: t[1]), acao)
              + '<button type="submit" class="secundario">Filtrar</button></form>')
    corpo = (f'<div class="msg {"msg-ok" if ok else "msg-erro"}">{paginas.icone("ok" if ok else "alerta")}<p>{e(msg)}</p></div>'
             + paginas.cartao("Registros do painel", filtro + paginas.tabela(
                 ["Quando", "Quem", "Ação", "Resultado", "Detalhe"], linhas, "Nenhum registro.")
                 + paginas.paginacao("/auditoria", pag, total, acao=acao),
                 descricao="Tudo o que foi feito pelo painel: entradas, bloqueios, exceções, agentes. Só inserção, encadeado por hash."))
    h.html(paginas.layout("Auditoria", corpo, _usuario(h), h.sessao["csrf"], ativo="/auditoria",
                          subtitulo="Quem fez o quê no painel, e quando", volta=h.path))


def conta_get(h, aviso="", erro=""):
    b = h.painel.banco
    u = _usuario(h)
    cs = h.sessao["csrf"]
    tem2 = bool(u["totp_segredo_cifrado"])
    restam = b.um("SELECT COUNT(*) n FROM codigos_recuperacao WHERE usuario_id = ? AND usado_em IS NULL", u["id"])["n"]
    cod2 = paginas.campo("codigo", "Código do autenticador", extra="inputmode=numeric autocomplete=one-time-code maxlength=20") if tem2 else ""
    sen = paginas.campo("senha", "Senha atual", "password", extra="autocomplete=current-password required")
    ss = b.todos("SELECT * FROM sessoes WHERE usuario_id = ? AND etapa = 'ok' ORDER BY ultima_atividade DESC", u["id"])
    atual = contas._h(h.cookies[h.ck])
    lin = [f"<tr><td class='mono'>{e(s['ip'])}</td><td class='data'>{paginas.data(s['criada_em'])}</td>"
           f"<td class='data'>{paginas.data(s['ultima_atividade'])}</td>"
           f"<td>{paginas.selo('esta sessão', 'ok') if s['token_hash'] == atual else ''}</td></tr>" for s in ss]
    if tem2:
        tipo = "perigo" if restam == 0 else "aviso" if restam <= 3 else "ok"
        bloco2 = (f'<p>{paginas.selo("Ligada", "ok")} Para entrar: senha + código do aplicativo.</p>'
                  f'<p><strong>Códigos reserva:</strong> {paginas.selo(f"{restam} de 10 restantes", tipo)}</p>'
                  '<p class="miudo">Cada código reserva entra uma vez no lugar do celular. '
                  + ('<strong>Restam poucos: gere novos.</strong> ' if restam <= 3 else '')
                  + 'Gerar novos invalida os antigos.</p>'
                  + paginas.form("/conta/recuperacao", cs, sen + cod2, "Gerar novos códigos reserva",
                                 confirmar="Os códigos reserva antigos deixam de valer. Continuar?", botao_classe="azul")
                  + '<p class="miudo">Desligar a verificação: só no servidor, <code>acesso-restrito painel redefinir-2fa</code>.</p>')
    else:
        bloco2 = (f'<p>{paginas.selo("Desligada", "aviso")}</p><p>Com ela, além da senha, é pedido o código do celular; e só com ela '
                  'dá para entrar de fora da rede interna. Você também recebe códigos reserva para entrar sem o celular.</p>'
                  '<p><a class="botao azul" href="/conta/2fa">Ligar a verificação em duas etapas</a></p>')
    rot = identidade.mascarar(u["login_tipo"], u["login"]) if u["login_tipo"] != "nome" else u["login"]
    corpo = (f'<div class="grade">'
             f'<section class="cartao"><h2>Login</h2><p>Atual: <strong>{e(rot)}</strong></p>'
             + paginas.form("/conta/login", cs, paginas.campo("novo", "Novo login (nome, CPF ou e-mail)", extra="required maxlength=254") + sen + cod2,
                            "Trocar o login") +
             f'</section><section class="cartao"><h2>Senha</h2>'
             + paginas.form("/conta/senha", cs, sen + paginas.campo("nova", "Nova senha (mínimo 12 caracteres)", "password", extra="autocomplete=new-password required minlength=12")
                            + paginas.campo("nova2", "Repita a nova senha", "password", extra="autocomplete=new-password required minlength=12") + cod2,
                            "Trocar a senha") +
             f'</section><section class="cartao"><h2>Verificação em duas etapas</h2>{bloco2}</section></div>'
             f'<section class="cartao"><h2>Sessões abertas</h2>{paginas.tabela(["IP", "Desde", "Última atividade", ""], lin)}'
             + paginas.form("/conta/sessoes", cs, "", "Encerrar as outras sessões", botao_classe="perigo-leve") + '</section>')
    h.html(paginas.layout("Minha conta", corpo, u, cs, aviso=aviso, erro=erro, ativo="/conta", volta=h.path), 400 if erro else 200)


def _senha_confere(h, u):
    """Senha atual, com o mesmo limite de tentativas do login (cookie roubado não testa senhas
    à vontade). Devolve o erro ou ""."""
    from . import senhas
    b = h.painel.banco
    resta = contas.reservar(b, u["login"], h.ip, h.interna)
    erro = ""
    if resta:
        erro = f"muitas tentativas erradas; tente de novo em {contas._minutos(resta)} min"
    elif not senhas.conferir(h.f.get("senha", ""), u["senha_hash"]):
        h.audit("confirmar-identidade", "falha", detalhes={"motivo": "senha"})
        erro = "a senha atual não confere"
    if erro:
        if contas.falha_na_sessao(b, h.cookies[h.ck]):   # 5 erros na mesma sessão: ela cai
            contas.encerrar(b, h.cookies[h.ck])
        return erro
    contas._acertou(b, u["login"], h.ip)
    return ""


def trocar_senha_get(h, erro=""):
    u = _usuario(h)
    if not u["trocar_senha"]:
        return h.ir("/")
    cs = h.sessao["csrf"]
    corpo = (f'<form method="post" action="/trocar-senha" class="cartao estreito">'
             f'<input type="hidden" name="csrf" value="{cs}">'
             '<p>Você entrou com a <strong>senha provisória</strong> criada na instalação. Defina agora a sua senha: '
             'a provisória deixa de valer.</p>'
             + paginas.campo("nova", "Senha nova (mínimo 12 caracteres)", "password", extra="autocomplete=new-password required minlength=12 autofocus")
             + paginas.campo("nova2", "Repita a senha nova", "password", extra="autocomplete=new-password required minlength=12")
             + '<p class="miudo">Use uma frase ou várias palavras (ex.: três palavras e um número). Depois, ligue a '
               'verificação em duas etapas em Minha conta.</p>'
             '<button type="submit" class="largo azul">Definir a senha</button></form>')
    h.html(paginas.layout("Defina a sua senha", corpo, u, cs, erro=erro, subtitulo="Primeiro acesso ao painel",
                          volta="/trocar-senha"), 400 if erro else 200)


def trocar_senha_post(h):
    u = _usuario(h)
    if not u["trocar_senha"]:
        return h.ir("/")
    if h.f.get("nova", "") != h.f.get("nova2", ""):
        return trocar_senha_get(h, "as duas senhas não são iguais")
    try:
        contas.definir_senha_provisoria(h.painel.banco, u["id"], h.f.get("nova", ""), u["login"], h.ip, h.cookies[h.ck])
    except contas.ErroConta as x:
        return trocar_senha_get(h, str(x))
    h.avisar(aviso="Senha definida. Recomendado agora: ligue a verificação em duas etapas em Minha conta "
                   "(é ela que permite entrar de fora da rede interna).")
    h.ir("/")


def _confirma_identidade(h, u):
    """Ações graves: senha atual e, com 2FA, o código. Devolve o erro ou ""."""
    err = _senha_confere(h, u)
    if err:
        return err
    if u["totp_segredo_cifrado"]:
        try:
            if not contas.conferir_segundo_fator(h.painel.banco, h.painel.mestra, u["id"], h.f.get("codigo", ""), h.ip, h.interna):
                return "código do autenticador inválido"
        except contas.ErroConta as x:
            return str(x)
    return ""


def conta_login(h):
    u = _usuario(h)
    err = _confirma_identidade(h, u)
    if err:
        return conta_get(h, erro=err)
    try:
        novo = contas.trocar_login(h.painel.banco, u["id"], h.f.get("novo", ""), u["login"], h.ip)
    except contas.ErroConta as x:
        return conta_get(h, erro=str(x))
    contas.encerrar_outras(h.painel.banco, u["id"], h.cookies[h.ck])
    conta_get(h, aviso=f"Login trocado para {novo}. As outras sessões foram encerradas.")


def conta_senha(h):
    u = _usuario(h)
    if h.f.get("nova", "") != h.f.get("nova2", ""):
        return conta_get(h, erro="as duas senhas novas não são iguais")
    err = _confirma_identidade(h, u)
    if err:
        return conta_get(h, erro=err)
    try:
        contas.trocar_senha(h.painel.banco, u["id"], h.f.get("senha", ""), h.f.get("nova", ""), u["login"], h.ip, h.cookies[h.ck])
    except contas.ErroConta as x:
        return conta_get(h, erro=str(x))
    conta_get(h, aviso="Senha trocada. As outras sessões foram encerradas.")


def conta_sessoes(h):
    n = contas.encerrar_outras(h.painel.banco, h.sessao["usuario_id"], h.cookies[h.ck])
    h.audit("encerrar-sessoes", "ok", detalhes={"encerradas": n})
    conta_get(h, aviso=f"{n} outra(s) sessão(ões) encerrada(s).")


def conta_2fa_get(h):
    u = _usuario(h)
    if u["totp_segredo_cifrado"]:
        return h.ir("/conta")
    cadastro_get(h, "/conta/2fa", pedir_senha=True)


def conta_2fa_post(h):
    u = _usuario(h)
    if u["totp_segredo_cifrado"]:
        return h.ir("/conta")
    err = _senha_confere(h, u)
    if err:
        return cadastro_get(h, "/conta/2fa", True, err) if contas.sessao(h.painel.banco, h.cookies[h.ck], h.painel.cfg.inatividade) else h.ir("/login")
    seg = _segredo_pendente(h)
    try:
        cods = contas.cadastrar_2fa(h.painel.banco, h.painel.mestra, u["id"], seg, h.f.get("codigo", ""), h.ip)
    except contas.ErroConta as x:
        return cadastro_get(h, "/conta/2fa", True, str(x))
    novo = contas.trocar_token(h.painel.banco, h.cookies[h.ck], "ok")
    contas.encerrar_outras(h.painel.banco, u["id"], novo)   # as sessões abertas sem 2FA caem
    h.cookie(h.ck, novo)
    h.html(paginas.codigos_recuperacao(cods, "/conta", u, _csrf_novo(h, novo)))


def conta_recuperacao(h):
    u = _usuario(h)
    err = _confirma_identidade(h, u)
    if err:
        return conta_get(h, erro=err)
    cods = totp.novos_codigos_recuperacao()
    b = h.painel.banco
    with b.trava_escrita:   # tudo ou nada: a conta nunca fica sem códigos no meio do caminho
        c = b.con()
        c.execute("BEGIN IMMEDIATE")
        try:
            c.execute("DELETE FROM codigos_recuperacao WHERE usuario_id = ?", (u["id"],))
            c.executemany("INSERT INTO codigos_recuperacao(usuario_id, hash) VALUES (?, ?)",
                          [(u["id"], totp.hash_recuperacao(x, h.painel.mestra)) for x in cods])
            c.execute("COMMIT")
        except Exception:
            c.execute("ROLLBACK")
            raise
    h.audit("codigos-recuperacao-novos", "ok")
    h.html(paginas.codigos_recuperacao(cods, "/conta", u, h.sessao["csrf"],
                                       aviso="Novos códigos reserva gerados: os antigos deixaram de valer."))


ROTAS_ARQUIVO = {"/backups/importar"}   # únicas rotas que recebem arquivo (multipart)
ARQUIVO_MAX = 70 * 1024 * 1024

ROTAS = {
    ("GET", "/trocar-senha"): (trocar_senha_get, "ok"),
    ("POST", "/trocar-senha"): (trocar_senha_post, "ok"),
    ("GET", "/setup"): (setup_get, None),
    ("POST", "/setup"): (setup_post, None),
    ("GET", "/login"): (login_get, None),
    ("POST", "/login"): (login_post, None),
    ("GET", "/2fa"): (dois_fatores_get, "2fa"),
    ("POST", "/2fa"): (dois_fatores_post, "2fa"),
    ("GET", "/2fa/cadastro"): (lambda h: cadastro_get(h), "cadastro2fa"),
    ("POST", "/2fa/cadastro"): (cadastro_post, "cadastro2fa"),
    ("POST", "/sair"): (sair, None),
    ("GET", "/tema"): (tema, None),
    ("GET", "/auditoria"): (auditoria_get, "ok"),
    ("GET", "/conta"): (lambda h: conta_get(h), "ok"),
    ("POST", "/conta/login"): (conta_login, "ok"),
    ("POST", "/conta/senha"): (conta_senha, "ok"),
    ("POST", "/conta/sessoes"): (conta_sessoes, "ok"),
    ("GET", "/conta/2fa"): (conta_2fa_get, "ok"),
    ("POST", "/conta/2fa"): (conta_2fa_post, "ok"),
    ("POST", "/conta/recuperacao"): (conta_recuperacao, "ok"),
}
ROTAS.update(telas.ROTAS)
ROTAS.update(telas_config.ROTAS)
ROTAS.update(implantar.ROTAS)
ROTAS.update(telas_backups.ROTAS)


def servir(cfg=None, pronto=None):
    cfg = cfg or Config()
    p = Painel(cfg)
    Handler.painel = p

    class Servidor(ThreadingHTTPServer):
        daemon_threads = True
        request_queue_size = 64

    if cfg.hora_oficial:
        hora.iniciar()   # hora oficial de Brasília (internet), em segundo plano
    srv = Servidor((cfg.escutar, cfg.porta), Handler)
    print(f"painel em http://{cfg.escutar}:{cfg.porta} (dados em {cfg.dados})", flush=True)
    if pronto:
        pronto(srv)
    try:
        srv.serve_forever()
    finally:
        srv.server_close()
    return srv
