"""Assistente de implantação: instalação nova (sem nenhum sistema) -> primeiro sistema pelo navegador.

Usa o executor de demonstração, que valida e "instala" com o gerador de verdade quando há bash."""
import os
import re
import shutil
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import contas, executor, implantar, paginas, web  # noqa: E402
from test_web import SENHA, Cliente  # noqa: E402

TEM_GERADOR = bool(executor.Simulado("")._bash())

# o .env que o instalador cria numa instalação nova: só a rede local e o painel; o e-SUS desligado
ENV_NOVO = "IPS_LIBERADOS=192.168.10.0/24\nPAINEL=1\nSISTEMAS=ESUS\nESUS_ATIVO=0\nESUS_DOMINIO=\nSAIS_ATIVO=0\n"
# o que a detecção achou neste servidor: e-SUS com HTTPS próprio na 443 (precisa de ajuste); sem SAIS
DETECTADO = ("ESUS_ENCONTRADO=1\nESUS_PASTA=C:/Program Files/e-SUS/webserver\nESUS_SERVICO=e-SUS-PEC\nESUS_EXECUTANDO=1\n"
             "ESUS_SSL=1\nESUS_DOMINIO=esus.itabuna.exemplo\nESUS_PORTA=443\nESUS_PORTA_PROXY=8080\nESUS_PRONTO=0\n"
             "ESUS_AJUSTADO=0\nESUS_BACKUP=C:/ProgramData/nginx-acesso-restrito-ip/esus/20261203-deteccao\nSAIS_ENCONTRADO=0\n")
ESUS = {"tipo": "esus", "dominio": "esus.itabuna.exemplo", "protocolo": "http", "endereco": "127.0.0.1",
        "porta_interna": "1", "ssl": "letsencrypt", "email": "ti@itabuna.exemplo",
        "ips": "203.0.113.10, 192.168.10.0/24", "municipio": "Itabuna", "setor": "Secretaria Municipal de Saúde"}


