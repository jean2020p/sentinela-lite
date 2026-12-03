"""Telas administrativas: leitura das listas, executor (lista fechada) e as páginas de verdade
(servidor HTTP com o executor de demonstração)."""
import os
import re
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import auditoria, contas, executor, paginas, saude, servidor, web  # noqa: E402
from test_web import SENHA, Cliente  # noqa: E402


class Montar(unittest.TestCase):
    def test_lista_fechada_e_validacao(self):
        m = executor.montar
        self.assertEqual(m("liberar", {"ip": "200.10.20.5/24", "zona": "ubs_centro", "comentario": "a; {b}"}),
                         ["liberar", "200.10.20.0/24", "UBS_CENTRO", "a b"])
        self.assertEqual(m("bloquear", {"ip": "1.2.3.4", "motivo": "", "validade": "7d", "confirmar": "1"}),
                         ["bloquear", "1.2.3.4", "pelo painel", "--expira", "7d", "--confirmar"])
        self.assertEqual(m("desbloquear", {"ip": "1.2.3.4", "falso_positivo": "1"}), ["desbloquear", "1.2.3.4", "--falso-positivo"])
        self.assertEqual(m("agente-novo", {"unidade": "ubs_sul"}), ["agente", "novo", "UBS_SUL"])
        self.assertEqual(m("falso-positivo-remover", {"ip": "1.2.3.4"}), ["falso-positivo", "remover", "1.2.3.4"])
        # cliente: só nas ações que a ferramenta aceita com --cliente
        self.assertEqual(m("bloquear", {"ip": "1.2.3.4", "cliente": "itabuna"})[-2:], ["--cliente", "ITABUNA"])
        self.assertEqual(m("agente-novo", {"unidade": "UBS_A", "cliente": "ILHEUS"}), ["agente", "novo", "UBS_A", "--cliente", "ILHEUS"])
        self.assertNotIn("--cliente", m("falso-positivo-remover", {"ip": "1.2.3.4", "cliente": "ITABUNA"}))
        for c in ("PREF_A", "A", "--confirmar", "ITABUNAITABUNA"):
            with self.assertRaises(executor.ErroAcao, msg=c):
                m("bloquear", {"ip": "1.2.3.4", "cliente": c})
        for acao, p in [("bloquear", {"ip": "0.0.0.0/0"}), ("bloquear", {"ip": "1.2.3.4", "validade": "99d"}),
                        ("bloquear", {"ip": "--confirmar"}), ("liberar", {"ip": "1.2.3.4", "zona": "a b"}),
                        ("liberar", {"ip": "1.2.3.4", "zona": "-x"}), ("agente-novo", {"unidade": ".*"}),
                        ("remover", {"ip": "127.0.0.1"}), ("apagar-tudo", {}), ("agente-listar", {})]:
            with self.assertRaises(executor.ErroAcao, msg=(acao, p)):
                m(acao, p)

    def test_resultado(self):
        r = executor.Resultado(1, "ATENÇÃO: 1.2.3.4 inclui:\n  - 1.2.3.0/24: a zona UBS_X (liberada)\n"
                                  "ERRO: bloqueio não confirmado (nada foi alterado).")
        self.assertTrue(r.pede_confirmacao)
        self.assertEqual(r.itens, ["1.2.3.0/24: a zona UBS_X (liberada)"])
        self.assertTrue(executor.Resultado(1, "ERRO: bloqueio nao confirmado").pede_confirmacao)   # Windows (ASCII)
        tok = "ab" * 32
        r = executor.Resultado(0, f"Agente criado para a unidade X. Guarde o token (só aparece agora):\n\n  {tok}\n")
        self.assertEqual(r.token, tok)
        self.assertEqual(executor.Resultado(0, "OK: liberar 1.2.3.4 aplicado").mensagem(), "liberar 1.2.3.4 aplicado")
        self.assertFalse(executor.Resultado(0, "ERRO: nome de zona invalido").ok)       # Windows antigo: erro com código 0
        self.assertEqual(executor.Resultado(0, "Agente criado para a unidade ITABUNA__UBS_A. Guarde").unidade, "ITABUNA__UBS_A")

    def test_ferramenta_chama_sem_shell_e_repassa_quem(self):
        f = executor.Ferramenta("/caminho/acesso-restrito")
        with mock.patch("subprocess.run") as run:
            run.return_value = mock.Mock(returncode=0, stdout=b"OK: feito", stderr=b"")
            r = f.executar("bloquear", {"ip": "1.2.3.4", "motivo": "x", "validade": "24h"}, quem="jean", ip_admin="198.51.100.9")
        args, kw = run.call_args
        self.assertEqual(args[0][-5:], ["bloquear", "1.2.3.4", "x", "--expira", "24h"])
        self.assertIs(kw["shell"], False)
        self.assertEqual(kw["env"]["AR_QUEM"], "painel/jean")
        self.assertEqual(kw["env"]["AR_IP_ADMIN"], "198.51.100.9")
        self.assertTrue(r.ok)
        with mock.patch("subprocess.run") as run:
            run.return_value = mock.Mock(returncode=0, stdout=b"", stderr=b"")
            f.executar("remover", {"ip": "1.2.3.4"}, quem="x;rm -rf", ip_admin="127.0.0.1")
        env = run.call_args[1]["env"]
        self.assertEqual((env["AR_QUEM"], env["AR_IP_ADMIN"]), ("painel/xrm-rf", ""))   # loopback não vale como IP do admin
        with mock.patch("subprocess.run", side_effect=FileNotFoundError):
            self.assertEqual(f.executar("remover", {"ip": "1.2.3.4"}).rc, 127)


