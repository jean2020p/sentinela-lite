"""Login do administrador: nome livre (padrão "admin"), CPF ou e-mail.

O tipo é detectado sozinho: 11 dígitos (com ou sem pontuação) = CPF; tem "@" = e-mail;
senão, nome livre. O valor é normalizado antes de gravar e de comparar, então
"123.456.789-09" e "12345678909" são o mesmo login. CPF e e-mail são dados pessoais
(LGPD): fora do banco, aparecem sempre mascarados."""
import re

RX_NOME = re.compile(r"^[a-z][a-z0-9._-]{2,31}$")
RX_EMAIL = re.compile(r"^[a-z0-9._%+-]{1,64}@[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$")


def cpf_valido(d):
    if not re.fullmatch(r"[0-9]{11}", d) or len(set(d)) == 1:
        return False
    for n in (9, 10):
        s = sum(int(d[i]) * (n + 1 - i) for i in range(n))
        dv = (s * 10) % 11 % 10
        if dv != int(d[n]):
            return False
    return True


def normalizar(texto):
    """(tipo, valor normalizado, problema). problema = "" quando serve."""
    t = (texto or "").strip()
    if not t:
        return "", "", "informe o login"
    if len(t) > 254:
        return "", "", "login longo demais"
    so_digitos = re.sub(r"[.\-\s]", "", t)
    if re.fullmatch(r"[0-9]{11}", so_digitos) and re.fullmatch(r"[0-9.\-\s]+", t):
        if not cpf_valido(so_digitos):
            return "cpf", so_digitos, "CPF inválido (confira os dígitos verificadores)"
        return "cpf", so_digitos, ""
    if "@" in t:
        e = t.lower()
        if not RX_EMAIL.match(e):
            return "email", e, "e-mail inválido"
        return "email", e, ""
    n = t.lower()
    if not RX_NOME.match(n):
        return "nome", n, "login: 3 a 32 caracteres (letras minúsculas, números, . _ -), começando por letra"
    return "nome", n, ""


def mascarar(tipo, valor):
    if tipo == "cpf" and len(valor) == 11:
        return f"***.{valor[3:6]}.{valor[6:9]}-**"
    if tipo == "email" and "@" in valor:
        u, d = valor.split("@", 1)
        return f"{u[:1]}***@{d}"
    if tipo == "nome":
        return valor[:2] + "***" if len(valor) > 2 else "***"
    return "***"
