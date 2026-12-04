"""Hora oficial de Brasília: consenso das fontes, exibição em UTC-3 e cópias iguais nos scripts."""
import os
import sys
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import hora  # noqa: E402

RAIZ = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def _ler(rel):
    with open(os.path.join(RAIZ, rel), encoding="utf-8-sig") as f:
        return f.read().replace("\r\n", "\n")


def _bloco(texto, ini, fim):
    return texto[texto.index(ini):texto.index(fim)]


class TestConsenso(unittest.TestCase):
    def test_mediana_das_que_concordam(self):
        self.assertEqual(hora.consenso([17.2, 16.8, 17.4, 16.9]), (17, 4))

    def test_fonte_fora_nao_conta(self):
        # uma fonte com a hora muito diferente (cache, proxy) fica de fora
        self.assertEqual(hora.consenso([-3600, 2.0, 2.4, None]), (2, 2))

    def test_precisa_de_duas(self):
        self.assertEqual(hora.consenso([5.0, None, None, None]), (None, 1))
        self.assertEqual(hora.consenso([None, None]), (None, 0))
        self.assertEqual(hora.consenso([0, 500, 1000]), (None, 1))


class TestBrasilia(unittest.TestCase):
    def test_exibe_em_utc_menos_3(self):
        ts = 1796385600   # 2026-12-04 12:00:00 UTC
        self.assertEqual(hora.texto(ts, "%d/%m/%Y %H:%M"), "04/12/2026 09:00")

    def test_ida_e_volta(self):
        ts = 1796385600
        self.assertEqual(hora.de_local(hora.local(ts)), ts)
        self.assertEqual(hora.de_local(time.strptime("04/12/2026 09:00", "%d/%m/%Y %H:%M")), ts)

    def test_desvio_corrige_agora(self):
        antes = dict(hora._estado)
        try:
            hora._estado["desvio"] = 3600
            self.assertAlmostEqual(hora.agora() - time.time(), 3600, delta=1)
        finally:
            hora._estado.update(antes)


class TestCopiasIguais(unittest.TestCase):
    """A medição existe em vários scripts que rodam sozinhos: as cópias não podem divergir."""

    def test_python_ouvinte(self):
        ini, fim = "# --- início da medição (igual no ouvinte.py) ---", "# --- fim da medição ---"
        self.assertEqual(_bloco(_ler("painel/sentinela/hora.py"), ini, fim), _bloco(_ler("scripts/ouvinte.py"), ini, fim))

    def test_powershell(self):
        ini, fim = "# --- hora oficial (igual em", "# --- fim da hora oficial ---"
        a = [_bloco(_ler(f), ini, fim) for f in ("scripts/acesso-restrito-backup.ps1", "scripts/verificar-requisitos.ps1",
                                                  "agente-ubs/agente-ubs.ps1")]
        self.assertEqual(a[0], a[1])
        self.assertEqual(a[0], a[2])

    def test_bash(self):
        ini, fim = "# --- hora oficial (igual em", "# --- fim da hora oficial ---"
        a = [_bloco(_ler(f), ini, fim) for f in ("scripts/verificar-requisitos.sh", "scripts/acesso-restrito-ferramenta.sh",
                                                  "agente-ubs/agente-ubs.sh")]
        self.assertEqual(a[0], a[1])
        self.assertEqual(a[0], a[2])

    def test_scripts_sem_nome_local_sombreando_funcao(self):
        """Variável local ou parâmetro com o nome de uma função do módulo quebra a chamada
        (UnboundLocalError ou "'str' object is not callable"). Os scripts que rodam sozinhos não têm
        outro teste de unidade: esta conferência pega o erro antes do servidor."""
        import ast
        for arq in ("scripts/ouvinte.py", "scripts/sentinela-backup.py"):
            arv = ast.parse(_ler(arq))
            funcoes = {n.name for n in arv.body if isinstance(n, ast.FunctionDef)}
            for f in ast.walk(arv):
                if isinstance(f, ast.FunctionDef):
                    locais = {t.id for n in ast.walk(f) if isinstance(n, ast.Assign) for t in n.targets if isinstance(t, ast.Name)}
                    locais |= {a.arg for a in f.args.args + f.args.kwonlyargs}
                    chamadas = {n.func.id for n in ast.walk(f) if isinstance(n, ast.Call) and isinstance(n.func, ast.Name)}
                    self.assertFalse(locais & chamadas & funcoes, f"{arq} {f.name}: {locais & chamadas & funcoes}")

    def test_mesmas_fontes(self):
        for f in ("scripts/acesso-restrito-backup.ps1", "scripts/verificar-requisitos.sh", "scripts/ouvinte.py"):
            t = _ler(f)
            for u in hora.FONTES:
                self.assertIn(u, t, f)


if __name__ == "__main__":
    unittest.main()
