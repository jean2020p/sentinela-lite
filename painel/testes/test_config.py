"""Configuração pelo painel: formulários, rascunho, diferenças/risco e o fluxo de aplicar
(com o executor de demonstração, que valida com o gerador de verdade quando há bash)."""
import os
import re
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import configuracao as C  # noqa: E402
from sentinela import contas, executor, paginas, web  # noqa: E402
from test_web import SENHA, Cliente  # noqa: E402

BASE = C.ler(executor.ENV_DEMONSTRACAO)
HOST = {"prefixo": "REGULA", "nome": "Regulação", "dominio": "regula.itabuna.exemplo", "ativo": "1", "protocolo": "http",
        "endereco": "192.168.10.40", "porta_interna": "9000", "porta_externa": "443", "ssl": "letsencrypt",
        "cliente": "ITABUNA", "acesso": "todas", "rotas": "/admin, /reset"}


class Formularios(unittest.TestCase):
    def test_host(self):
        h = C.host_do_formulario(HOST, BASE)
        self.assertEqual((h["UPSTREAM"], h["ZONAS"], h["ROTAS_RESTRITAS"], h["CLIENTE"]),
                         ("http://192.168.10.40:9000", "TODAS", "/admin,/reset", "ITABUNA"))
        for campo, valor, trecho in [("dominio", "https://x.com", "Domínio"), ("porta_externa", "80", "443 ou"),
                                     ("porta_interna", "0", "Porta interna"), ("prefixo", "ESUSITA", "Já existe"),
                                     ("prefixo", "x y", "Código"), ("cliente", "OUTRO", "Cliente inexistente"),
                                     ("rotas", "reset", "Rota"), ("endereco", "a b", "Endereço")]:
            with self.assertRaises(C.ErroConfig, msg=campo) as cm:
                C.host_do_formulario(dict(HOST, **{campo: valor}), BASE)
            self.assertIn(trecho, str(cm.exception), campo)
        with self.assertRaises(C.ErroConfig):
            C.host_do_formulario(dict(HOST, acesso="zonas", zonas=""), BASE)
        with self.assertRaises(C.ErroConfig):
            C.host_do_formulario(dict(HOST, ssl="arquivo", ssl_cert="", ssl_key=""), BASE)

    def test_auditoria_seguranca(self):
        # certificado próprio: só caminho absoluto comum (nada de engine:, caminho de rede, ..)
        for ruim in ("engine:/tmp/evil.so:k", "//atacante/share/c.pem", "/etc/../shadow", "ssl/a.pem", "/etc/ssl/a.pem;x"):
            with self.assertRaises(C.ErroConfig, msg=ruim):
                C.host_do_formulario(dict(HOST, ssl="arquivo", ssl_cert=ruim, ssl_key="/etc/ssl/a.key"), BASE)
        h = C.host_do_formulario(dict(HOST, ssl="arquivo", ssl_cert="C:/nginx/ssl/a.pem", ssl_key="/etc/ssl/a.key"), BASE)
        self.assertEqual(h["SSL_CERT"], "C:/nginx/ssl/a.pem")
        # códigos que colidiriam com chaves gerais (ORG_NOME, PAINEL_*...)
        for cod in ("ORG", "PAINEL", "OUVINTE", "APENAS", "TEMPO"):
            with self.assertRaises(C.ErroConfig, msg=cod):
                C.host_do_formulario(dict(HOST, prefixo=cod), BASE)
        # host com "_" no código: mudança de domínio/porta/ligado continua pedindo confirmação
        a = dict(BASE, SISTEMAS=BASE["SISTEMAS"] + ",PEC_NOVO", PEC_NOVO_DOMINIO="a.b.c", PEC_NOVO_ATIVO="1")
        n = dict(a, PEC_NOVO_DOMINIO="x.b.c", PEC_NOVO_ATIVO="0", PEC_NOVO_PORTA="9443")
        d = {k: risco for k, _, _, _, risco in C.diferencas(a, n)}
        self.assertEqual(d, {"PEC_NOVO_DOMINIO": True, "PEC_NOVO_ATIVO": True, "PEC_NOVO_PORTA": True})
        # motivo/comentário nunca vira opção da ferramenta
        from sentinela import listas
        self.assertEqual(listas.limpar_motivo("--confirmar"), "confirmar")
        self.assertEqual(listas.limpar_motivo(" -Ip x"), "Ip x")
        self.assertNotIn("--automatico", executor.montar("bloquear", {"ip": "203.0.113.9", "motivo": "--automatico", "validade": ""}))

    def test_item4_validacoes_e_painel_env(self):
        for ruim in ("0.0.0.0/0", "10.0.0.0/4", "::/8"):
            with self.assertRaises(C.ErroConfig, msg=ruim):
                C._ips(ruim, "Rede interna")
        with self.assertRaises(C.ErroConfig) as cm:
            C.gerais_do_formulario({"GEO_PAISES": "BR, UK", "GEOBLOQUEIO": "1"}, BASE, ["GEO_PAISES", "GEOBLOQUEIO"])
        self.assertIn("GB", str(cm.exception))
        with self.assertRaises(C.ErroConfig):
            C.gerais_do_formulario({"PORTA_AGENTES": "443"}, BASE, ["PORTA_AGENTES"])
        # mesma lista com outro separador/maiúsculas: não é alteração (nem pede confirmação)
        a = dict(BASE, IPS_LIBERADOS="192.168.10.0/24 10.0.0.0/8", GEO_PAISES="br")
        b = dict(BASE, IPS_LIBERADOS="192.168.10.0/24,10.0.0.0/8", GEO_PAISES="BR")
        self.assertEqual(C.diferencas(a, b), [])
        # painel.env só com o que difere do .env (editar o .env volta a valer para o resto)
        env = {"IPS_LIBERADOS": "192.168.10.0/24", "HTTP2": "0", "ESUS_DOMINIO": "a.b.c"}
        txt = C.conteudo(dict(env, HTTP2="1", AGENTE_EXPIRA="1800"), env)
        self.assertEqual(txt, "HTTP2=1\n")
        # domínio repetido e desligar o último host
        with self.assertRaises(C.ErroConfig):
            C.gravar_host(BASE, C.host_do_formulario(dict(HOST, dominio="esus.itabuna.exemplo"), BASE))
        so = {"SISTEMAS": "ESUS", "ESUS_ATIVO": "1", "ESUS_DOMINIO": "a.b.c"}
        with self.assertRaises(C.ErroConfig):
            C.gravar_host(so, dict(C.host_do_formulario(dict(HOST, prefixo="ESUS", dominio="a.b.c"), so, "ESUS"), ATIVO="0"))

    def test_gravar_remover_e_graphql_unico(self):
        cfg = C.gravar_host(BASE, C.host_do_formulario(dict(HOST, graphql="1"), BASE))
        self.assertIn("REGULA", C.lista(cfg["SISTEMAS"]))
        self.assertEqual((cfg["REGULA_PROTEGER_GRAPHQL_RESET"], cfg["ESUSITA_PROTEGER_GRAPHQL_RESET"]), ("1", "0"))
        cfg = C.remover_host(cfg, "REGULA")
        self.assertNotIn("REGULA", cfg["SISTEMAS"])
        self.assertNotIn("REGULA_DOMINIO", cfg)

    def test_cliente(self):
        c = C.cliente_do_formulario({"codigo": "una", "nome": "Prefeitura de Una", "ips": "200.1.2.0/28; 200.1.3.4"}, BASE)
        self.assertEqual(c, {"codigo": "UNA", "nome": "Prefeitura de Una", "ips": "200.1.2.0/28,200.1.3.4"})
        cfg = C.gravar_cliente(BASE, c)
        self.assertEqual(cfg["CLIENTES"], "ITABUNA,ILHEUS,UNA")
        with self.assertRaises(C.ErroConfig):
            C.remover_cliente(cfg, "ITABUNA")                       # tem hosts
        self.assertEqual(C.lista(C.remover_cliente(cfg, "UNA")["CLIENTES"]), ["ITABUNA", "ILHEUS"])
        for f in ({"codigo": "PREF_A", "nome": "x"}, {"codigo": "ESUSITA", "nome": "x"}, {"codigo": "UNA2", "nome": ""},
                  {"codigo": "UNA3", "nome": "x", "ips": "abc"}):
            with self.assertRaises(C.ErroConfig, msg=f):
                C.cliente_do_formulario(f, BASE)

    def test_gerais(self):
        cfg = C.gerais_do_formulario({"HTTP2": "1", "LIMITE_REQ_POR_SEGUNDO": "80", "LIMITE_REQ_RAJADA": "500",
                                      "LIMITE_CONEXOES_POR_IP": "300", "TEMPO_LIMITE_CLIENTE": "15"}, BASE,
                                     ["HTTP2", "TLS_EARLY_DATA", "LIMITE_REQ_POR_SEGUNDO", "LIMITE_REQ_RAJADA",
                                      "LIMITE_CONEXOES_POR_IP", "TEMPO_LIMITE_CLIENTE"])
        self.assertEqual((cfg["HTTP2"], cfg["TLS_EARLY_DATA"], cfg["LIMITE_REQ_POR_SEGUNDO"]), ("1", "0", "80"))
        with self.assertRaises(C.ErroConfig):   # firewall restrito sem os IPs da TI: a equipe perderia o acesso
            C.gerais_do_formulario({"FIREWALL_RESTRITO": "1", "IPS_GESTAO": ""}, BASE, ["FIREWALL_RESTRITO", "IPS_GESTAO"])
        with self.assertRaises(C.ErroConfig):
            C.gerais_do_formulario({"IPS_LIBERADOS": ""}, BASE, ["IPS_LIBERADOS"])

    def test_diferencas_padrao_e_risco(self):
        # ausente = padrão: gravar o padrão explicitamente não é alteração
        self.assertEqual(C.diferencas(BASE, dict(BASE, HTTP2="0", LIMITE_REQ_POR_SEGUNDO="50", ESUSITA_PORTA="443")), [])
        d = {x[0]: x for x in C.diferencas(BASE, dict(BASE, HTTP2="1", ESUSITA_PORTA="9443", TITULO="Outro"))}
        self.assertEqual(set(d), {"HTTP2", "ESUSITA_PORTA", "TITULO"})
        self.assertTrue(d["ESUSITA_PORTA"][4])          # porta: pede confirmação
        self.assertFalse(d["HTTP2"][4])
        self.assertEqual(d["ESUSITA_PORTA"][1], "Host ESUSITA: porta externa")

    def test_painel_de_fora(self):
        chaves = ["LETSENCRYPT_EMAIL", "PAINEL_EXTERNO", "PAINEL_DOMINIO", "PAINEL_SSL", "PAINEL_SSL_CERT", "PAINEL_SSL_KEY"]
        base = dict(BASE, LETSENCRYPT_EMAIL="ti@exemplo.org")
        f = {"LETSENCRYPT_EMAIL": "ti@exemplo.org", "PAINEL_EXTERNO": "1", "PAINEL_SSL": "letsencrypt"}
        with self.assertRaises(C.ErroConfig):                           # ligado: domínio obrigatório
            C.gerais_do_formulario(dict(f, PAINEL_DOMINIO=""), base, chaves)
        with self.assertRaises(C.ErroConfig):                           # não pode ser o domínio de um sistema
            C.gerais_do_formulario(dict(f, PAINEL_DOMINIO="esus.itabuna.exemplo"), base, chaves)
        with self.assertRaises(C.ErroConfig):                           # Let's Encrypt sem e-mail
            C.gerais_do_formulario(dict(f, PAINEL_DOMINIO="painel.itabuna.exemplo", LETSENCRYPT_EMAIL=""), base, chaves)
        with self.assertRaises(C.ErroConfig):                           # arquivo próprio sem os caminhos
            C.gerais_do_formulario(dict(f, PAINEL_DOMINIO="painel.itabuna.exemplo", PAINEL_SSL="arquivo"), base, chaves)
        cfg = C.gerais_do_formulario(dict(f, PAINEL_DOMINIO="https://Painel.Itabuna.exemplo/"), base, chaves)
        self.assertEqual((cfg["PAINEL_EXTERNO"], cfg["PAINEL_DOMINIO"]), ("1", "painel.itabuna.exemplo"))
        d = {x[0]: x for x in C.diferencas(base, cfg)}
        self.assertTrue(d["PAINEL_EXTERNO"][4] and d["PAINEL_DOMINIO"][4])   # muda o acesso: pede confirmação
        self.assertEqual(d["PAINEL_DOMINIO"][1], "Painel: domínio")
        # desligado: só as redes liberadas; um domínio que já existia fica (HTTPS só para elas)
        cfg = C.gerais_do_formulario({"LETSENCRYPT_EMAIL": "ti@exemplo.org", "PAINEL_DOMINIO": "painel.itabuna.exemplo"},
                                     base, chaves)
        self.assertEqual((cfg["PAINEL_EXTERNO"], cfg["PAINEL_DOMINIO"]), ("0", "painel.itabuna.exemplo"))
        # pela lista fechada: o acesso de fora sim; portas e o resto do painel, só no .env
        executor.conteudo_config("PAINEL_EXTERNO=1\nPAINEL_DOMINIO=painel.a.b\nPAINEL_SSL=arquivo\n"
                                 "PAINEL_SSL_CERT=/etc/ssl/a.pem\nPAINEL_SSL_KEY=/etc/ssl/a.key\n")
        for t in ("PAINEL_PORTA=1", "PAINEL_PORTA_REDE=8091", "PAINEL_2FA=0", "PAINEL_DADOS=/tmp", "PAINEL_DOMINIOX=a"):
            with self.assertRaises(executor.ErroAcao, msg=t):
                executor.conteudo_config(t)

    def test_painel_rele_o_dominio_do_nginx(self):
        d = tempfile.mkdtemp()
        try:
            os.makedirs(os.path.join(d, "painel"))
            painel = type("P", (), {})()
            painel.cfg = web.Config({"PAINEL_DADOS": d, "PAINEL_CONF_DIR": d, "PAINEL_DOMINIO": "antigo.exemplo"})
            self.assertEqual(web._dominios_painel(painel), [])            # sem painel.conf: sem domínio próprio
            with open(os.path.join(d, "painel", "painel.conf"), "w", encoding="utf-8") as f:
                f.write("server {\n    listen 80;\n    server_name painel.novo.exemplo;\n}\nserver {\n    server_name painel.novo.exemplo;\n}\n")
            painel._doms_cache = None
            self.assertEqual(web._dominios_painel(painel), ["painel.novo.exemplo"])   # o domínio novo, sem reiniciar
        finally:
            import shutil
            shutil.rmtree(d, ignore_errors=True)

    def test_conteudo_so_chaves_do_painel(self):
        executor.conteudo_config("ESUS_DOMINIO=a.b\nHTTP2=1\n")
        for t in ("INSPECAO_PORTA=1", "CONF_DIR=/etc", "PAINEL=0", "TITULO=a$(id)", "HTTP2=1\nHTTP2=0", "lixo"):
            with self.assertRaises(executor.ErroAcao, msg=t):
                executor.conteudo_config(t)


