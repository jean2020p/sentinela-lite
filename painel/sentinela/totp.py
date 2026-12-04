"""Códigos do aplicativo autenticador (TOTP, RFC 6238): 6 dígitos, 30 s, SHA-1 (o que
Google Authenticator, Microsoft Authenticator, Authy e FreeOTP aceitam). Aceita ±1 janela
por causa do relógio; quem chama guarda o último passo usado (cada código vale uma vez)."""
import base64
import hashlib
import hmac
import os
import secrets
import struct
import urllib.parse

from . import hora

PASSO, DIGITOS, JANELAS = 30, 6, 1


def novo_segredo():
    return base64.b32encode(os.urandom(20)).decode("ascii")   # 160 bits, sem "=" (32 caracteres)


def codigo(segredo, passo):
    chave = base64.b32decode(segredo.upper() + "=" * (-len(segredo) % 8))
    h = hmac.new(chave, struct.pack(">Q", passo), hashlib.sha1).digest()
    o = h[-1] & 0x0F
    n = (struct.unpack(">I", h[o:o + 4])[0] & 0x7FFFFFFF) % (10 ** DIGITOS)
    return str(n).zfill(DIGITOS)


def passo_atual(agora=None):
    return int((hora.agora() if agora is None else agora) // PASSO)


def conferir(segredo, informado, ultimo_passo=None, agora=None):
    """Passo do código aceito, ou None. Recusa código já usado (passo <= ultimo_passo)."""
    informado = "".join(c for c in str(informado or "") if c.isdigit())
    if len(informado) != DIGITOS or not segredo:
        return None
    atual = passo_atual(agora)
    aceito = None
    for d in range(-JANELAS, JANELAS + 1):   # percorre todas: tempo igual com ou sem acerto
        p = atual + d
        if hmac.compare_digest(codigo(segredo, p), informado) and aceito is None:
            aceito = p
    if aceito is None or (ultimo_passo is not None and aceito <= ultimo_passo):
        return None
    return aceito


def uri(segredo, conta, emissor="Sentinela Lite"):
    rotulo = urllib.parse.quote(f"{emissor}:{conta}")
    q = urllib.parse.urlencode({"secret": segredo, "issuer": emissor, "algorithm": "SHA1", "digits": DIGITOS, "period": PASSO})
    return f"otpauth://totp/{rotulo}?{q}"


# ---- códigos de recuperação: 10, de uso único, guardados só como hash ----------------
_ALFABETO = "abcdefghjkmnpqrstuvwxyz23456789"   # sem 0/o, 1/l/i


def novos_codigos_recuperacao(qtd=10):
    return ["-".join("".join(secrets.choice(_ALFABETO) for _ in range(5)) for _ in range(2)) for _ in range(qtd)]


def hash_recuperacao(cod, chave):
    """HMAC com a chave mestra (fora do banco): uma cópia só do banco não basta para
    descobrir os códigos por força bruta."""
    c = "".join(ch for ch in str(cod).lower() if ch.isalnum())
    return hmac.new(chave, ("sentinela-recuperacao:" + c).encode(), hashlib.sha256).hexdigest()
