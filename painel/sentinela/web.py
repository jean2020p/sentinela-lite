"""Servidor HTTP do painel. Escuta SÓ em 127.0.0.1; de fora, chega-se pelo nginx (domínio
próprio, HTTPS, limite de taxa no /login), que repassa X-Real-IP e X-AR-Interna (1 quando
a origem é da rede interna/gestão). Acesso direto em 127.0.0.1 (o assistente aberto pelo
instalador no próprio servidor) conta como interno.

Proteções em toda resposta: CSP estrita sem 'unsafe-inline', nosniff, sem referrer, sem
cache, sem moldura (frame). Todo POST confere a origem (Origin/Referer) e o token CSRF da
sessão (no login, um token "pre" de cookie + formulário). Cookie __Host-, Secure,
HttpOnly, SameSite=Strict."""
import hmac
import json
import http.cookies
import ipaddress
import os
import re
import sys
import time
import traceback
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import auditoria, cifra, contas, executor, identidade, origem, paginas, qr, servidor, telas, telas_config, totp
from .banco import Banco
from .paginas import e

COOKIE = "__Host-sentinela"
COOKIE_PRE = "__Host-sentinela-pre"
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


class Painel:
    def __init__(self, cfg):
        self.cfg = cfg
        os.makedirs(cfg.dados, exist_ok=True)
        self.banco = Banco(os.path.join(cfg.dados, "painel.db"))
        self.mestra = cifra.carregar_chave(os.path.join(cfg.dados, "chave-2fa"))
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


def _ip_valido(t):
    try:
        return ipaddress.ip_address(t).compressed
    except ValueError:
        return ""


class Handler(BaseHTTPRequestHandler):
    server_version = "sentinela"
    sys_version = ""
    protocol_version = "HTTP/1.1"
    painel: Painel = None
    _avisos = {}   # mensagem depois de uma ação (POST -> redireciona -> GET mostra), por sessão

    def log_message(self, *a):   # o nginx registra os acessos; erros vão para a auditoria/stderr
        pass

    # ------------------------------------------------------------ requisição
    def _preparar(self):
        self.id_req = os.urandom(8).hex()
        self.novos_cookies = []
        par = self.client_address[0]
        xr = _ip_valido(self.headers.get("X-Real-IP", "").strip())
        if xr and par.startswith("127."):
            self.ip = xr
            self.interna = self.headers.get("X-AR-Interna", "") == "1"
            self.proto = "https"
        else:   # acesso direto no próprio servidor (assistente, túnel SSH)
            self.ip = par
            self.interna = par.startswith("127.") or par == "::1"
            self.proto = "http"
        self.cookies = {}
        try:
            c = http.cookies.SimpleCookie()
            c.load(self.headers.get("Cookie", ""))
            self.cookies = {k: v.value for k, v in c.items()}
        except http.cookies.CookieError:
            pass
        self.caminho = urllib.parse.urlsplit(self.path).path

    def _form(self):
        try:
            n = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            n = -1
        if n < 0 or n > 65536:
            raise ValueError("corpo grande demais")
        bruto = self.rfile.read(n).decode("utf-8", "replace") if n else ""
        if "application/x-www-form-urlencoded" not in self.headers.get("Content-Type", ""):
            raise ValueError("tipo de conteúdo inesperado")
        q = urllib.parse.parse_qs(bruto, keep_blank_values=True, max_num_fields=40)
        return {k: v[0] for k, v in q.items()}

    def _origem_ok(self):
        """POST só do próprio painel: Origin (ou Referer) igual ao endereço do painel."""
        host = self.headers.get("Host", "")
        esperado = f"{self.proto}://{host}"
        o = self.headers.get("Origin")
        if o is not None:
            return hmac.compare_digest(o, esperado)
        r = self.headers.get("Referer", "")
        return bool(r) and (r == esperado or r.startswith(esperado + "/"))

    # ------------------------------------------------------------ resposta
    def _cabecalhos(self, cod, tipo, tamanho, extra=None):
        self.send_response(cod)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(tamanho))
        self.send_header("Content-Security-Policy", CSP)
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
            self._avisos[self.sessao["token_hash"]] = (aviso, erro, time.time())

    def pegar_aviso(self):
        a = self._avisos.pop(self.sessao["token_hash"], None) if self.sessao else None
        if len(self._avisos) > 200:   # sessões que nunca voltaram
            for k in [k for k, v in list(self._avisos.items()) if time.time() - v[2] > 600]:
                self._avisos.pop(k, None)
        return (a[0], a[1]) if a else ("", "")

    def html(self, corpo, cod=200):
        tema = self.cookies.get("tema", "")
        if tema in paginas.TEMAS and tema != "auto":
            corpo = corpo.replace('<html lang="pt-BR" data-tema="auto">', f'<html lang="pt-BR" data-tema="{tema}">', 1)
        b = corpo.encode("utf-8")
        self._cabecalhos(cod, "text/html; charset=utf-8", len(b))
        if self.command != "HEAD":
            self.wfile.write(b)

    def ir(self, destino):
        self._cabecalhos(303, "text/plain; charset=utf-8", 0, {"Location": destino})

    def erro(self, cod):
        self.html(paginas.pagina_erro(cod, self.id_req), cod)

    def cookie(self, nome, valor, max_age=None, preferencia=False):
        a = f"{nome}={valor}; Path=/; Secure; HttpOnly; SameSite=Strict"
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
            if self.caminho.startswith("/estatico/") and metodo == "GET":
                return self._estatico()
            self.sessao = contas.sessao(self.painel.banco, self.cookies.get(COOKIE, ""), self.painel.cfg.inatividade)
            if metodo == "POST":
                if not self._origem_ok():
                    return self.erro(403)
                try:
                    self.f = self._form()
                except ValueError:
                    return self.erro(400)
                if self.caminho != "/login":
                    if not self.sessao or not hmac.compare_digest(self.f.get("csrf", ""), self.sessao["csrf"]):
                        return self.erro(403)
            rota = ROTAS.get((metodo, self.caminho))
            if not rota:
                return self.erro(404)
            etapa_exigida = rota[1]
            if etapa_exigida == "ok" and (not self.sessao or self.sessao["etapa"] != "ok"):
                return self.ir("/login")
            if etapa_exigida in ("2fa", "cadastro2fa") and (not self.sessao or self.sessao["etapa"] != etapa_exigida):
                return self.ir("/login")
            rota[0](self)
        except Exception:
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
        b = open(arq, "rb").read()
        tipo = "text/css; charset=utf-8" if nome.endswith(".css") else "text/javascript; charset=utf-8"
        self._cabecalhos(200, tipo, len(b))
        if self.command != "HEAD":
            self.wfile.write(b)