@unittest.skipUnless(executor.Simulado._bash(), "sem bash: o gerador não roda aqui")
class Fluxo(unittest.TestCase):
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
        contas.criar_admin(web.Handler.painel.banco, "admin", SENHA, "teste")
        cls.cl = Cliente(cls.srv.server_address[1])
        cls.cl.entrar()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        paginas.DEMO = False
        cls.dir.cleanup()

    def post(self, caminho, dados):
        cs = self.cl.csrf(self.cl.req("GET", "/").texto)
        r = self.cl.req("POST", caminho, dict(dados, csrf=cs))
        return self.cl.req("GET", r.headers["Location"]).texto if r.status == 303 else r.texto

    def test_painel_de_fora_exige_2fa_de_quem_liga(self):
        t = self.cl.req("GET", "/config/rede").texto
        self.assertIn("Acesso ao painel de fora (pela internet)", t)
        f = {"IPS_LIBERADOS": "192.168.10.0/24", "LETSENCRYPT_EMAIL": "ti@exemplo.org", "APENAS_DOMINIO": "1",
             "PAINEL_EXTERNO": "1", "PAINEL_DOMINIO": "painel.itabuna.exemplo", "PAINEL_SSL": "letsencrypt"}
        t = self.post("/config/rede", f)
        self.assertIn("ligue a verificação em duas etapas", t)      # sem 2FA, quem liga ficaria trancado fora
        t = self.post("/config/rede", dict(f, PAINEL_DOMINIO=""))
        self.assertIn("informe o domínio do painel", t)

    def test_salvar_revisar_aplicar_confirmar(self):
        t = self.cl.req("GET", "/config/hosts").texto
        self.assertIn("esus.itabuna.exemplo", t)
        t = self.post("/config/hosts/salvar", HOST)
        self.assertIn("salvo no rascunho", t)
        self.assertIn("ainda não aplicadas", t)
        t = self.post("/config/hosts/salvar", dict(HOST, prefixo="NOVO", dominio="x"))
        self.assertIn("Domínio inválido", t)
        t = self.cl.req("GET", "/config/aplicar").texto
        self.assertIn("Host REGULA: domínio", t)
        self.assertIn("2 minutos", t)                    # host novo: pede confirmação
        t = self.post("/config/aplicar", {})
        ident = re.search(r'name="id" value="([0-9]{14})"', t)
        self.assertTrue(ident, t[-600:])
        self.assertIn("data-contagem", t)
        self.assertIn("REGULA", self.cl.req("GET", "/sistemas").texto)   # gerado e instalado (demonstração)
        t = self.post("/config/confirmar", {"id": ident.group(1)})
        self.assertIn("mantida", t)
        self.assertIn("Nenhuma alteração esperando", self.cl.req("GET", "/config/aplicar").texto)
        # configuração inválida para o gerador: recusada, nada muda
        t = self.post("/config/hosts/salvar", dict(HOST, prefixo="DUPLO", dominio="esus.itabuna.exemplo"))
        self.assertIn("já é do host", t)                 # domínio repetido: o painel recusa já no formulário
        self.post("/config/hosts/salvar", dict(HOST, prefixo="DUPLO", dominio="duplo.itabuna.exemplo", porta_externa="9000",
                                               porta_interna="9000", endereco="127.0.0.1"))
        t = self.post("/config/aplicar", {})
        self.assertIn("não passou na validação", t)
        self.post("/config/descartar", {})
        # aplicada e desfeita: as alterações não se perdem, voltam ao rascunho
        self.post("/config/hosts/salvar", dict(HOST, prefixo="VOLTA", dominio="volta.itabuna.exemplo", porta_interna="9100"))
        t = self.post("/config/aplicar", {})
        ident = re.search(r'name="id" value="([0-9]{14})"', t).group(1)
        t = self.post("/config/reverter", {"id": ident})
        self.assertIn("continuam no rascunho", t)
        self.assertIn("volta.itabuna.exemplo", self.cl.req("GET", "/config/aplicar").texto)
        self.post("/config/descartar", {})
        # histórico: voltar ao que era antes de uma aplicação antiga
        t = self.cl.req("GET", "/config/aplicar").texto
        self.assertIn("Histórico de aplicações", t)
        ids = re.findall(r'action="/config/historico/voltar".*?name="id" value="([0-9]{14})"', t)
        self.assertTrue(ids)
        t = self.post("/config/historico/voltar", {"id": ids[-1]})
        self.assertIn("antes dessa aplicação", t)
        # pré-visualização da página de bloqueio: a página do visitante, só com o estilo dela
        r = self.cl.req("GET", "/config/pagina/previa")
        self.assertEqual(r.status, 200)
        self.assertIn("style-src 'unsafe-inline'", r.headers["Content-Security-Policy"])
        self.assertNotIn("script-src", r.headers["Content-Security-Policy"])
        self.assertIn("exemplo-de-id", r.texto)
        self.assertIn("Ver a página de bloqueio", self.cl.req("GET", "/config/pagina").texto)
        aud = self.cl.req("GET", "/auditoria").texto
        self.assertIn("config-aplicar", aud)
        self.assertIn("config-confirmar", aud)


if __name__ == "__main__":
    unittest.main()
