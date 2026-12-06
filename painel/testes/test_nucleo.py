"""Testes do núcleo do painel (sem servidor): python -m unittest discover -s painel/testes"""
import os
import sqlite3
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from sentinela import auditoria, banco, cifra, contas, identidade, senhas, totp  # noqa: E402

SENHA = "cavalo-bateria-grampo-9"


class Base(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)   # Windows: arquivo aberto
        self.b = banco.Banco(os.path.join(self.dir.name, "painel.db"))
        self.mestra = cifra.carregar_chave(os.path.join(self.dir.name, "chave"))

    def tearDown(self):
        c = getattr(self.b._local, "c", None)
        if c:
            c.close()
        self.dir.cleanup()


class Identidade(unittest.TestCase):
    def test_cpf(self):
        self.assertEqual(identidade.normalizar("529.982.247-25"), ("cpf", "52998224725", ""))
        self.assertEqual(identidade.normalizar("52998224725")[1], "52998224725")
        self.assertTrue(identidade.normalizar("529.982.247-26")[2])   # dígito verificador errado
        self.assertTrue(identidade.normalizar("111.111.111-11")[2])   # sequência repetida

    def test_email_e_nome(self):
        self.assertEqual(identidade.normalizar("TI@Saude.Exemplo.gov.br")[:2], ("email", "ti@saude.exemplo.gov.br"))
        self.assertTrue(identidade.normalizar("a@b")[2])
        self.assertEqual(identidade.normalizar("Admin")[:2], ("nome", "admin"))
        self.assertTrue(identidade.normalizar("1admin")[2])
        self.assertTrue(identidade.normalizar("ad")[2])
        self.assertTrue(identidade.normalizar("<script>")[2])

    def test_mascaras(self):
        self.assertEqual(identidade.mascarar("cpf", "52998224725"), "***.982.247-**")
        self.assertEqual(identidade.mascarar("email", "ti@saude.gov.br"), "t***@saude.gov.br")
        self.assertNotIn("52998224725", identidade.mascarar("cpf", "52998224725"))


class Senhas(unittest.TestCase):
    def test_regras(self):
        self.assertTrue(senhas.problema("curta"))
        self.assertTrue(senhas.problema("administrador123"))
        self.assertTrue(senhas.problema("aaaaaaaaaaaaaaa"))
        self.assertTrue(senhas.problema("joao.silva.2026x", "joao.silva"))
        self.assertEqual(senhas.problema(SENHA), "")

    def test_hash(self):
        h = senhas.gerar_hash(SENHA)
        self.assertTrue(h.startswith("scrypt$32768$8$1$"))
        self.assertTrue(senhas.conferir(SENHA, h))
        self.assertFalse(senhas.conferir(SENHA + "x", h))
        self.assertFalse(senhas.conferir(SENHA, None))   # login inexistente: roda o hash falso e nega

    def test_semaforo_scrypt_limita_concorrencia(self):
        import concurrent.futures
        import hashlib
        import threading
        from unittest import mock

        h = senhas.gerar_hash(SENHA)
        ativos, maximo, trava = 0, 0, threading.Lock()
        orig = hashlib.scrypt

        def scrypt_lento(*args, **kwargs):
            nonlocal ativos, maximo
            with trava:
                ativos += 1
                maximo = max(maximo, ativos)
            try:
                time.sleep(0.03)
                return orig(*args, **kwargs)
            finally:
                with trava:
                    ativos -= 1

        with mock.patch("sentinela.senhas.hashlib.scrypt", side_effect=scrypt_lento):
            with concurrent.futures.ThreadPoolExecutor(10) as ex:
                resultados = list(ex.map(lambda _: senhas.conferir(SENHA, h), range(10)))
        self.assertTrue(all(resultados))
        self.assertLessEqual(maximo, 4)
        self.assertGreaterEqual(maximo, 2)