# ============================================================ rotas
def _usuario(h):
    return h.painel.banco.um("SELECT * FROM usuarios WHERE id = ?", h.sessao["usuario_id"])


def login_get(h):
    if h.sessao and h.sessao["etapa"] == "ok":
        return h.ir("/")
    pre = os.urandom(24).hex()
    h.cookie(COOKIE_PRE, pre, 600)
    h.html(paginas.login(pre))


def login_post(h):
    pre_c, pre_f = h.cookies.get(COOKIE_PRE, ""), h.f.get("pre", "")
    if not pre_c or not hmac.compare_digest(pre_c, pre_f):
        return h.erro(403)
    b = h.painel.banco
    if not contas.admin(b):
        return h.html(paginas.login(pre_c, "O painel ainda não tem administrador. No servidor: acesso-restrito painel criar-admin"), 403)
    texto = h.f.get("login", "")
    try:
        etapa, alvo = contas.entrar(b, texto, h.f.get("senha", ""), h.ip, h.interna, h.painel.cfg.exige_2fa)
    except contas.ErroConta as x:
        return h.html(paginas.login(pre_c, str(x), texto), 401)
    if h.sessao:
        contas.encerrar(b, h.cookies.get(COOKIE, ""))
    tok = contas.criar_sessao(b, alvo["id"], h.ip, h.headers.get("User-Agent", ""), etapa)
    h.cookie(COOKIE, tok)
    h.cookie(COOKIE_PRE, "", 0)
    if etapa == "ok":
        contas.concluir_login(b, alvo, h.ip, alvo["login"])
        return h.ir("/")
    h.ir("/2fa" if etapa == "2fa" else "/2fa/cadastro")


def dois_fatores_get(h):
    h.html(paginas.segundo_fator(h.sessao["csrf"]))


def dois_fatores_post(h):
    b = h.painel.banco
    try:
        ok = contas.conferir_segundo_fator(b, h.painel.mestra, h.sessao["usuario_id"], h.f.get("codigo", ""), h.ip)
    except contas.ErroConta as x:
        return h.html(paginas.segundo_fator(h.sessao["csrf"], str(x)), 429)
    if not ok:
        return h.html(paginas.segundo_fator(h.sessao["csrf"], contas.MSG_GENERICA), 401)
    novo = contas.trocar_token(b, h.cookies[COOKIE], "ok")
    h.cookie(COOKIE, novo)
    u = _usuario(h)
    contas.concluir_login(b, u, h.ip, u["login"])
    h.ir("/")


def _conta_rotulo(u):
    return u["login"] if u["login_tipo"] != "cpf" else identidade.mascarar("cpf", u["login"])


def _segredo_pendente(h):
    b = h.painel.banco
    s = b.um("SELECT totp_pendente FROM sessoes WHERE token_hash = ?", contas._h(h.cookies[COOKIE]))
    if s and s["totp_pendente"]:
        return cifra.decifrar(h.painel.mestra, s["totp_pendente"]).decode()
    seg = totp.novo_segredo()
    b.exec("UPDATE sessoes SET totp_pendente = ? WHERE token_hash = ?", cifra.cifrar(h.painel.mestra, seg.encode()), contas._h(h.cookies[COOKIE]))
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
    novo = contas.trocar_token(h.painel.banco, h.cookies[COOKIE], "ok")
    h.cookie(COOKIE, novo)
    u = _usuario(h)
    contas.concluir_login(h.painel.banco, u, h.ip, u["login"])
    h.html(paginas.codigos_recuperacao(cods))


