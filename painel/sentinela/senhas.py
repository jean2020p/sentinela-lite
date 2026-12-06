"""Senhas: scrypt (n=2^15, r=8, p=1, sal de 16 bytes), mínimo de 12 caracteres e
recusa das senhas mais comuns. Formato guardado: scrypt$n$r$p$sal_hex$hash_hex."""
import hashlib
import hmac
import os
import threading

N, R, P, TAM = 2 ** 15, 8, 1, 32
MINIMO = 12
_MAXMEM = 64 * 1024 * 1024
_SEMAFORO_SCRYPT = threading.BoundedSemaphore(4)

# As mais usadas (e variações óbvias) que passam de 12 caracteres. A lista é curta de
# propósito: o tamanho mínimo já elimina a maioria; isto pega as "longas e bobas".
COMUNS = {
    "123456789012", "1234567890123", "12345678901234", "123456789abc", "1q2w3e4r5t6y",
    "qwertyuiop12", "qwertyuiopasdf", "qwerty123456", "senha1234567", "senha12345678",
    "senhasenha12", "password1234", "password12345", "passwordpassword", "administrador",
    "administrador1", "administrador123", "admin1234567", "admin12345678", "adminadmin12",
    "sentinela123", "sentinelalite", "sentinela1234", "esus12345678", "esuspec12345",
    "mudar1234567", "mudarsenha12", "trocarsenha1", "000000000000", "111111111111",
    "aaaaaaaaaaaa", "abcdefghijkl", "abc123abc123", "iloveyou1234", "brasil123456",
    "prefeitura123", "prefeitura1234", "saude1234567", "secretaria123",
}


def problema(senha, login=""):
    """Texto do problema da senha, ou "" se ela serve."""
    if not isinstance(senha, str) or len(senha) < MINIMO:
        return f"a senha precisa ter pelo menos {MINIMO} caracteres"
    if len(senha) > 256:
        return "a senha pode ter no máximo 256 caracteres"
    s = senha.lower()
    if s in COMUNS or len(set(s)) <= 3:
        return "essa senha é muito comum ou repetitiva; escolha outra"
    if login and login.lower() in s:
        return "a senha não pode conter o login"
    return ""


def _scrypt(senha, sal, n, r, p, dklen):
    with _SEMAFORO_SCRYPT:
        return hashlib.scrypt(
            (senha or "").encode("utf-8"),
            salt=sal, n=n, r=r, p=p, dklen=dklen, maxmem=_MAXMEM,
        )


def gerar_hash(senha):
    sal = os.urandom(16)
    h = _scrypt(senha, sal, N, R, P, TAM)
    return f"scrypt${N}${R}${P}${sal.hex()}${h.hex()}"


# Hash de uma senha qualquer: usado quando o login não existe, para o tempo de resposta
# ser parecido com o de senha errada (não revela quais logins existem).
_FALSO = None


def conferir(senha, guardado):
    global _FALSO
    if not guardado:
        if _FALSO is None:
            _FALSO = gerar_hash(os.urandom(16).hex())
        guardado, real = _FALSO, False
    else:
        real = True
    try:
        _, n, r, p, sal, h = guardado.split("$")
        calc = _scrypt(senha, bytes.fromhex(sal), int(n), int(r), int(p), len(h) // 2)
        return real and hmac.compare_digest(calc.hex(), h)
    except (ValueError, TypeError):
        return False
