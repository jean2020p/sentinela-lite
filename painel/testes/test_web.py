"""Testes do servidor do painel (HTTP de verdade, numa porta livre)."""
import http.client
import os
import re
import sys
import tempfile
import threading
import unittest
import urllib.parse

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import contas, totp, web  # noqa: E402

SENHA = "cavalo-bateria-grampo-9"


class Cliente:
    """Navegador mínimo: guarda cookies, manda Origin certo, segue nada sozinho."""

    def __init__(self, porta, fora=None):
        self.porta, self.cookies, self.fora = porta, {}, fora

    def req(self, metodo, caminho, dados=None, origem="auto", cab=None):
        c = http.client.HTTPConnection("127.0.0.1", self.porta, timeout=20)
        h = {"Host": f"127.0.0.1:{self.porta}"}
        if self.fora:   # simula o nginx: pedido de fora da rede interna
            h.update({"X-Real-IP": self.fora, "X-AR-Interna": "0", "Host": "painel.exemplo",
                      "X-AR-Proxy": web.Handler.painel.segredo_proxy})
        if self.cookies:
            h["Cookie"] = "; ".join(f"{k}={v}" for k, v in self.cookies.items())
        corpo = None
        if dados is not None:
            corpo = urllib.parse.urlencode(dados)
            h["Content-Type"] = "application/x-www-form-urlencoded"
            if origem == "auto":
                h["Origin"] = ("https://painel.exemplo" if self.fora else f"http://127.0.0.1:{self.porta}")
            elif origem:
                h["Origin"] = origem
        h.update(cab or {})
        c.request(metodo, caminho, body=corpo, headers=h)
        r = c.getresponse()
        texto = r.read().decode("utf-8", "replace")
        for v in r.headers.get_all("Set-Cookie") or []:
            nome, valor = v.split(";", 1)[0].split("=", 1)
            if "Max-Age=0" in v:
                self.cookies.pop(nome, None)
            else:
                self.cookies[nome] = valor
        r.texto = texto
        c.close()
        return r

    def csrf(self, html):
        m = re.search(r'name="csrf" value="([0-9a-f]+)"', html)
        return m.group(1) if m else ""

    def entrar(self, login="admin", senha=SENHA):
        r = self.req("GET", "/login")
        pre = re.search(r'name="pre" value="([0-9a-f]+)"', r.texto).group(1)
        return self.req("POST", "/login", {"pre": pre, "login": login, "senha": senha})


