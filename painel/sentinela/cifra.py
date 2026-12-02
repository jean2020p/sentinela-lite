"""Cifra autenticada do segredo do 2FA, só com a biblioteca padrão.

Fluxo de chave: HMAC-SHA256(chave, nonce || contador) gera o fluxo (PRF em modo contador);
o texto cifrado é autenticado com HMAC-SHA256 de outra chave derivada (cifrar e depois
autenticar). A chave mestra (32 bytes) fica num arquivo legível só pela conta do painel:
uma cópia do banco sozinha não basta para gerar códigos do autenticador.
Formato: b"v1" || nonce(16) || cifrado || etiqueta(32)."""
import hashlib
import hmac
import os

_VERSAO = b"v1"


def _derivar(mestra, nome):
    return hmac.new(mestra, b"sentinela-cifra:" + nome, hashlib.sha256).digest()


def _fluxo(chave, nonce, tamanho):
    saida, ctr = b"", 0
    while len(saida) < tamanho:
        saida += hmac.new(chave, nonce + ctr.to_bytes(8, "big"), hashlib.sha256).digest()
        ctr += 1
    return saida[:tamanho]


def cifrar(mestra, dados: bytes) -> bytes:
    nonce = os.urandom(16)
    c = bytes(a ^ b for a, b in zip(dados, _fluxo(_derivar(mestra, b"enc"), nonce, len(dados))))
    etiqueta = hmac.new(_derivar(mestra, b"mac"), _VERSAO + nonce + c, hashlib.sha256).digest()
    return _VERSAO + nonce + c + etiqueta


def decifrar(mestra, blob: bytes) -> bytes:
    if not blob or len(blob) < 2 + 16 + 32 or blob[:2] != _VERSAO:
        raise ValueError("dado cifrado inválido")
    nonce, c, etiqueta = blob[2:18], blob[18:-32], blob[-32:]
    esperado = hmac.new(_derivar(mestra, b"mac"), _VERSAO + nonce + c, hashlib.sha256).digest()
    if not hmac.compare_digest(esperado, etiqueta):
        raise ValueError("dado cifrado adulterado ou chave errada")
    return bytes(a ^ b for a, b in zip(c, _fluxo(_derivar(mestra, b"enc"), nonce, len(c))))


def carregar_chave(caminho):
    """Lê a chave mestra; cria (32 bytes aleatórios, permissão 600) se não existir."""
    try:
        with open(caminho, "rb") as f:
            k = f.read()
        if len(k) == 32:
            return k
        raise ValueError(f"chave do painel inválida em {caminho}")
    except FileNotFoundError:
        k = os.urandom(32)
        fd = os.open(caminho, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(k)
        return k