class Implantar(unittest.TestCase):
    """Em ordem (nomes numerados): do servidor vazio ao segundo sistema."""

    @classmethod
    def setUpClass(cls):
        implantar._cache["lista"] = None   # detecção de outro teste ainda em memória
        cls.dir = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        cls.conf = os.path.join(cls.dir.name, "conf")
        os.makedirs(os.path.join(cls.conf, "listas"))
        os.makedirs(os.path.join(cls.conf, "sistemas"))
        for f in ("zonas.conf", "bloqueados.conf", "zonas-dinamicas.conf"):
            open(os.path.join(cls.conf, "listas", f), "w").close()
        with open(os.path.join(cls.conf, "sentinela.env"), "w", encoding="utf-8", newline="\n") as f:
            f.write(ENV_NOVO)
        with open(os.path.join(cls.conf, "sistemas-detectados.env"), "w", encoding="utf-8", newline="\n") as f:
            f.write(DETECTADO)
        dados = os.path.join(cls.dir.name, "dados")
        os.makedirs(dados)
        cfg = web.Config({"PAINEL_DADOS": dados, "PAINEL_PORTA": "0", "PAINEL_EXECUTOR": "simulado", "PAINEL_CONF_DIR": cls.conf})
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
        shutil.rmtree(cls.dir.name, ignore_errors=True)

    def post(self, caminho, dados):
        cs = self.cl.csrf(self.cl.req("GET", "/").texto)
        r = self.cl.req("POST", caminho, dict(dados, csrf=cs))
        return self.cl.req("GET", r.headers["Location"]).texto if r.status == 303 else r.texto

    def test_1_servidor_vazio_convida_a_implantar(self):
        t = self.cl.req("GET", "/").texto
        self.assertIn("Nenhum sistema configurado ainda", t)
        self.assertIn("20261203-deteccao", t)                       # o backup feito na instalação
        self.assertIn('href="/implantar"', t)
        r = self.cl.req("GET", "/implantar")
        self.assertEqual(r.status, 200)
        self.assertIn("Implantar o primeiro sistema", r.texto)
        self.assertIn('value="esus" selected', r.texto)          # o e-SUS já vem escolhido
        self.assertIn("Página de bloqueio", r.texto)               # só no primeiro sistema
        self.assertIn("192.168.10.0/24", r.texto)                  # rede interna atual, já preenchida
        self.assertIn("e-SUS PEC encontrado neste servidor", r.texto)
        self.assertIn("HTTPS próprio na porta 443", r.texto)
        self.assertIn("Nada foi alterado", r.texto)
        self.assertIn("Ajustar para mim", r.texto)
        self.assertIn("Prefiro fazer à mão", r.texto)
        self.assertIn('value="esus.itabuna.exemplo"', r.texto)     # domínio do certificado do e-SUS, já preenchido

    def test_2_validacao(self):
        t = self.post("/implantar", dict(ESUS, email=""))
        self.assertIn("Informe o e-mail", t)
        t = self.post("/implantar", dict(ESUS, dominio="https://x"))
        self.assertIn("Domínio inválido", t)
        t = self.post("/implantar", dict(ESUS, ips=""))
        self.assertIn("informe pelo menos um IP", t)
        t = self.post("/implantar", dict(ESUS, tipo="outro", prefixo="ORG"))
        self.assertIn("reservado", t)
        self.assertNotIn("ainda não aplicadas", self.cl.req("GET", "/config/hosts").texto)   # nada foi ao rascunho

    def test_2b_e_sus_local_precisa_de_ajuste_antes(self):
        t = self.post("/implantar", dict(ESUS, mesmo_assim="1"))
        self.assertIn("ainda não está pronto para ficar atrás da proxy", t)
        self.assertNotIn("ainda não aplicadas", self.cl.req("GET", "/config/hosts").texto)
        t = self.post("/implantar/ajustar", {"sistema": "esus"})
        self.assertIn("e-SUS PEC ajustado", t)
        self.assertIn("Pronto para ficar atrás da proxy", t)
        self.assertIn("Desfazer o ajuste", t)
        self.assertIn("http://127.0.0.1:8080", t)
        self.assertIn('href="/implantar?sistema=esus"', t)

    def test_3_avisos_e_rascunho(self):
        # domínio de exemplo (não resolve) e porta 1 (nada responde): avisa, não grava
        t = self.post("/implantar", ESUS)
        self.assertIn("Confira antes de seguir", t)
        self.assertIn("não foi encontrado (DNS)", t)
        self.assertIn("não respondeu em http://127.0.0.1:1", t)
        self.assertIn('name="mesmo_assim" value="1"', t)
        # clicou de novo: segue para a revisão
        t = self.post("/implantar", dict(ESUS, mesmo_assim="1"))
        self.assertIn("pronto para aplicar", t)
        self.assertIn("esus.itabuna.exemplo", t)
        self.assertIn("Prefeitura Municipal de Itabuna", t)
        self.assertIn("203.0.113.10", t)

    @unittest.skipUnless(TEM_GERADOR, "sem bash: o gerador não roda aqui")
    def test_4_aplica_e_o_sistema_passa_a_valer(self):
        t = self.post("/config/aplicar", {})
        ident = re.search(r'name="id" value="([0-9]{14})"', t)
        self.assertTrue(ident, t[-800:])
        self.post("/config/confirmar", {"id": ident.group(1)})
        self.assertIn("esus.itabuna.exemplo", self.cl.req("GET", "/sistemas").texto)
        self.assertNotIn("Nenhum sistema protegido ainda", self.cl.req("GET", "/").texto)
        with open(os.path.join(self.conf, "painel.env"), encoding="utf-8") as f:
            penv = f.read()
        for linha in ("ESUS_ATIVO=1", "ESUS_DOMINIO=esus.itabuna.exemplo", "ESUS_ROTAS_RESTRITAS=/reset",
                      "ESUS_PROTEGER_GRAPHQL_RESET=1", "LETSENCRYPT_EMAIL=ti@itabuna.exemplo"):
            self.assertIn(linha, penv)
        # segundo sistema: o e-SUS já não aparece como opção, e a página de bloqueio não é perguntada de novo
        r = self.cl.req("GET", "/implantar")
        self.assertIn("Implantar um sistema", r.texto)
        self.assertNotIn('<option value="esus"', r.texto)
        self.assertIn("Protegido pela proxy", r.texto)               # o quadro do e-SUS: sem ajustar/desfazer/implantar
        self.assertNotIn("Desfazer o ajuste", r.texto)
        self.assertNotIn("Página de bloqueio</legend>", r.texto)
        t = self.post("/implantar", dict(ESUS, mesmo_assim="1"))
        self.assertIn("já está implantado", t)
        t = self.post("/implantar", dict(ESUS, tipo="outro", prefixo="SAIS", nome="SAIS Relatórios",
                                         dominio="sais.itabuna.exemplo", porta_interna="3000", mesmo_assim="1"))
        self.assertIn("SAIS Relatórios (sais.itabuna.exemplo) pronto para aplicar", t)
        self.post("/config/descartar", {})

    def test_5_https_do_painel_no_primeiro_passo(self):
        # primeiro passo da configuração inicial: HTTPS do painel com domínio próprio, ou deixar para depois
        r = self.cl.req("GET", "/implantar/acesso")
        self.assertEqual(r.status, 200)
        self.assertIn("HTTPS do painel com domínio próprio", r.texto)
        self.assertIn("Deixar para depois", r.texto)
        t = self.post("/implantar/acesso", {"escolha": "depois"})
        self.assertIn("fica para depois", t)
        self.assertIn("Implantar um sistema", t)                        # segue para o sistema
        t = self.post("/implantar/acesso", {"escolha": "habilitar", "PAINEL_DOMINIO": "", "LETSENCRYPT_EMAIL": "ti@itabuna.exemplo"})
        self.assertIn("Informe o domínio do painel", t)
        t = self.post("/implantar/acesso", {"escolha": "habilitar", "PAINEL_DOMINIO": "esus.itabuna.exemplo",
                                            "LETSENCRYPT_EMAIL": "ti@itabuna.exemplo"})
        self.assertIn("já é de um sistema protegido", t)                # não pode ser o domínio do e-SUS
        t = self.post("/implantar/acesso", {"escolha": "habilitar", "PAINEL_DOMINIO": "painel.itabuna.exemplo",
                                            "LETSENCRYPT_EMAIL": "ti@itabuna.exemplo", "PAINEL_EXTERNO": "1"})
        self.assertIn("HTTPS do painel em painel.itabuna.exemplo pronto para aplicar", t)
        self.assertIn("acesso de fora fica para depois", t)              # sem 2FA na conta: só para as redes liberadas
        t = self.cl.req("GET", "/config/aplicar").texto
        self.assertIn("Painel: domínio", t)
        self.assertNotIn("Painel: acesso de fora", t)                  # ficou desligado (sem 2FA)
        self.post("/config/descartar", {})


if __name__ == "__main__":
    unittest.main()
