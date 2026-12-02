"""Importar/exportar listas: formatos, validação, limites e prévia."""
import json
import os
import sys
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import listas  # noqa: E402

AGORA = time.mktime(time.strptime("2026-12-02 10:00", "%Y-%m-%d %H:%M"))


class Rede(unittest.TestCase):
    def test_validos_e_normalizacao(self):
        self.assertEqual(listas.rede("198.51.100.7"), ("198.51.100.7", ""))
        self.assertEqual(listas.rede("198.51.100.7/32"), ("198.51.100.7", ""))
        self.assertEqual(listas.rede("10.1.2.3/24"), ("10.1.2.0/24", ""))
        self.assertEqual(listas.rede("2001:DB8::1"), ("2001:db8::1", ""))
        self.assertEqual(listas.rede("127.0.0.5"), ("127.0.0.5", ""))   # outros 127.x podem (testes)

    def test_recusados(self):
        for t, trecho in [("0.0.0.0/0", "/0"), ("10.0.0.0/7", "larga demais"), ("2001::/15", "larga demais"),
                          ("127.0.0.0/30", "próprio servidor"), ("::1", "próprio servidor"), ("abc", "não é"),
                          ("1.2.3.4; }", "não é"), ("224.0.0.1", "reservado"), ("", "não é")]:
            r, p = listas.rede(t)
            self.assertEqual(r, "", t)
            self.assertIn(trecho, p, t)