class Demonstracao(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        executor.criar_demonstracao(self.d.name)
        self.s = servidor.Servidor(self.d.name)
        self.x = executor.Simulado(self.d.name)

    def tearDown(self):
        self.d.cleanup()

    def test_leitura(self):
        s = self.s
        self.assertTrue(s.instalado())
        sit = {a["unidade"]: a["situacao"] for a in s.agentes()}
        self.assertEqual(sit, {"ITABUNA__UBS_CENTRO": "Conectado", "ITABUNA__UBS_NORTE": "Atrasado",
                               "ILHEUS__UBS_SUL": "Problema", "ILHEUS__UBS_RURAL": "Nunca conectou"})
        self.assertEqual([(c["codigo"], c["nome"], c["ips"]) for c in s.clientes()],
                         [("ILHEUS", "Prefeitura Municipal de Ilhéus", ["203.0.113.40"]),
                          ("ITABUNA", "Prefeitura Municipal de Itabuna", ["198.51.100.128/28"])])
        bl = {b["ip"]: b for b in s.bloqueios()}
        self.assertTrue(bl["185.220.101.47"]["automatico"])
        self.assertGreater(bl["185.220.101.47"]["expira"], time.time())
        self.assertFalse(bl["45.155.205.0/24"]["automatico"])
        self.assertEqual((bl["45.155.205.0/24"]["cliente"], bl["177.20.30.40"]["cliente"]), ("", "ITABUNA"))
        self.assertEqual([b["ip"] for b in s.bloqueios(cliente="ITABUNA")], ["177.20.30.40"])
        self.assertEqual([f["ip"] for f in s.falsos_positivos()], ["198.51.100.99"])
        self.assertEqual({x["nome"]: (x["cliente"], x["porta"], x["zonas"]) for x in s.sistemas()},
                         {"ESUSILH": ("ILHEUS", 9443, "TODAS"), "ESUSITA": ("ITABUNA", 443, "TODAS"),
                          "RELATORIOS": ("", 443, "SECRETARIA"), "SITE": ("", 443, "livre")})
        # isolamento (ordem: ESUSILH, ESUSITA, RELATORIOS, SITE)
        ok = lambda ip: [a["ok"] for a in s.consultar(ip)["acessos"]]   # noqa: E731
        c = s.consultar("198.51.100.70")
        self.assertEqual((c["zona"], c["bloqueio"]), ("ITABUNA__UBS_CENTRO", None))
        self.assertEqual(ok("198.51.100.70"), [False, True, False, True])    # zona de Itabuna: só o e-SUS de Itabuna
        self.assertEqual(ok("192.0.2.77"), [True, False, False, True])       # zona de Ilhéus: só o de Ilhéus
        self.assertEqual(ok("198.51.100.130"), [False, True, False, True])   # rede interna de Itabuna
        self.assertIn("rede interna do cliente ITABUNA", s.consultar("198.51.100.130")["acessos"][1]["por"])
        self.assertEqual(ok("192.168.10.5"), [True, True, True, True])       # rede interna geral: tudo
        self.assertEqual(ok("198.51.100.10"), [False, False, True, True])    # SECRETARIA (sem cliente)
        c = s.consultar("177.20.30.40")                                       # bloqueado só em Itabuna
        self.assertEqual((ok("177.20.30.40"), c["acessos"][1]["por"]), ([False, False, False, True], "bloqueado no cliente ITABUNA"))
        self.assertIsNotNone(s.consultar("45.155.205.9")["bloqueio"])
        with self.assertRaises(ValueError):
            s.consultar("1.2.3.0/24")
        sus = {c["ip"]: c for c in s.suspeitos(24)}
        self.assertTrue(sus["185.220.101.47"]["bloqueado"])
        self.assertFalse(sus["91.92.240.13"]["bloqueado"])
        self.assertEqual(s.eventos(50, cat="ALERTA")[0]["unidade"], "ILHEUS__UBS_SUL")
        self.assertEqual(s.alteracoes(1)[0]["quem"], "automático")

    def test_acoes(self):
        x, s = self.x, self.s
        r = x.executar("bloquear", {"ip": "198.51.100.64/26", "motivo": "teste"})
        self.assertTrue(r.pede_confirmacao)                              # atinge a zona UBS_CENTRO
        self.assertNotIn("198.51.100.64/26", [b["ip"] for b in s.bloqueios()])
        r = x.executar("bloquear", {"ip": "198.51.100.64/26", "motivo": "teste", "validade": "1h", "confirmar": "1"}, quem="ana")
        self.assertTrue(r.ok, r.saida)
        b = next(b for b in s.bloqueios() if b["ip"] == "198.51.100.64/26")
        self.assertEqual(b["quem"], "painel/ana")
        self.assertAlmostEqual(b["expira"], time.time() + 3600, delta=120)
        r = x.executar("bloquear", {"ip": "198.51.100.0/24"}, ip_admin="198.51.100.200")
        self.assertIn("administrando", r.saida)                          # nunca o IP de quem administra
        r = x.executar("desbloquear", {"ip": "185.220.101.47", "falso_positivo": "1"})
        self.assertTrue(r.ok)
        self.assertIn("185.220.101.47", [f["ip"] for f in s.falsos_positivos()])
        self.assertTrue(x.executar("liberar", {"ip": "203.0.113.128/25", "zona": "nova_zona", "comentario": "x"}).ok)
        self.assertIn("NOVA_ZONA", s.nomes_zonas())
        r = x.executar("agente-novo", {"unidade": "UBS_LESTE"})
        self.assertEqual(len(r.token), 64)
        self.assertFalse(x.executar("agente-novo", {"unidade": "UBS_LESTE"}).ok)       # já existe
        self.assertTrue(x.executar("agente-revogar", {"unidade": "UBS_CENTRO", "cliente": "ITABUNA"}).ok)
        self.assertNotIn("ITABUNA__UBS_CENTRO", [d["zona"] for d in s.dinamicas()])
        self.assertNotIn("ITABUNA__UBS_CENTRO", [a["unidade"] for a in s.agentes()])
        # clientes
        self.assertTrue(x.executar("liberar", {"ip": "203.0.113.64/27", "zona": "ubs_leste", "cliente": "ILHEUS"}).ok)
        self.assertIn("ILHEUS__UBS_LESTE", s.nomes_zonas())
        r = x.executar("liberar", {"ip": "203.0.113.96/27", "zona": "ITABUNA__X", "cliente": "ILHEUS"})
        self.assertIn("outro cliente", r.saida)
        r = x.executar("bloquear", {"ip": "200.1.1.1", "motivo": "só Itabuna", "cliente": "ITABUNA"})
        self.assertTrue(r.ok, r.saida)
        self.assertIn("200.1.1.1", [b["ip"] for b in s.bloqueios(cliente="ITABUNA")])
        self.assertNotIn("200.1.1.1", [b["ip"] for b in s.bloqueios(cliente="")])
        self.assertIn("cliente ITABUNA:", s.alteracoes(1)[0]["motivo"])
        self.assertFalse(x.executar("desbloquear", {"ip": "200.1.1.1"}).ok)              # não está na geral
        self.assertTrue(x.executar("desbloquear", {"ip": "200.1.1.1", "cliente": "ITABUNA"}).ok)
        self.assertIn("não existe", x.executar("bloquear", {"ip": "200.1.1.2", "cliente": "OUTRO"}).saida)
        r = x.executar("agente-novo", {"unidade": "UBS_MAR", "cliente": "ILHEUS"})
        self.assertEqual(r.unidade, "ILHEUS__UBS_MAR")
        acoes = [a["acao"] for a in s.alteracoes(20)]
        for a in ("bloquear", "desbloquear", "liberar", "agente-novo", "agente-revogado"):
            self.assertIn(a, acoes)


class Telas(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        cfg = web.Config({"PAINEL_DADOS": cls.dir.name, "PAINEL_PORTA": "0", "PAINEL_EXECUTOR": "simulado"})
        pronto = threading.Event()

        def guardar(srv):
            cls.srv = srv
            pronto.set()
        threading.Thread(target=web.servir, args=(cfg, guardar), daemon=True).start()
        pronto.wait(10)
        cls.porta = cls.srv.server_address[1]
        contas.criar_admin(web.Handler.painel.banco, "admin", SENHA, "teste")
        cls.cl = Cliente(cls.porta)
        cls.cl.entrar()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        paginas.DEMO = False
        cls.dir.cleanup()

    def get(self, caminho):
        r = self.cl.req("GET", caminho)
        self.assertEqual(r.status, 200, (caminho, r.texto[-400:]))
        self.assertNotRegex(r.texto, r"<script(?![^>]*\bsrc=)")
        self.assertNotRegex(r.texto, r"\s(on[a-z]+|style)=")          # a CSP proíbe; nada inline
        return r.texto

    def post(self, caminho, dados):
        cs = self.cl.csrf(self.cl.req("GET", "/").texto)
        return self.cl.req("POST", caminho, dict(dados, csrf=cs))

    def test_todas_as_telas(self):
        for caminho, trecho in [("/", "Precisa de atenção"), ("/consultar?ip=198.51.100.70", "Zona UBS_CENTRO (cliente ITABUNA)"),
                                ("/consultar?ip=x", "não é um endereço IP"), ("/excecoes", "SECRETARIA"),
                                ("/bloqueios", "Foi engano"), ("/bloqueios?filtro=auto", "185.220.101.47"),
                                ("/agentes", "Nunca conectou"), ("/registros", "Exceção criada"),
                                ("/registros?aba=eventos&cat=ALERTA", "NOTEBOOK-JOAO"), ("/sistemas", "Todas as zonas"),
                                ("/saude", "demonstração"), ("/auditoria", "Auditoria"), ("/conta", "Minha conta"),
                                ("/clientes", "Prefeitura Municipal de Itabuna"), ("/sistemas", "9443"),
                                ("/origem", "Rússia"), ("/origem?periodo=7d", "Barrados por país"),
                                ("/consultar?ip=45.155.205.9", "Rússia (RU)"),
                                ("/excecoes", "Vale para"), ("/agentes", "selo-info\">ITABUNA")]:
            self.assertIn(trecho, self.get(caminho), caminho)
        self.assertIn("Modo de demonstração", self.get("/"))

    def test_remover_excecao_nao_desbloqueia(self):
        x = web.Handler.painel.executor
        x.executar("liberar", {"ip": "198.51.100.88", "zona": "UBS_TESTE"})
        x.executar("bloquear", {"ip": "198.51.100.88", "motivo": "teste", "validade": "", "confirmar": "1"})
        r = self.post("/excecoes/remover", {"ip": "198.51.100.88"})
        self.assertEqual(r.status, 303)
        s = web.Handler.painel.servidor
        self.assertFalse(any(z["ip"] == "198.51.100.88" for z in s.zonas()))
        self.assertTrue(any(b["ip"] == "198.51.100.88" for b in s.bloqueios()))   # o bloqueio continua
        x.executar("desbloquear", {"ip": "198.51.100.88"})

    def test_saude(self):
        itens = saude.ler("lixo\n[OK] nginx em execução\n[AVISO] certificado de a.b vence em 20 dias\n[ERRO] sistema de a.b NÃO responde")
        self.assertEqual([n for n, _ in itens], [saude.OK, saude.AVISO, saude.ERRO])
        self.assertEqual(saude.estado(itens)[:3], (saude.ERRO, 1, 1))
        self.assertEqual(saude.area(itens[1][1]), "Certificados (HTTPS)")
        web.Handler.painel.saude.verificar()                     # a 1ª verificação, sem esperar a thread
        t = self.get("/bloqueios")
        self.assertIn('class="faixa-saude', t)                    # faixa em todas as telas (logado)
        t = self.get("/saude")
        for trecho in ("Nginx em execução", "Certificados (HTTPS)", "Diagnóstico completo"):
            self.assertIn(trecho, t)
        with mock.patch.dict(os.environ, {"PAINEL_DEMO_SAUDE": "erro"}):
            r = self.post("/saude", {})
            self.assertEqual((r.status, r.headers["Location"]), (303, "/saude"))
        t = self.get("/saude")
        self.assertIn("Fora do normal", t)
        self.assertIn("faixa-saude s-erro", t)
        self.assertNotIn("faixa-saude", Cliente(self.porta).req("GET", "/login").texto)   # sem login: sem faixa
        web.Handler.painel.saude.verificar()                     # volta ao normal para os outros testes
        self.assertEqual(self.cl.req("GET", "/diagnostico").headers["Location"], "/saude")   # endereço antigo

    def test_escape(self):
        t = self.get('/consultar?ip=<script>alert(1)</script>')
        self.assertNotIn("<script>alert", t)
        self.assertIn("&lt;script&gt;", t)

    def test_bloquear_confirmar_e_reverter(self):
        r = self.post("/bloqueios/bloquear", {"ip": "198.51.100.10", "motivo": "teste <b>", "validade": "24h"})
        self.assertEqual(r.status, 409)                                  # zona SECRETARIA: pede confirmação
        self.assertIn("Bloquear mesmo assim", r.texto)
        self.assertIn("a zona SECRETARIA", r.texto)
        r = self.post("/bloqueios/bloquear", {"ip": "198.51.100.10", "motivo": "teste <b>", "validade": "24h", "confirmar": "1"})
        self.assertEqual((r.status, r.headers["Location"]), (303, "/bloqueios"))
        t = self.get("/bloqueios")
        self.assertIn("198.51.100.10 bloqueado (24 horas, em todos os sistemas)", t)
        self.assertIn("teste &lt;b&gt;", t)
        self.assertEqual(self.post("/bloqueios/desbloquear", {"ip": "198.51.100.10", "falso_positivo": "1"}).status, 303)
        self.assertIn("marcado como falso positivo", self.get("/bloqueios"))
        r = self.post("/bloqueios/bloquear", {"ip": "200.9.9.9", "motivo": "x", "cliente": "ITABUNA"})
        self.assertIn("200.9.9.9 bloqueado (permanente, só no cliente ITABUNA)", self.get("/bloqueios"))
        self.assertEqual(self.post("/bloqueios/desbloquear", {"ip": "200.9.9.9", "cliente": "ITABUNA"}).status, 303)
        self.assertIn("200.9.9.9 desbloqueado no cliente ITABUNA", self.get("/bloqueios"))
        r = self.post("/bloqueios/bloquear", {"ip": "0.0.0.0/0"})
        self.assertIn("/0", self.get("/bloqueios"))
        aud = self.get("/auditoria")
        self.assertIn("bloquear", aud)
        self.assertIn("desbloquear", aud)

    def test_agente_novo_mostra_token_uma_vez(self):
        r = self.post("/agentes/novo", {"unidade": "ubs_teste"})
        self.assertEqual(r.status, 200)
        tok = re.search(r'<code id="tok">([0-9a-f]{64})</code>', r.texto).group(1)
        self.assertIn(f"/UNIDADE=UBS_TESTE /TOKEN={tok}", r.texto)
        self.assertNotIn(tok, self.get("/agentes"))                     # não aparece de novo
        self.assertNotIn(tok, self.get("/auditoria"))                   # nem na auditoria
        self.assertEqual(self.post("/agentes/revogar", {"unidade": "UBS_TESTE"}).status, 303)
        self.assertIn("revogado", self.get("/agentes"))

    def test_post_exige_csrf_e_sessao(self):
        for caminho in ("/bloqueios/bloquear", "/excecoes/liberar", "/agentes/novo", "/agentes/revogar", "/diagnostico"):
            self.assertEqual(self.cl.req("POST", caminho, {"csrf": "0" * 64, "ip": "1.2.3.4"}).status, 403, caminho)
        anon = Cliente(self.porta)
        self.assertEqual(anon.req("GET", "/bloqueios").headers["Location"], "/login")

    def test_paginacao_auditoria(self):
        b = web.Handler.painel.banco
        for i in range(120):
            auditoria.registrar(b, "teste-pag", "ok", usuario="t", ip="127.0.0.1", alvo=f"item-{i}")
        t = self.get("/auditoria?acao=teste-pag")
        self.assertIn("1–50 de 120", t)
        self.assertIn("item-119", t)                                   # mais novo primeiro
        self.assertNotIn("item-69<", t)
        self.assertIn('href="/auditoria?pagina=2&amp;acao=teste-pag"', t)   # o filtro segue na página seguinte
        t = self.get("/auditoria?acao=teste-pag&pagina=3")
        self.assertIn("101–120 de 120", t)
        self.assertIn("item-0<", t)
        self.assertIn("101–120 de 120", self.get("/auditoria?acao=teste-pag&pagina=99"))   # além do fim: última
        self.assertIn("1–50 de 120", self.get("/auditoria?acao=teste-pag&pagina=abc"))
        self.assertEqual(paginas.paginacao("/x", 1, 10), '<div class="paginacao"><span class="miudo">10 registro(s)</span></div>')
        nav = paginas.paginacao("/x", 6, 1000)
        self.assertEqual(nav.count("…"), 2)                             # 1 … 4 5 6 7 8 … 20

    def test_tema(self):
        anon = Cliente(self.porta)
        r = anon.req("GET", "/tema?v=escuro&volta=/login")
        self.assertEqual((r.status, r.headers["Location"]), (303, "/login"))
        self.assertIn('data-tema="escuro"', anon.req("GET", "/login").texto)
        for volta in ("//mal.exemplo", "https://mal.exemplo", "/\\mal"):
            self.assertEqual(anon.req("GET", "/tema?v=claro&volta=" + volta).headers["Location"], "/")
        anon.cookies["tema"] = "<x>"
        self.assertIn('data-tema="auto"', anon.req("GET", "/login").texto)


if __name__ == "__main__":
    unittest.main()