def sair(h):
    contas.encerrar(h.painel.banco, h.cookies.get(COOKIE, ""))
    h.audit("sair", "ok")
    h.cookie(COOKIE, "", 0)
    h.ir("/login")


def tema(h):
    q = dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.path).query))
    v = q.get("v", "")
    volta = q.get("volta", "/")
    if not volta.startswith("/") or volta.startswith("//") or "\\" in volta or len(volta) > 300:
        volta = "/"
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
                       lambda m: f"aguardando confirmação até {time.strftime('%H:%M', time.localtime(int(m.group(2))))}", str(v)).strip()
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
    atual = contas._h(h.cookies[COOKIE])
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


def _confirma_identidade(h, u):
    """Ações graves: senha atual e, com 2FA, o código. Devolve o erro ou ""."""
    from . import senhas
    if not senhas.conferir(h.f.get("senha", ""), u["senha_hash"]):
        h.audit("confirmar-identidade", "falha", detalhes={"motivo": "senha"})
        return "a senha atual não confere"
    if u["totp_segredo_cifrado"]:
        try:
            if not contas.conferir_segundo_fator(h.painel.banco, h.painel.mestra, u["id"], h.f.get("codigo", ""), h.ip):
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
    conta_get(h, aviso=f"Login trocado para {novo}.")


def conta_senha(h):
    u = _usuario(h)
    if h.f.get("nova", "") != h.f.get("nova2", ""):
        return conta_get(h, erro="as duas senhas novas não são iguais")
    err = _confirma_identidade(h, u)
    if err:
        return conta_get(h, erro=err)
    try:
        contas.trocar_senha(h.painel.banco, u["id"], h.f.get("senha", ""), h.f.get("nova", ""), u["login"], h.ip, h.cookies[COOKIE])
    except contas.ErroConta as x:
        return conta_get(h, erro=str(x))
    conta_get(h, aviso="Senha trocada. As outras sessões foram encerradas.")


def conta_sessoes(h):
    n = contas.encerrar_outras(h.painel.banco, h.sessao["usuario_id"], h.cookies[COOKIE])
    h.audit("encerrar-sessoes", "ok", detalhes={"encerradas": n})
    conta_get(h, aviso=f"{n} outra(s) sessão(ões) encerrada(s).")


def conta_2fa_get(h):
    u = _usuario(h)
    if u["totp_segredo_cifrado"]:
        return h.ir("/conta")
    cadastro_get(h, "/conta/2fa", pedir_senha=True)


def conta_2fa_post(h):
    from . import senhas
    u = _usuario(h)
    if u["totp_segredo_cifrado"]:
        return h.ir("/conta")
    if not senhas.conferir(h.f.get("senha", ""), u["senha_hash"]):
        return cadastro_get(h, "/conta/2fa", True, "a senha atual não confere")
    seg = _segredo_pendente(h)
    try:
        cods = contas.cadastrar_2fa(h.painel.banco, h.painel.mestra, u["id"], seg, h.f.get("codigo", ""), h.ip)
    except contas.ErroConta as x:
        return cadastro_get(h, "/conta/2fa", True, str(x))
    novo = contas.trocar_token(h.painel.banco, h.cookies[COOKIE], "ok")
    h.cookie(COOKIE, novo)
    h.html(paginas.codigos_recuperacao(cods, "/conta", u, _csrf_novo(h, novo)))


def conta_recuperacao(h):
    u = _usuario(h)
    err = _confirma_identidade(h, u)
    if err:
        return conta_get(h, erro=err)
    cods = totp.novos_codigos_recuperacao()
    b = h.painel.banco
    b.exec("DELETE FROM codigos_recuperacao WHERE usuario_id = ?", u["id"])
    for c in cods:
        b.exec("INSERT INTO codigos_recuperacao(usuario_id, hash) VALUES (?, ?)", u["id"], totp.hash_recuperacao(c))
    h.audit("codigos-recuperacao-novos", "ok")
    h.html(paginas.codigos_recuperacao(cods, "/conta", u, h.sessao["csrf"],
                                       aviso="Novos códigos reserva gerados: os antigos deixaram de valer."))


ROTAS = {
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


def servir(cfg=None, pronto=None):
    cfg = cfg or Config()
    p = Painel(cfg)
    Handler.painel = p

    class Servidor(ThreadingHTTPServer):
        daemon_threads = True
        request_queue_size = 64

    srv = Servidor((cfg.escutar, cfg.porta), Handler)
    print(f"painel em http://{cfg.escutar}:{cfg.porta} (dados em {cfg.dados})", flush=True)
    if pronto:
        pronto(srv)
    try:
        srv.serve_forever()
    finally:
        srv.server_close()
    return srv
