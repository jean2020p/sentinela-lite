"""Tela Backups: sistemas como estavam originalmente, configurações guardadas, o Sentinela e a migração.

Usa o executor de demonstração (as pastas de backup viram um arquivo JSON)."""
import http.client
import os
import shutil
import sqlite3
import sys
import tempfile
import threading
import unittest

sys.path.insert(0, os.path.dirname(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import contas, executor, implantar, paginas, web  # noqa: E402
from test_web import SENHA, Cliente  # noqa: E402

DETECTADO = ("ESUS_ENCONTRADO=1\nESUS_PASTA=/opt/e-SUS/webserver\nESUS_SERVICO=e-SUS-PEC\nESUS_EXECUTANDO=1\nESUS_SSL=1\n"
             "ESUS_PORTA=443\nESUS_PORTA_PROXY=8080\nESUS_PRONTO=0\nESUS_AJUSTADO=0\nESUS_BACKUP=\nSAIS_ENCONTRADO=0\n")


class Backups(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.conf = os.path.join(cls.dir, "conf")
        os.makedirs(os.path.join(cls.conf, "listas"))
        for f in ("zonas.conf", "bloqueados.conf", "zonas-dinamicas.conf"):
            open(os.path.join(cls.conf, "listas", f), "w").close()
        with open(os.path.join(cls.conf, "sentinela.env"), "w", encoding="utf-8", newline="\n") as f:
            f.write("IPS_LIBERADOS=192.168.10.0/24\nPAINEL=1\nSISTEMAS=ESUS\nESUS_ATIVO=0\n")
        with open(os.path.join(cls.conf, "sistemas-detectados.env"), "w", encoding="utf-8", newline="\n") as f:
            f.write(DETECTADO)
        dados = os.path.join(cls.dir, "dados")
        os.makedirs(dados)
        cfg = web.Config({"PAINEL_DADOS": dados, "PAINEL_PORTA": "0", "PAINEL_EXECUTOR": "simulado", "PAINEL_CONF_DIR": cls.conf,
                          "PAINEL_HORA_OFICIAL": "0"})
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
        implantar._cache["lista"] = None   # a detecção fica em memória por 30 s: não vaza para outros testes
        paginas.DEMO = False
        shutil.rmtree(cls.dir, ignore_errors=True)

    def csrf(self):
        return self.cl.csrf(self.cl.req("GET", "/backups").texto)

    def post(self, caminho, dados):
        r = self.cl.req("POST", caminho, dict(dados, csrf=self.csrf()))
        return self.cl.req("GET", r.headers["Location"]).texto if r.status == 303 else r.texto

    def multipart(self, caminho, campos, arquivo):
        lim = "----sentinela-teste"
        partes = b""
        for k, v in dict(campos, csrf=self.csrf()).items():
            partes += f'--{lim}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode()
        partes += (f'--{lim}\r\nContent-Disposition: form-data; name="pacote"; filename="p.slmig"\r\n'
                   f'Content-Type: application/octet-stream\r\n\r\n').encode() + arquivo + f"\r\n--{lim}--\r\n".encode()
        porta = self.cl.porta
        c = http.client.HTTPConnection("127.0.0.1", porta, timeout=20)
        c.request("POST", caminho, body=partes, headers={
            "Host": f"127.0.0.1:{porta}", "Origin": f"http://127.0.0.1:{porta}",
            "Content-Type": f"multipart/form-data; boundary={lim}",
            "Cookie": "; ".join(f"{k}={v}" for k, v in self.cl.cookies.items())})
        r = c.getresponse()
        r.read()
        c.close()
        return self.cl.req("GET", r.getheader("Location")).texto if r.status == 303 else str(r.status)

    def exportar(self, senha="pacote-forte-123", senha2=None, conta=SENHA):
        return self.cl.req("POST", "/backups/exportar", {"senha": senha, "senha2": senha2 or senha, "senha_conta": conta,
                                                          "csrf": self.csrf()})

    def test_1_tres_partes_separadas(self):
        t = self.cl.req("GET", "/backups").texto
        self.assertIn("1. Sistemas: como estavam ANTES do Sentinela (original)", t)
        self.assertIn("2. Sistemas: configurações guardadas depois", t)
        self.assertIn("3. Sentinela Lite (esta proteção)", t)
        self.assertIn("4. Migrar para outro servidor", t)
        self.assertIn("HTTPS próprio: sim; porta 443", t)              # como o e-SUS estava originalmente
        self.assertIn("Guardado na instalação do Sentinela", t)
        self.assertIn("Guardar a configuração atual do e-SUS PEC", t)   # o e-SUS foi encontrado neste servidor
        self.assertIn('href="/backups"', t)                             # no menu

    def test_2_guardar_o_sentinela(self):
        t = self.post("/backups/guardar", {"sistema": "sentinela"})
        self.assertIn("Configuração atual do Sentinela Lite guardada", t)
        self.assertIn("Guardado a pedido", t)
        self.assertIn("conta(s) do painel", t)

    def test_3_restaurar_o_original_do_esus(self):
        t = self.post("/backups/restaurar", {"sistema": "esus", "nome": "original"})
        self.assertIn("e-SUS PEC restaurado", t)
        self.assertIn("Antes de restaurar outro backup", t)              # o estado de antes ficou guardado

    def test_4_nome_de_backup_invalido_e_recusado(self):
        t = self.post("/backups/restaurar", {"sistema": "esus", "nome": "../etc"})
        self.assertIn("backup inválido", t)
        with self.assertRaises(executor.ErroAcao):
            executor.montar("backups-restaurar", {"sistema": "outro", "nome": "original"})
        with self.assertRaises(executor.ErroAcao):
            executor.montar("backups-exportar", {"senha": "curta"})

    def test_5_exportar_pede_a_senha_da_conta(self):
        r = self.exportar(conta="errada")
        self.assertEqual(r.status, 303)
        self.assertIn("Sua senha do painel não confere", self.cl.req("GET", "/backups").texto)
        r = self.exportar(senha2="outra-senha-123")
        self.assertIn("não são iguais", self.cl.req("GET", r.headers["Location"]).texto)

    def test_6_exportar_e_importar(self):
        r = self.exportar()
        self.assertEqual(r.status, 200)
        self.assertIn("attachment", r.headers["Content-Disposition"])
        self.assertIn(".slmig", r.headers["Content-Disposition"])
        pacote = r.texto.encode("utf-8")
        self.assertTrue(pacote.startswith(executor.PACOTE_CABECALHO))
        t = self.multipart("/backups/importar", {"senha": "senha-errada-1", "senha_conta": SENHA}, pacote)
        self.assertIn("senha errada", t)
        t = self.multipart("/backups/importar", {"senha": "pacote-forte-123", "senha_conta": SENHA}, pacote)
        self.assertIn("a restauração do Sentinela começou", t)
        self.assertIn("veio do servidor demonstracao", t)
        self.assertIn("Última restauração do Sentinela concluída", t)

    def test_7_arquivo_que_nao_e_pacote(self):
        t = self.multipart("/backups/importar", {"senha": "pacote-forte-123", "senha_conta": SENHA}, b"PK\x03\x04qualquer")
        self.assertIn("não é um pacote de migração", t)


class TrocaDoBanco(unittest.TestCase):
    def test_banco_restaurado_entra_e_o_atual_fica_guardado(self):
        d = tempfile.mkdtemp()
        try:
            for nome, valor in (("painel.db", "atual"), ("restaurar/painel.db", "restaurado")):
                os.makedirs(os.path.dirname(os.path.join(d, nome)), exist_ok=True)
                c = sqlite3.connect(os.path.join(d, nome))
                c.execute("create table x (v text)")
                c.execute("insert into x values (?)", (valor,))
                c.commit()
                c.close()
            web._trocar_banco_restaurado(d)
            c = sqlite3.connect(os.path.join(d, "painel.db"))
            self.assertEqual(c.execute("select v from x").fetchone()[0], "restaurado")
            c.close()
            self.assertFalse(os.path.exists(os.path.join(d, "restaurar")))
            guardado = [n for n in os.listdir(d) if n.startswith("antes-de-restaurar-")]
            self.assertEqual(len(guardado), 1)
            self.assertTrue(os.path.isfile(os.path.join(d, guardado[0], "painel.db")))
        finally:
            shutil.rmtree(d, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
