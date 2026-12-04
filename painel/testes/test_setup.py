"""Tela /setup: o primeiro administrador criado pelo navegador com a chave de instalação."""
import io
import json
import os
import re
import sys
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stdout, redirect_stderr

sys.path.insert(0, os.path.dirname(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import auditoria, cli, contas, setup, web  # noqa: E402
from test_web import SENHA, Cliente  # noqa: E402


class Setup(unittest.TestCase):
    """Os testes rodam em ordem (nomes numerados): o último cria o administrador de vez."""

    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        cls.dados = cls.dir.name
        cfg = web.Config({"PAINEL_DADOS": cls.dados, "PAINEL_PORTA": "0"})
        pronto = threading.Event()

        def guardar(srv):
            cls.srv = srv
            pronto.set()
        threading.Thread(target=web.servir, args=(cfg, guardar), daemon=True).start()
        pronto.wait(10)
        cls.porta = cls.srv.server_address[1]
        cls.b = web.Handler.painel.banco

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.dir.cleanup()

    def cli(self, *args):
        velho = os.environ.get("PAINEL_DADOS")
        os.environ["PAINEL_DADOS"] = self.dados
        out, err = io.StringIO(), io.StringIO()
        try:
            with redirect_stdout(out), redirect_stderr(err):
                rc = cli.principal(list(args))
        finally:
            if velho is None:
                os.environ.pop("PAINEL_DADOS", None)
            else:
                os.environ["PAINEL_DADOS"] = velho
        return rc, out.getvalue() + err.getvalue()

    def enviar(self, cl, chave, senha=SENHA, senha2=None, login="admin"):
        r = cl.req("GET", "/setup")
        self.assertEqual(r.status, 200)
        pre = re.search(r'name="pre" value="([0-9a-f]+)"', r.texto).group(1)
        return cl.req("POST", "/setup", {"pre": pre, "chave": chave, "login": login, "senha": senha,
                                         "senha2": senha if senha2 is None else senha2})

    def test_1_sem_chave_nao_existe(self):
        setup.apagar(self.dados)
        cl = Cliente(self.porta)
        r = cl.req("GET", "/setup")                               # sem chave e sem administrador, de dentro:
        self.assertEqual(r.status, 200)                           # explica como gerar outra (sem formulário)
        self.assertIn("Painel: nova chave de instalação", r.texto)
        self.assertIn("acesso-restrito painel setup", r.texto)
        self.assertNotIn('name="chave"', r.texto)
        self.assertEqual(cl.req("GET", "/login").headers["Location"], "/setup")   # sem conta: não há login a fazer
        self.assertEqual(Cliente(self.porta, fora="198.51.100.7").req("GET", "/setup").status, 404)   # de fora: nada

    def test_2_chave_abre_a_tela_so_de_dentro(self):
        rc, out = self.cli("setup")
        self.assertEqual(rc, 0, out)
        chave = re.search(r"CHAVE DE INSTALAÇÃO: (\S+)", out).group(1)
        self.assertRegex(chave, r"^([A-Za-z0-9]{5}-){4}[A-Za-z0-9]{5}$")
        self.assertIn(f"/setup#chave={chave}", out)              # no endereço, depois do "#"
        with open(os.path.join(self.dados, setup.ARQUIVO), encoding="utf-8") as f:
            conteudo = f.read()
        self.assertNotIn(chave, conteudo)                          # o arquivo guarda só o hash
        cl = Cliente(self.porta)
        r = cl.req("GET", "/login")
        self.assertEqual((r.status, r.headers["Location"]), (303, "/setup"))   # recém-instalado: vai ao setup
        r = cl.req("GET", "/setup")
        self.assertEqual(r.status, 200)
        self.assertIn("data-chave-setup", r.texto)
        self.assertNotRegex(r.texto, r"<script(?![^>]*\bsrc=)")
        # de fora da rede interna (pelo nginx do domínio): a tela não existe
        self.assertEqual(Cliente(self.porta, fora="198.51.100.7").req("GET", "/setup").status, 404)
        self.assertEqual(Cliente(self.porta, fora="198.51.100.7").req("GET", "/login").status, 200)
        # pelo nginx, de dentro da rede: abre
        dentro = Cliente(self.porta, fora="192.168.0.10")
        self.assertEqual(dentro.req("GET", "/setup", cab={"X-AR-Interna": "1"}).status, 200)
        # cabeçalhos de proxy sem o segredo: vale como de fora
        self.assertIn(Cliente(self.porta).req("GET", "/setup", cab={"X-AR-Interna": "1", "X-Real-IP": "10.0.0.1"}).status,
                      (403, 404))

    def test_3_erros_nao_criam_nada(self):
        chave = setup.gerar(self.dados)
        cl = Cliente(self.porta)
        r = self.enviar(cl, "AAAAA-BBBBB-CCCCC-DDDDD-EEEEE")
        self.assertEqual(r.status, 403)
        self.assertIn("Chave de instalação incorreta", r.texto)
        r = self.enviar(cl, chave, senha2=SENHA + "x")
        self.assertEqual(r.status, 400)
        self.assertIn("não são iguais", r.texto)
        r = self.enviar(cl, chave, senha="curta", senha2="curta")
        self.assertEqual(r.status, 400)
        self.assertIsNone(contas.admin(self.b))
        self.assertTrue(setup.pendente(self.dados))                # erro de senha não gasta a chave
        # sem o token "pre" (cookie + formulário): recusado
        self.assertEqual(cl.req("POST", "/setup", {"chave": chave, "login": "admin", "senha": SENHA, "senha2": SENHA}).status, 403)
        # de outra origem: recusado
        r = cl.req("GET", "/setup")
        pre = re.search(r'name="pre" value="([0-9a-f]+)"', r.texto).group(1)
        self.assertEqual(cl.req("POST", "/setup", {"pre": pre, "chave": chave, "login": "a", "senha": SENHA, "senha2": SENHA},
                                origem="https://mal.exemplo").status, 403)
        self.assertIsNone(contas.admin(self.b))

    def test_4_vencida_e_tentativas_demais(self):
        setup.gerar(self.dados, validade=-1)
        r = Cliente(self.porta).req("GET", "/setup")              # vencida: mostra como gerar outra
        self.assertEqual(r.status, 200)
        self.assertIn("24 horas", r.texto)
        self.assertFalse(os.path.exists(os.path.join(self.dados, setup.ARQUIVO)))
        setup.gerar(self.dados)
        for _ in range(setup.ERROS_MAX - 1):
            self.assertFalse(setup.conferir(self.dados, "errada"))
        self.assertTrue(setup.pendente(self.dados))
        self.assertFalse(setup.conferir(self.dados, "errada"))
        self.assertFalse(setup.pendente(self.dados))              # 10º erro: a chave some
        # gerar de novo invalida a anterior
        a = setup.gerar(self.dados)
        b = setup.gerar(self.dados)
        self.assertFalse(setup.conferir(self.dados, a))
        self.assertTrue(setup.conferir(self.dados, " " + b[:12] + " " + b[12:] + "\n"))   # espaços e quebras: ignorados

    def test_5_cria_o_administrador_e_entra(self):
        chave = setup.gerar(self.dados)
        cl = Cliente(self.porta)
        r = self.enviar(cl, chave, login="gestor.ti")
        self.assertEqual((r.status, r.headers["Location"]), (303, "/"))
        r = cl.req("GET", "/")
        self.assertEqual(r.status, 200)
        self.assertIn("Administrador criado", r.texto)
        a = contas.admin(self.b)
        self.assertEqual((a["login"], a["trocar_senha"]), ("gestor.ti", 0))
        self.assertFalse(os.path.exists(os.path.join(self.dados, setup.ARQUIVO)))   # chave gasta
        # depois: a tela some, mesmo com a chave antiga; e não dá para gerar outra
        self.assertEqual(Cliente(self.porta).req("GET", "/setup").status, 404)
        setup.gerar(self.dados)   # mesmo que alguém grave uma chave nova no disco
        self.assertEqual(Cliente(self.porta).req("GET", "/setup").status, 404)
        setup.apagar(self.dados)
        rc, out = self.cli("setup")
        self.assertEqual(rc, 1)
        self.assertIn("já tem um administrador", out)
        # o login normal funciona e a auditoria registrou (sem a chave)
        self.assertEqual(Cliente(self.porta).entrar("gestor.ti").status, 303)
        acoes = [r["acao"] for r in self.b.todos("SELECT acao FROM auditoria")]
        self.assertIn("setup", acoes)
        self.assertNotIn(chave, json.dumps([dict(r) for r in self.b.todos("SELECT * FROM auditoria")]))
        self.assertTrue(auditoria.conferir(self.b)[0])

    def test_6_arquivo_para_o_instalador(self):
        # com administrador já criado, o --arquivo também recusa (não sobra chave em lugar nenhum)
        arq = os.path.join(self.dados, "saida.txt")
        rc, _ = self.cli("setup", "--arquivo", arq)
        self.assertEqual(rc, 1)
        self.assertFalse(os.path.exists(arq))


class SetupArquivo(unittest.TestCase):
    def test_arquivo(self):
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as d:
            velho = os.environ.get("PAINEL_DADOS")
            os.environ["PAINEL_DADOS"] = d
            try:
                arq = os.path.join(d, "acesso.txt")
                with redirect_stdout(io.StringIO()):
                    self.assertEqual(cli.principal(["setup", "--arquivo", arq]), 0)
                with open(arq, encoding="utf-8") as f:
                    linha = f.read().strip()
                self.assertRegex(linha, r"^CHAVE=([A-Za-z0-9]{5}-){4}[A-Za-z0-9]{5}$")
                self.assertTrue(setup.conferir(d, linha[6:]))
                with open(os.path.join(d, setup.ARQUIVO), encoding="utf-8") as f:
                    self.assertGreater(json.load(f)["expira"], time.time() + 23 * 3600)
            finally:
                if velho is None:
                    os.environ.pop("PAINEL_DADOS", None)
                else:
                    os.environ["PAINEL_DADOS"] = velho


if __name__ == "__main__":
    unittest.main()