class Web(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        cfg = web.Config({"PAINEL_DADOS": cls.dir.name, "PAINEL_PORTA": "0"})
        pronto = threading.Event()

        def guardar(srv):
            cls.srv = srv
            pronto.set()
        threading.Thread(target=web.servir, args=(cfg, guardar), daemon=True).start()
        pronto.wait(10)
        cls.porta = cls.srv.server_address[1]
        cls.b = web.Handler.painel.banco
        contas.criar_admin(cls.b, "admin", SENHA, "teste")

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.dir.cleanup()

    def setUp(self):
        contas.desbloquear(self.b, "teste")

    def test_cabecalhos_de_seguranca(self):
        r = Cliente(self.porta).req("GET", "/login")
        self.assertEqual(r.status, 200)
        csp = r.headers["Content-Security-Policy"]
        self.assertIn("script-src 'self'", csp)
        self.assertNotIn("unsafe-inline", csp)
        self.assertIn("frame-ancestors 'none'", csp)
        self.assertEqual(r.headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(r.headers["Cache-Control"], "no-store")
        self.assertEqual(r.headers["Referrer-Policy"], "same-origin")
        self.assertNotRegex(r.texto, r"<script(?![^>]*\bsrc=)")      # nenhum script inline
        self.assertNotRegex(r.texto, r"\son[a-z]+=")                 # nenhum atributo de evento

    def test_login_e_cookie(self):
        cl = Cliente(self.porta)
        r = cl.entrar()
        self.assertEqual((r.status, r.headers["Location"]), (303, "/"))
        sc = [v for v in r.headers.get_all("Set-Cookie") if v.startswith("__Host-sentinela=")][0]
        for atributo in ("Secure", "HttpOnly", "SameSite=Strict", "Path=/"):
            self.assertIn(atributo, sc)
        self.assertNotIn("Domain", sc)
        self.assertEqual(cl.req("GET", "/").status, 200)
        # sair encerra no servidor: o cookie antigo não volta a valer
        velho = dict(cl.cookies)
        r = cl.req("POST", "/sair", {"csrf": cl.csrf(cl.req("GET", "/").texto)})
        self.assertEqual(r.status, 303)
        cl.cookies = velho
        self.assertEqual(cl.req("GET", "/").headers["Location"], "/login")

    def test_sem_sessao_vai_para_login(self):
        r = Cliente(self.porta).req("GET", "/auditoria")
        self.assertEqual((r.status, r.headers["Location"]), (303, "/login"))

    def test_csrf_e_origem(self):
        cl = Cliente(self.porta)
        cl.entrar()
        cs = cl.csrf(cl.req("GET", "/conta").texto)
        self.assertEqual(cl.req("POST", "/conta/sessoes", {"csrf": "0" * 64}).status, 403)             # token errado
        self.assertEqual(cl.req("POST", "/conta/sessoes", {}).status, 403)                             # sem token
        self.assertEqual(cl.req("POST", "/conta/sessoes", {"csrf": cs}, origem="https://mal.exemplo").status, 403)
        self.assertEqual(cl.req("POST", "/conta/sessoes", {"csrf": cs}, origem=None).status, 403)      # sem Origin/Referer
        self.assertEqual(cl.req("POST", "/conta/sessoes", {"csrf": cs}).status, 200)

    def test_login_sem_pre_token(self):
        cl = Cliente(self.porta)
        r = cl.req("POST", "/login", {"login": "admin", "senha": SENHA})
        self.assertEqual(r.status, 403)

    def test_xss_escapado(self):
        cl = Cliente(self.porta)
        r = cl.entrar('"><script>alert(1)</script>', "x" * 12)
        self.assertEqual(r.status, 401)
        self.assertNotIn("<script>alert(1)", r.texto)
        self.assertIn("&lt;script&gt;", r.texto)

    def test_erro_generico_sem_detalhe(self):
        r = Cliente(self.porta).req("GET", "/nao-existe")
        self.assertEqual(r.status, 404)
        self.assertIn("ID de rastreio", r.texto)
        self.assertNotIn("Traceback", r.texto)

    def test_estatico_sem_atravessar_pasta(self):
        cl = Cliente(self.porta)
        self.assertEqual(cl.req("GET", "/estatico/painel.css").status, 200)
        self.assertEqual(cl.req("GET", "/estatico/../web.py").status, 404)
        self.assertEqual(cl.req("GET", "/estatico/%2e%2e/web.py").status, 404)

    def test_de_fora_sem_2fa_recusado(self):
        r = Cliente(self.porta, fora="203.0.113.50").entrar()
        self.assertEqual(r.status, 401)
        self.assertIn("duas etapas", r.texto)

    def test_ligar_2fa_e_entrar_de_fora(self):
        cl = Cliente(self.porta)
        cl.entrar()
        r = cl.req("GET", "/conta/2fa")
        self.assertIn("<svg", r.texto)
        self.assertIn('aria-label="Menu principal"', r.texto)          # cadastro pela conta: com o menu
        self.assertIn("Cancelar e voltar", r.texto)
        seg = re.search(r'id="chave-2fa">([A-Z2-7 ]+)<', r.texto).group(1).replace(" ", "")
        cs = cl.csrf(r.texto)
        r = cl.req("POST", "/conta/2fa", {"csrf": cs, "senha": "errada-errada-1", "codigo": totp.codigo(seg, totp.passo_atual())})
        self.assertIn("senha atual", r.texto)
        r = cl.req("POST", "/conta/2fa", {"csrf": cs, "senha": SENHA, "codigo": totp.codigo(seg, totp.passo_atual())})
        self.assertIn("Códigos reserva", r.texto)
        self.assertIn("Baixar (.txt)", r.texto)
        self.assertIn('aria-label="Menu principal"', r.texto)   # com o menu: dá para voltar
        rec = re.findall(r"<li><code>([a-z0-9-]+)</code></li>", r.texto)
        self.assertEqual(len(rec), 10)
        # agora de fora: senha -> pede o código; código errado não entra; recuperação entra
        fora = Cliente(self.porta, fora="203.0.113.51")
        r = fora.entrar()
        self.assertEqual(r.headers["Location"], "/2fa")
        cs2 = fora.csrf(fora.req("GET", "/2fa").texto)
        self.assertEqual(fora.req("POST", "/2fa", {"csrf": cs2, "codigo": "000000"}).status, 401)
        self.assertEqual(fora.req("GET", "/").headers["Location"], "/login")   # etapa 2fa não abre o painel
        r = fora.req("POST", "/2fa", {"csrf": cs2, "codigo": rec[0]})
        self.assertEqual((r.status, r.headers["Location"]), (303, "/"))
        self.assertEqual(fora.req("GET", "/").status, 200)
        contas.redefinir_2fa(self.b, "teste")

    def test_espera_depois_de_erros(self):
        cl = Cliente(self.porta, fora="203.0.113.60")
        for _ in range(contas.ESPERA_DEPOIS_DE):
            cl.entrar("admin", "errada-errada-1")
        r = cl.entrar("admin", SENHA)
        self.assertIn("tente de novo", r.texto)
        self.assertEqual(Cliente(self.porta).entrar().status, 303)   # de dentro segue entrando

    def test_auditoria_registra_login(self):
        cl = Cliente(self.porta)
        cl.entrar()
        r = cl.req("GET", "/auditoria")
        self.assertIn("auditoria íntegra", r.texto)
        self.assertIn(">Entrada no painel<", r.texto)


    # ---------------------------------------------------------------- auditoria de segurança (v1.2.0)
    def test_senha_provisoria_troca_no_primeiro_acesso(self):
        prov = contas.gerar_senha()
        contas.redefinir_senha(self.b, prov, "instalador", provisoria=True)
        try:
            cl = Cliente(self.porta)
            self.assertEqual(cl.entrar("admin", prov).status, 303)
            self.assertEqual(cl.req("GET", "/conta").headers["Location"], "/trocar-senha")   # nenhuma outra tela antes
            t = cl.req("GET", "/trocar-senha").texto
            r = cl.req("POST", "/trocar-senha", {"csrf": cl.csrf(t), "nova": prov, "nova2": prov})
            self.assertIn("diferente da provisória", r.texto)
            r = cl.req("POST", "/trocar-senha", {"csrf": cl.csrf(t), "nova": SENHA, "nova2": SENHA})
            self.assertEqual((r.status, r.headers["Location"]), (303, "/"))
            self.assertEqual(cl.req("GET", "/conta").status, 200)
        finally:
            contas.redefinir_senha(self.b, SENHA, "teste")

    def test_rede_interna_por_http(self):
        seg = web.Handler.painel.segredo_proxy
        base = {"X-AR-Proxy": seg, "X-Forwarded-Proto": "http", "Host": "192.168.10.5:8090"}
        dentro = dict(base, **{"X-Real-IP": "192.168.10.20", "X-AR-Interna": "1"})
        cl = Cliente(self.porta)
        r = cl.req("GET", "/login", cab=dentro)
        self.assertEqual(r.status, 200)
        self.assertIn("sentinela-pre", cl.cookies)                 # cookie sem "Secure": funciona em HTTP
        pre = re.search(r'name="pre" value="([0-9a-f]+)"', r.texto).group(1)
        r = cl.req("POST", "/login", {"pre": pre, "login": "admin", "senha": SENHA}, origem="http://192.168.10.5:8090", cab=dentro)
        self.assertEqual((r.status, r.headers["Location"]), (303, "/"))
        sc = [v for v in r.headers.get_all("Set-Cookie") if v.startswith("sentinela-sessao=")][0]
        self.assertNotIn("Secure", sc)
        self.assertEqual(cl.req("GET", "/", cab=dentro).status, 200)
        fora = dict(base, **{"X-Real-IP": "203.0.113.9", "X-AR-Interna": "0"})
        self.assertEqual(Cliente(self.porta).req("GET", "/login", cab=fora).status, 403)   # HTTP: só a rede interna

    def test_tela_publica_sem_pistas(self):
        from sentinela import paginas
        paginas.VERSAO = "v9.9.9"
        try:
            t = Cliente(self.porta).req("GET", "/login").texto
            for pista in ("github", "EUPL", "v9.9.9", "cab-instancia", "CPF"):
                self.assertNotIn(pista, t, pista)          # antes de entrar: nada que ajude um atacante
            cl = Cliente(self.porta)
            cl.entrar()
            t = cl.req("GET", "/conta").texto
            for info in ("EUPL", "v9.9.9"):
                self.assertIn(info, t, info)               # depois de entrar: versão e projeto
            self.assertNotIn("cab-instancia", t)           # o endereço do servidor não aparece nem logado
        finally:
            paginas.VERSAO = ""

    def test_tema_sem_cabecalho_injetado_nem_redirecionamento_aberto(self):
        cl = Cliente(self.porta)
        r = cl.req("GET", "/tema?v=escuro&volta=/x%0d%0aSet-Cookie:%20pwn=1%0d%0aX-Inj:%20sim")
        self.assertEqual((r.status, r.headers["Location"]), (303, "/"))
        self.assertIsNone(r.headers.get("X-Inj"))
        self.assertFalse(any("pwn" in v for v in r.headers.get_all("Set-Cookie") or []))
        for ruim in ("/%09/mal.exemplo", "//mal.exemplo", "/\mal.exemplo", "https://mal.exemplo"):
            self.assertEqual(cl.req("GET", "/tema?v=claro&volta=" + ruim).headers["Location"], "/", ruim)
        self.assertEqual(cl.req("GET", "/tema?v=claro&volta=/registros%3Fpagina%3D2").headers["Location"], "/registros?pagina=2")

    def test_cabecalho_de_proxy_sem_segredo_nao_vale(self):
        # alguém de fora (ou um processo local) tentando se passar pelo nginx: "rede interna" sem o segredo
        r = Cliente(self.porta).req("GET", "/login", cab={"X-Real-IP": "8.8.4.4", "X-AR-Interna": "1"})
        self.assertEqual(r.status, 403)
        r = Cliente(self.porta).req("GET", "/login", cab={"X-AR-Proxy": "0" * 64, "X-Real-IP": "8.8.4.4", "X-AR-Interna": "1"})
        self.assertEqual(r.status, 403)

    def test_segredo_novo_no_disco_vale_sem_reiniciar(self):
        # reinstalação: o nginx passou a mandar o segredo do arquivo, e o serviço do painel ficou com a cópia antiga
        p = web.Handler.painel
        velho, arqs = p.segredo_proxy, p.cfg.segredo_arquivos
        novo = "b" * 64
        arq = os.path.join(self.dir.name, "painel-segredo.conf")
        with open(arq, "w", encoding="utf-8") as f:
            f.write(f'proxy_set_header   X-AR-Proxy         "{novo}";\n')
        try:
            p.cfg.segredo_arquivos, p._releitura = [os.path.join(self.dir.name, "nao-existe"), arq], 0.0
            cab = {"X-AR-Proxy": novo, "X-Forwarded-Proto": "http", "Host": "127.0.0.1:8090",
                   "X-Real-IP": "127.0.0.1", "X-AR-Interna": "1"}
            self.assertEqual(Cliente(self.porta).req("GET", "/estatico/painel.css", cab=cab).status, 200)
            self.assertEqual(p.segredo_proxy, novo)
            # um valor que não está em lugar nenhum continua recusado (e não relê a cada pedido)
            p._releitura = 0.0
            self.assertEqual(Cliente(self.porta).req("GET", "/login", cab=dict(cab, **{"X-AR-Proxy": "c" * 64})).status, 403)
            self.assertEqual(p.segredo_proxy, novo)
        finally:
            p.segredo_proxy, p.cfg.segredo_arquivos = velho, arqs

    def test_host_estranho_recusado_dns_rebinding(self):
        r = Cliente(self.porta).req("GET", "/login", cab={"Host": f"mal.exemplo:{self.porta}"})
        self.assertEqual(r.status, 403)

    def test_origin_com_acento_nao_derruba(self):
        cl = Cliente(self.porta)
        cl.entrar()
        cs = cl.csrf(cl.req("GET", "/conta").texto)
        self.assertEqual(cl.req("POST", "/conta/sessoes", {"csrf": cs}, origem="http://é").status, 403)

    def test_metodo_estranho_com_cabecalhos_de_seguranca(self):
        r = Cliente(self.porta).req("PUT", "/")
        self.assertEqual(r.status, 405)
        self.assertIn("default-src 'none'", r.headers["Content-Security-Policy"])

    def test_tentativas_em_paralelo_contam_todas(self):
        import concurrent.futures
        fora = "203.0.113.70"

        def tentar(_):
            return Cliente(self.porta, fora=fora).entrar("admin", "errada-errada-1").status
        with concurrent.futures.ThreadPoolExecutor(12) as ex:
            list(ex.map(tentar, range(12)))
        n = self.b.um("SELECT COUNT(*) n FROM tentativas_login WHERE ip = ? AND motivo = 'senha ou login'", fora)["n"]
        self.assertLessEqual(n, contas.ESPERA_DEPOIS_DE)   # só 3 senhas testadas; o resto esperou

    def test_ipv6_conta_pelo_64(self):
        for i in range(contas.ESPERA_DEPOIS_DE):
            Cliente(self.porta, fora=f"2001:db8:5::{i + 1}").entrar("admin", "errada-errada-1")
        r = Cliente(self.porta, fora="2001:db8:5::99").entrar("admin", SENHA)
        self.assertIn("tente de novo", r.texto)

    def test_soma_de_fora_contra_forca_bruta_distribuida(self):
        for i in range(contas.FORA_DEPOIS_DE):
            Cliente(self.porta, fora=f"198.51.100.{i + 1}").entrar("admin", "errada-errada-1")
        r = Cliente(self.porta, fora="198.51.100.200").entrar("admin", SENHA)
        self.assertIn("tente de novo", r.texto)
        self.assertEqual(Cliente(self.porta).entrar().status, 303)   # de dentro continua entrando

    def test_spray_de_logins_externo_cai_na_espera_global(self):
        for i in range(contas.FORA_DEPOIS_DE):
            Cliente(self.porta, fora=f"198.51.101.{i + 1}").entrar(f"usuario{i + 1}", "errada-errada-1")
        r = Cliente(self.porta, fora="198.51.101.200").entrar("admin", SENHA)
        self.assertIn("tente de novo", r.texto)
        self.assertEqual(Cliente(self.porta).entrar().status, 303)   # de dentro continua entrando

    def test_spray_mesmo_ip_externo_bloqueia_ip(self):
        fora = "203.0.113.99"
        for i in range(contas.ESPERA_DEPOIS_DE):
            Cliente(self.porta, fora=fora).entrar(f"tentativa{i + 1}", "errada-errada-1")
        r = Cliente(self.porta, fora=fora).entrar("admin", SENHA)
        self.assertIn("tente de novo", r.texto)

    def test_sessao_sem_2fa_nao_vale_de_fora(self):
        cl = Cliente(self.porta)
        cl.entrar()
        self.assertEqual(cl.req("GET", "/conta").status, 200)
        cl.fora = "203.0.113.80"   # o mesmo cookie, agora de fora
        self.assertEqual(cl.req("GET", "/conta").headers["Location"], "/login")

    def test_senha_atual_com_limite(self):
        cl = Cliente(self.porta)
        cl.entrar()
        for _ in range(contas.SESSAO_2FA_MAX):
            r = cl.req("GET", "/conta")
            if r.status != 200:
                break
            cl.req("POST", "/conta/senha", {"csrf": cl.csrf(r.texto), "senha": "errada-errada-1",
                                            "nova": "outra-senha-boa-123", "nova2": "outra-senha-boa-123"})
        self.assertEqual(cl.req("GET", "/conta").headers.get("Location"), "/login")   # a sessão caiu


if __name__ == "__main__":
    unittest.main()