class Ler(unittest.TestCase):
    def test_json_completo(self):
        d = {"formato": "sentinela-lista", "versao": 1, "tipo": "bloqueio", "lista": "esus",
             "itens": [{"ip": "198.51.100.7", "motivo": "varredura", "expira": "2026-12-31"},
                       {"ip": "203.0.113.0/24", "motivo": "x; }{ [y]"}, {"ip": "0.0.0.0/0"}, {"ip": "198.51.100.7"}]}
        r = listas.ler(json.dumps(d), "lista.json", "bloqueio", agora=AGORA)
        self.assertEqual((r["formato"], r["tipo"], r["lista"]), ("json", "bloqueio", "ESUS"))
        self.assertEqual([i["ip"] for i in r["itens"]], ["198.51.100.7", "203.0.113.0/24"])
        self.assertEqual(r["itens"][1]["motivo"], "x  y")               # sem ; { } [ ]
        self.assertGreater(r["itens"][0]["expira"], AGORA)
        self.assertEqual(len(r["erros"]), 1)
        self.assertIn("repetido", r["avisos"][0][2])

    def test_json_lista_simples_e_tipo_trocado(self):
        r = listas.ler('["1.2.3.4", "5.6.7.0/24"]', agora=AGORA)
        self.assertEqual(len(r["itens"]), 2)
        with self.assertRaises(listas.ErroArquivo):
            listas.ler('{"tipo": "excecao", "itens": []}', tipo_esperado="bloqueio")
        with self.assertRaises(listas.ErroArquivo):
            listas.ler('{"formato": "outro", "itens": []}')
        with self.assertRaises(listas.ErroArquivo):
            listas.ler('{"versao": 2, "itens": []}')
        with self.assertRaises(listas.ErroArquivo):
            listas.ler('{"itens": [1, 2')

    def test_texto(self):
        t = "# comentário\n\n198.51.100.7   # tentativas no /reset\n203.0.113.5/24\nlixo\n198.51.100.8 1;  # formato conf\n"
        r = listas.ler(t, agora=AGORA)
        self.assertEqual(r["formato"], "texto")
        self.assertEqual([i["ip"] for i in r["itens"]], ["198.51.100.7", "203.0.113.0/24", "198.51.100.8"])
        self.assertEqual(r["itens"][0]["motivo"], "tentativas no /reset")
        self.assertEqual(r["erros"][0][0], 5)                                  # número da linha
        self.assertIn("corrigida", r["avisos"][0][2])

    def test_csv_ponto_e_virgula_excel(self):
        t = "﻿IP;Motivo;Expira\r\n198.51.100.7;robô;31/12/2026\r\n198.51.100.9;;2020-01-01\r\n;;\r\n"
        r = listas.ler(t.encode("utf-8"), "lista.csv", agora=AGORA)
        self.assertEqual(r["formato"], "csv")
        self.assertEqual(r["itens"][0]["motivo"], "robô")
        self.assertIn("já passou", r["erros"][0][2])
        self.assertEqual(r["erros"][0][0], 3)
        r = listas.ler("ip,motivo\n1.2.3.4,a\n".encode("latin-1"), agora=AGORA)   # ANSI também
        self.assertEqual(r["formato"], "csv")
        with self.assertRaises(listas.ErroArquivo):
            listas.ler("endereco;motivo\n1.2.3.4;x\n", "a.csv")

    def test_limites(self):
        with self.assertRaises(listas.ErroArquivo):
            listas.ler(b"1.2.3.4\n" * (listas.MAX_BYTES // 8 + 1))
        with self.assertRaises(listas.ErroArquivo):
            listas.ler(json.dumps(["1.2.3.4"] * (listas.MAX_ITENS + 1)))
        with self.assertRaises(listas.ErroArquivo):
            listas.ler(b"\x00\x01binario")


class PreviaEConf(unittest.TestCase):
    def test_previa(self):
        atuais = [{"ip": "198.51.100.7", "motivo": "a", "expira": 0}, {"ip": "203.0.113.0/24", "motivo": "b", "expira": 0},
                  {"ip": "192.0.2.1", "motivo": "c", "expira": 0}]
        novos = [{"ip": "198.51.100.7", "motivo": "", "expira": 0}, {"ip": "203.0.113.9", "motivo": "", "expira": 0},
                 {"ip": "192.0.2.50", "motivo": "", "expira": 0}]
        p = listas.previa(atuais, novos)
        self.assertEqual([i["ip"] for i in p["entram"]], ["203.0.113.9", "192.0.2.50"])
        self.assertEqual([i["ip"] for i in p["ja_existem"]], ["198.51.100.7"])
        self.assertEqual(p["cobertos"][0]["faixa"], "203.0.113.0/24")
        self.assertEqual(p["saem"], [])
        p = listas.previa(atuais, novos, substituir=True)
        self.assertEqual(sorted(i["ip"] for i in p["saem"]), ["192.0.2.1", "203.0.113.0/24"])

    def test_conf_ida_e_volta(self):
        exp = int(AGORA) + 86400
        l1 = listas.linha_conf({"ip": "198.51.100.7", "motivo": "robô; {x}", "expira": exp}, "1", "admin", agora=AGORA)
        l2 = "203.0.113.0/24         1;   # 30/11/2026 jean: tentativas no /reset"
        l3 = "198.51.100.8 1;   # 02/12/2026 10:00 automático: robô na rota dos agentes [expira 03/12/2026 10:00 exp=1796295600]"
        r = listas.ler_conf("# cabeçalho\n" + "\n".join([l1, l2, l3, "lixo sem ponto e virgula"]) + "\n")
        self.assertEqual(len(r), 3)
        self.assertEqual((r[0]["ip"], r[0]["quem"], r[0]["motivo"], r[0]["expira"]), ("198.51.100.7", "admin", "robô x", exp))
        self.assertEqual((r[1]["quando"], r[1]["quem"], r[1]["expira"]), ("30/11/2026", "jean", 0))
        self.assertEqual((r[2]["quem"], r[2]["expira"]), ("automático", 1796295600))
        self.assertNotIn(";", l1.split("#", 1)[1])


class Exportar(unittest.TestCase):
    ITENS = [{"ip": "198.51.100.7", "motivo": "=HYPERLINK(\"x\")", "expira": int(AGORA) + 3600},
             {"ip": "203.0.113.0/24", "motivo": "robô", "expira": 0}]

    def test_ida_e_volta_nos_tres_formatos(self):
        for fmt, nome in (("json", "a.json"), ("csv", "a.csv"), ("texto", "a.txt")):
            b = listas.exportar(self.ITENS, fmt, "bloqueio", "TODOS")
            r = listas.ler(b, nome, "bloqueio", agora=AGORA)
            self.assertEqual([i["ip"] for i in r["itens"]], ["198.51.100.7", "203.0.113.0/24"], fmt)
            self.assertEqual(r["erros"], [], fmt)
            self.assertEqual(r["itens"][1]["motivo"], "robô", fmt)
            if fmt != "texto":   # o texto não leva a validade
                self.assertEqual(r["itens"][0]["expira"] // 60, (int(AGORA) + 3600) // 60, fmt)

    def test_csv_sem_formula(self):
        b = listas.exportar(self.ITENS, "csv").decode("utf-8-sig")
        self.assertIn(";\"'=HYPERLINK", b)
        r = listas.ler(b.encode("utf-8"), "a.csv", agora=AGORA)          # na volta, o apóstrofo sai
        self.assertEqual(r["itens"][0]["motivo"], '=HYPERLINK("x")')

    def test_formato_invalido(self):
        with self.assertRaises(ValueError):
            listas.exportar([], "xml")


if __name__ == "__main__":
    unittest.main()