class Totp(unittest.TestCase):
    def test_rfc6238(self):
        # vetor do RFC 6238 (SHA-1, segredo "12345678901234567890"), 8 dígitos -> últimos 6
        import base64
        s = base64.b32encode(b"12345678901234567890").decode()
        self.assertEqual(totp.codigo(s, 59 // 30), "287082")
        self.assertEqual(totp.codigo(s, 1111111109 // 30), "081804")

    def test_janela_e_reuso(self):
        s = totp.novo_segredo(); agora = time.time(); p = totp.passo_atual(agora)
        self.assertEqual(totp.conferir(s, totp.codigo(s, p), None, agora), p)
        self.assertEqual(totp.conferir(s, totp.codigo(s, p - 1), None, agora), p - 1)
        self.assertIsNone(totp.conferir(s, totp.codigo(s, p - 2), None, agora))
        self.assertIsNone(totp.conferir(s, totp.codigo(s, p), p, agora))          # mesmo código: recusado
        self.assertIsNone(totp.conferir(s, totp.codigo(s, p - 1), p, agora))      # código anterior: recusado
        self.assertIsNone(totp.conferir(s, "12345", None, agora))

    def test_uri(self):
        u = totp.uri("ABC", "admin")
        self.assertTrue(u.startswith("otpauth://totp/Sentinela%20Lite%3Aadmin?"))
        self.assertIn("issuer=Sentinela+Lite", u)


class Cifra(unittest.TestCase):
    def test_ida_volta_e_adulteracao(self):
        k = os.urandom(32)
        c = cifra.cifrar(k, b"segredo")
        self.assertEqual(cifra.decifrar(k, c), b"segredo")
        self.assertNotEqual(cifra.cifrar(k, b"segredo"), c)   # nonce novo
        with self.assertRaises(ValueError):
            cifra.decifrar(k, c[:-1] + bytes([c[-1] ^ 1]))
        with self.assertRaises(ValueError):
            cifra.decifrar(os.urandom(32), c)


class Banco(Base):
    def test_migracao_idempotente(self):
        self.assertEqual(self.b.um("PRAGMA user_version")[0], len(banco.MIGRACOES))
        banco.Banco(self.b.caminho)   # abre de novo: não refaz nada

    def test_banco_mais_novo_recusado(self):
        self.b.exec(f"PRAGMA user_version = {len(banco.MIGRACOES) + 1}")
        with self.assertRaises(RuntimeError):
            banco.Banco(self.b.caminho)
        self.b.exec(f"PRAGMA user_version = {len(banco.MIGRACOES)}")


class Admin(Base):
    def test_um_so_administrador(self):
        contas.criar_admin(self.b, "admin", SENHA, "servidor:root")
        with self.assertRaises(contas.ErroConta) as e:
            contas.criar_admin(self.b, "outro", SENHA, "servidor:root")
        self.assertIn("já tem um administrador", str(e.exception))
        with self.assertRaises(sqlite3.IntegrityError):   # nem inserindo direto no banco
            self.b.exec("INSERT INTO usuarios(login, login_tipo, senha_hash, papel, criado_em) VALUES ('x','nome','h','master',1)")

    def test_login_cpf_com_e_sem_pontuacao(self):
        contas.criar_admin(self.b, "529.982.247-25", SENHA, "t")
        etapa, a = contas.entrar(self.b, "52998224725", SENHA, "10.0.0.5", True)
        self.assertEqual(etapa, "ok")
        etapa, a = contas.entrar(self.b, "529.982.247-25", SENHA, "10.0.0.5", True)
        self.assertEqual(etapa, "ok")

    def test_erro_nao_revela_login(self):
        contas.criar_admin(self.b, "admin", SENHA, "t")
        msgs = []
        for login in ("admin", "naoexiste"):
            with self.assertRaises(contas.ErroConta) as e:
                contas.entrar(self.b, login, "errada-errada-1", "10.0.0.9", True)
            msgs.append(str(e.exception))
        self.assertEqual(msgs[0], msgs[1])

    def test_espera_por_login_e_ip(self):
        contas.criar_admin(self.b, "admin", SENHA, "t")
        for _ in range(contas.ESPERA_DEPOIS_DE):
            with self.assertRaises(contas.ErroConta):
                contas.entrar(self.b, "admin", "errada-errada-1", "203.0.113.9", False)
        with self.assertRaises(contas.ErroConta) as e:   # agora em espera, mesmo com a senha certa
            contas.entrar(self.b, "admin", SENHA, "203.0.113.9", False)
        self.assertIn("tente de novo", str(e.exception))
        etapa, _ = contas.entrar(self.b, "admin", SENHA, "10.0.0.5", True)   # de dentro não ficou trancado
        self.assertEqual(etapa, "ok")
        contas.desbloquear(self.b, "t")
        self.assertEqual(contas.espera_restante(self.b, "admin", "203.0.113.9"), 0)

    def test_sem_2fa_so_de_dentro(self):
        contas.criar_admin(self.b, "admin", SENHA, "t")
        with self.assertRaises(contas.ErroConta) as e:
            contas.entrar(self.b, "admin", SENHA, "203.0.113.9", False)
        self.assertIn("duas etapas", str(e.exception))
        with self.assertRaises(contas.ErroConta) as e2:   # senha errada de fora: a MESMA resposta
            contas.entrar(self.b, "admin", "errada-errada-1", "203.0.113.9", False)
        self.assertEqual(str(e.exception), str(e2.exception))

    def test_2fa_cadastro_codigo_e_recuperacao(self):
        contas.criar_admin(self.b, "admin", SENHA, "t")
        uid = contas.admin(self.b)["id"]
        s = totp.novo_segredo()
        with self.assertRaises(contas.ErroConta):
            contas.cadastrar_2fa(self.b, self.mestra, uid, s, "000000", "10.0.0.5")
        p = totp.passo_atual()
        rec = contas.cadastrar_2fa(self.b, self.mestra, uid, s, totp.codigo(s, p), "10.0.0.5")
        self.assertEqual(len(rec), 10)
        self.assertNotIn(s.encode(), bytes(contas.admin(self.b)["totp_segredo_cifrado"]))   # cifrado no banco
        etapa, _ = contas.entrar(self.b, "admin", SENHA, "203.0.113.9", False)   # agora de fora pode
        self.assertEqual(etapa, "2fa")
        self.assertFalse(contas.conferir_segundo_fator(self.b, self.mestra, uid, totp.codigo(s, p), "x"))   # já usado no cadastro
        self.assertTrue(contas.conferir_segundo_fator(self.b, self.mestra, uid, totp.codigo(s, p + 1), "x") or
                        contas.conferir_segundo_fator(self.b, self.mestra, uid, rec[0], "x"))
        self.assertTrue(contas.conferir_segundo_fator(self.b, self.mestra, uid, rec[1].upper(), "x"))
        self.assertFalse(contas.conferir_segundo_fator(self.b, self.mestra, uid, rec[1], "x"))   # uso único
        contas.redefinir_2fa(self.b, "t")
        self.assertIsNone(contas.admin(self.b)["totp_segredo_cifrado"])

    def test_redefinir_senha_encerra_sessoes(self):
        contas.criar_admin(self.b, "admin", SENHA, "t")
        uid = contas.admin(self.b)["id"]
        tok = contas.criar_sessao(self.b, uid, "10.0.0.5", "x")
        self.assertIsNotNone(contas.sessao(self.b, tok, 900))
        contas.redefinir_senha(self.b, "outra-senha-boa-77", "t")
        self.assertIsNone(contas.sessao(self.b, tok, 900))

    def test_trocar_login(self):
        contas.criar_admin(self.b, "admin", SENHA, "t")
        uid = contas.admin(self.b)["id"]
        self.assertEqual(contas.trocar_login(self.b, uid, "ti@saude.gov.br", "t", "x"), "t***@saude.gov.br")
        with self.assertRaises(contas.ErroConta):
            contas.trocar_login(self.b, uid, "111.111.111-11", "t", "x")
        etapa, _ = contas.entrar(self.b, "TI@saude.gov.br", SENHA, "10.0.0.5", True)
        self.assertEqual(etapa, "ok")


class Sessoes(Base):
    def test_inatividade_e_troca_de_token(self):
        contas.criar_admin(self.b, "admin", SENHA, "t")
        uid = contas.admin(self.b)["id"]
        tok = contas.criar_sessao(self.b, uid, "1.2.3.4", "x", etapa="2fa")
        self.assertIsNotNone(contas.sessao(self.b, tok, 900))
        novo = contas.trocar_token(self.b, tok)
        self.assertIsNone(contas.sessao(self.b, tok, 900))      # o antigo não vale mais
        self.assertEqual(contas.sessao(self.b, novo, 900)["etapa"], "ok")
        self.b.exec("UPDATE sessoes SET ultima_atividade = ?", int(time.time()) - 1000)
        self.assertIsNone(contas.sessao(self.b, novo, 900))     # inatividade
        self.assertIsNone(contas.sessao(self.b, "x" * 64, 900))


class Auditoria(Base):
    def test_cadeia(self):
        for i in range(5):
            auditoria.registrar(self.b, "acao", "ok", usuario="u", detalhes={"i": i})
        self.assertTrue(auditoria.conferir(self.b)[0])
        with self.assertRaises(sqlite3.DatabaseError):
            self.b.exec("UPDATE auditoria SET resultado = 'x' WHERE id = 2")
        with self.assertRaises(sqlite3.DatabaseError):
            self.b.exec("DELETE FROM auditoria WHERE id = 2")
        # mesmo burlando os triggers, a cadeia acusa
        self.b.exec("DROP TRIGGER auditoria_sem_delete")
        self.b.exec("DELETE FROM auditoria WHERE id = 3")
        ok, msg = auditoria.conferir(self.b)
        self.assertFalse(ok)
        self.assertIn("quebrada", msg)


class Terceiros(unittest.TestCase):
    """Código de terceiros copiado sem alteração (hash do LEIA-ME); e o QR sai válido."""

    def test_hash_segno(self):
        import hashlib
        import re
        base = os.path.join(os.path.dirname(__file__), "..", "sentinela", "terceiros")
        esperado = dict((n, h) for h, n in re.findall(r"([0-9a-f]{64})  (segno/\S+)", open(os.path.join(base, "LEIA-ME.txt"), encoding="utf-8").read()))
        self.assertEqual(len(esperado), 3)
        for nome, h in esperado.items():
            with open(os.path.join(base, nome), "rb") as f:
                self.assertEqual(hashlib.sha256(f.read().replace(b"\r\n", b"\n")).hexdigest(), h, nome)

    def test_qr_svg(self):
        from sentinela import qr
        s = qr.svg(totp.uri(totp.novo_segredo(), "admin"))
        self.assertTrue(s.startswith("<svg") and s.endswith("</svg>"))
        self.assertNotIn("<script", s)


if __name__ == "__main__":
    unittest.main()
