"""Chave de instalação do painel: deixa criar o PRIMEIRO administrador pelo navegador (tela /setup).

- gerada no servidor (acesso-restrito painel setup, rodado pelo instalador), só enquanto o painel
  não tem administrador; gerar de novo invalida a anterior;
- vale uma vez só e por VALIDADE segundos; ERROS_MAX tentativas erradas apagam a chave;
- o arquivo guarda só o hash (SHA-256), nunca a chave;
- a chave vai no endereço depois do "#" (http://.../setup#chave=...): o navegador não manda
  essa parte ao servidor, então ela não aparece em log nenhum (nem do nginx)."""
import hashlib
import hmac
import json
import os
import secrets
import threading

from . import hora

ARQUIVO = "setup-chave.json"
VALIDADE = 24 * 3600
ERROS_MAX = 10
_ALFABETO = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"   # sem 0/O, 1/l/I
_trava = threading.Lock()


def _arq(dados):
    return os.path.join(dados, ARQUIVO)


def _h(chave):
    return hashlib.sha256(chave.encode("utf-8")).hexdigest()


def normalizar(texto):
    """Tira espaços e quebras (chave copiada do terminal ou digitada em grupos)."""
    return "".join((texto or "").split())[:64]


def _ler(dados):
    try:
        with open(_arq(dados), encoding="utf-8") as f:
            d = json.load(f)
        if isinstance(d, dict) and isinstance(d.get("hash"), str) and isinstance(d.get("expira"), int):
            return d
    except (OSError, ValueError):
        pass
    return None


def _gravar(dados, d):
    os.makedirs(dados, exist_ok=True)
    tmp = _arq(dados) + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(d, f)
    os.replace(tmp, _arq(dados))


def apagar(dados):
    try:
        os.remove(_arq(dados))
    except OSError:
        pass


def gerar(dados, validade=VALIDADE):
    """Chave nova (5 grupos de 5, cerca de 140 bits). Quem chama confere antes que não há administrador."""
    chave = "-".join("".join(secrets.choice(_ALFABETO) for _ in range(5)) for _ in range(5))
    with _trava:
        _gravar(dados, {"hash": _h(chave), "expira": int(hora.agora()) + int(validade), "erros": 0})
    return chave


def pendente(dados):
    """Há uma chave válida esperando (setup ainda não feito)."""
    d = _ler(dados)
    if d and d["expira"] <= hora.agora():
        apagar(dados)
        return False
    return d is not None


def conferir(dados, chave):
    """True se a chave confere (não gasta: quem chama apaga depois de criar o administrador).
    Errar conta; no ERROS_MAX-ésimo erro a chave é apagada (gere outra no servidor)."""
    chave = normalizar(chave)
    with _trava:
        d = _ler(dados)
        if not d:
            return False
        if d["expira"] <= hora.agora():
            apagar(dados)
            return False
        if chave and hmac.compare_digest(_h(chave), d["hash"]):
            return True
        d["erros"] = int(d.get("erros") or 0) + 1
        if d["erros"] >= ERROS_MAX:
            apagar(dados)
        else:
            _gravar(dados, d)
        return False
