"""Origem dos acessos: país de cada IP (paises.db) e o resumo do registro de acessos."""
import os
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import origem  # noqa: E402


class Origem(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        origem.criar_demonstracao(self.d.name)
        self.p = origem.Paises(os.path.join(self.d.name, "listas", "paises.db"))

    def tearDown(self):
        self.d.cleanup()

    def test_pais_por_ip(self):
        self.assertTrue(self.p.disponivel())
        for ip, cc in [("198.51.100.7", "BR"), ("45.155.205.31", "RU"), ("61.177.172.100", "CN"), ("8.8.8.8", "--"),
                       ("192.168.0.5", "LO"), ("127.0.0.1", "LO"), ("abc", "--"), ("185.220.101.255", "DE")]:
            self.assertEqual(self.p.pais(ip), cc, ip)
        self.assertEqual(origem.nome_pais("RU"), "Rússia")
        self.assertFalse(origem.Paises(os.path.join(self.d.name, "nao-existe.db")).disponivel())

    def test_hora_do_registro(self):
        # o mesmo instante em fusos diferentes
        self.assertEqual(origem._quando("02/Dec/2026:19:24:01 -0300"), origem._quando("02/Dec/2026:22:24:01 +0000"))
        self.assertEqual(origem._quando("02/Dec/2026:22:24:01 +0000"), 1796250241)
        self.assertEqual(origem._quando("lixo"), 0)

    def test_resumo(self):
        log = os.path.join(self.d.name, "acesso-restrito-access.log")
        r3 = origem.resumo(log, self.p, 72)
        r24 = origem.resumo(log, self.p, 24)
        self.assertGreater(r3["total"], r24["total"])
        self.assertEqual(r3["paises"][0]["cc"], "BR")               # a maioria vem do Brasil
        ru = next(p for p in r3["paises"] if p["cc"] == "RU")
        self.assertGreater(ru["geo"] + ru["lista"], 0)                 # russos barrados
        br = next(p for p in r3["paises"] if p["cc"] == "BR")
        self.assertEqual(br["geo"], 0)                                 # brasileiros nunca barrados por país
        self.assertEqual(sum(p["acessos"] for p in r3["paises"]), r3["total"])
        self.assertEqual(origem.resumo(os.path.join(self.d.name, "nada.log"), self.p, 24)["total"], 0)

    def test_ipinfo_sem_token_ou_ip_privado(self):
        self.assertIsNone(origem.ipinfo("8.8.8.8", ""))
        self.assertIsNone(origem.ipinfo("192.168.0.1", "token"))


if __name__ == "__main__":
    unittest.main()
