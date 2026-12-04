#!/usr/bin/env python3
"""Backups do Sentinela Lite e dos sistemas (e-SUS, SAIS): lista, guarda, empacota e importa.

Igual no Windows e no Linux (só biblioteca padrão). Roda com privilégio, chamado pela ferramenta
(acesso-restrito backups ...). Pastas, dentro de RAIZ (Windows: ProgramData\\nginx-acesso-restrito-ip;
Linux: /var/backups/acesso-restrito):
  esus/       backups da configuração do e-SUS (feitos pelo esus-preparar; "original" = antes de tudo)
  sais/       idem para o SAIS (sais-preparar)
  sentinela/  backups da configuração do próprio Sentinela (.env, configuração do painel, listas,
              páginas próprias e as contas do painel)

Pacote de migração (.slmig): um arquivo só, cifrado com uma senha (PBKDF2-HMAC-SHA256 + cifra
autenticada, a mesma do 2FA do painel), com o backup do Sentinela e os backups dos sistemas
(o original e o mais recente). Serve para levar tudo para outro servidor.

Comandos (saída simples, lida pela ferramenta e pelo painel):
  listar <raiz>
  guardar-sentinela <raiz> <motivo> <env> <painel-env> <listas> <extras> <dados-painel> <versao>
  exportar <raiz> <arquivo-senha> <saida> <backup-do-sentinela>
  importar <raiz> <arquivo-senha> <pacote>                -> NOME=<backup do Sentinela importado>
  restaurar-sentinela <raiz> <nome> <env> <painel-env> <listas> <extras> <dados-painel>
"""
import hashlib
import hmac
import io
import json
import os
import re
import shutil
import socket
import sqlite3
import sys
import time
import zipfile

MANTER = 20                        # backups do Sentinela guardados (importados e desinstalações não contam)
LIMITE_PACOTE = 64 * 1024 * 1024   # tamanho máximo de um pacote
CABECALHO = b"SENTINELA-MIGRACAO\x00v1\n"
ITERACOES = 600000
RX_NOME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$")
# listas que são estado do momento (refeitas sozinhas), não configuração
LISTAS_FORA = re.compile(r"^(historico|agentes-estado\.json|zonas-dinamicas\.conf|agentes-eventos\.jsonl.*|.*\.log(\.\d+)?|"
                         r"paises\.db|\.trava|\.hora-oficial|agentes-unidades\.conf)$")


def _desvio():
    """Hora oficial: a ferramenta passa a última medição (SENTINELA_DESVIO = oficial - este relógio, em s)."""
    v = os.environ.get("SENTINELA_DESVIO", "")
    return int(v) if re.fullmatch(r"-?[0-9]{1,9}", v) else 0


def agora_br(formato="%d/%m/%Y %H:%M:%S"):
    """Agora, pela hora oficial, no horário de Brasília (UTC-3), qualquer que seja o relógio da máquina."""
    return time.strftime(formato, time.gmtime(time.time() + _desvio() - 3 * 3600))


def saida(msg):
    """No Windows a saída passa pelo PowerShell (página de código do console): só ASCII."""
    if os.name == "nt":
        import unicodedata
        msg = unicodedata.normalize("NFKD", msg).encode("ascii", "ignore").decode("ascii")
    print(msg, flush=True)


def erro(msg, rc=1):
    saida(f"ERRO: {msg}")
    sys.exit(rc)


def ler_info(pasta):
    v = {}
    try:
        with open(os.path.join(pasta, "info.txt"), encoding="utf-8-sig", errors="replace") as f:
            for l in f:
                if "=" in l:
                    k, x = l.rstrip("\r\n").split("=", 1)
                    v[k.strip()] = x.strip()
    except OSError:
        pass
    return v


def gravar_info(pasta, d):
    with open(os.path.join(pasta, "info.txt"), "w", encoding="utf-8", newline="\n") as f:
        f.write("".join(f"{k}={str(x).replace(chr(10), ' ')}\n" for k, x in d.items()))


def privado(caminho):
    """Pasta só do dono (Linux); no Windows a pasta-raiz já é só de SYSTEM e Administradores."""
    os.makedirs(caminho, exist_ok=True)
    if os.name != "nt":
        os.chmod(caminho, 0o700)


# ---- listar ----------------------------------------------------------------------------
def resumo_sistema(tipo, i):
    ssl = i.get("ssl", "?")
    partes = [f"HTTPS próprio: {'sim' if ssl == 'sim' else 'não' if ssl in ('nao', 'não') else '?'}"]
    if i.get("porta"):
        partes.append(f"porta {i['porta']}")
    if i.get("endereco") and i["endereco"] not in ("0.0.0.0", ""):
        partes.append(f"escuta em {i['endereco']}")
    if i.get("origem"):
        partes.append(f"veio do servidor {i['origem']}")
    return "; ".join(partes)


def resumo_sentinela(i):
    partes = []
    if i.get("versao"):
        partes.append(f"versão {i['versao']}")
    partes.append(f"sistemas: {i.get('dominios') or 'nenhum ainda'}")
    for k, nome in (("agentes", "agente(s)"), ("bloqueios", "bloqueio(s)"), ("contas", "conta(s) do painel")):
        if i.get(k, "") != "":
            partes.append(f"{i[k]} {nome}")
    if i.get("origem"):
        partes.append(f"veio do servidor {i['origem']}")
    return "; ".join(partes)


def cmd_listar(raiz):
    for tipo in ("esus", "sais", "sentinela"):
        b = os.path.join(raiz, tipo)
        if not os.path.isdir(b):
            continue
        nomes = sorted((n for n in os.listdir(b) if os.path.isfile(os.path.join(b, n, "info.txt"))), reverse=True)
        if "original" in nomes:
            nomes.remove("original")
            nomes.insert(0, "original")
        for n in nomes:
            i = ler_info(os.path.join(b, n))
            res = resumo_sentinela(i) if tipo == "sentinela" else resumo_sistema(tipo, i)
            print("ITEM " + json.dumps({"tipo": tipo, "nome": n, "data": i.get("data", ""), "motivo": i.get("motivo", ""),
                                        "original": n == "original", "resumo": res, "origem": i.get("origem", "")}))
    est = os.path.join(raiz, "sentinela", "restauracao.txt")
    if os.path.isfile(est):
        i = {}
        with open(est, encoding="utf-8", errors="replace") as f:
            for l in f:
                if "=" in l:
                    k, x = l.rstrip("\r\n").split("=", 1)
                    i[k] = x
        print("RESTAURACAO " + json.dumps({k: i.get(k, "") for k in ("estado", "quando", "nome", "mensagem")}))


# ---- backup do Sentinela ----------------------------------------------------------------
def _copiar_listas(origem, destino):
    if not os.path.isdir(origem):
        return
    os.makedirs(destino, exist_ok=True)
    for n in os.listdir(origem):
        o = os.path.join(origem, n)
        if LISTAS_FORA.match(n) or not os.path.isfile(o):
            continue
        shutil.copy2(o, os.path.join(destino, n))


def _contar(listas):
    def linhas(n):
        try:
            with open(os.path.join(listas, n), encoding="utf-8", errors="replace") as f:
                return sum(1 for l in f if l.strip() and not l.lstrip().startswith("#"))
        except OSError:
            return 0
    return linhas("agentes.conf"), linhas("bloqueados.conf")


def _dominios(env, penv):
    v = {}
    for a in (env, penv):
        try:
            with open(a, encoding="utf-8-sig", errors="replace") as f:
                for l in f:
                    m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)\s*=\s*(.*?)\s*$", l)
                    if m:
                        v[m.group(1)] = m.group(2).strip('"')
        except OSError:
            pass
    sis = [s.strip().upper() for s in re.split(r"[ ,;]+", v.get("SISTEMAS", "")) if s.strip()]
    return " ".join(v.get(f"{s}_DOMINIO", "") for s in sis if v.get(f"{s}_ATIVO", "1") == "1" and v.get(f"{s}_DOMINIO"))


def _copiar_banco(dados, destino):
    """Cópia consistente do banco do painel (API de backup do SQLite) e da chave do 2FA."""
    db = os.path.join(dados, "painel.db")
    if not os.path.isfile(db):
        return 0
    os.makedirs(destino, exist_ok=True)
    o = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    d = sqlite3.connect(os.path.join(destino, "painel.db"))
    try:
        o.backup(d)
        n = d.execute("select count(*) from usuarios").fetchone()[0] if d.execute(
            "select 1 from sqlite_master where type='table' and name='usuarios'").fetchone() else 0
    finally:
        d.close()
        o.close()
    if os.path.isfile(os.path.join(dados, "chave-2fa")):
        shutil.copy2(os.path.join(dados, "chave-2fa"), os.path.join(destino, "chave-2fa"))
    return n


def guardar_sentinela(raiz, motivo, env, penv, listas, extras, dados, versao):
    b = os.path.join(raiz, "sentinela")
    privado(raiz)
    privado(b)
    base = os.path.join(b, agora_br("%Y%m%d-%H%M%S") + "-" + re.sub(r"[^a-z0-9-]", "", motivo.lower())[:30])
    d, n = base, 0
    while os.path.exists(d):
        n += 1
        d = f"{base}-{n}"
    os.makedirs(d)
    for o, nome in ((env, "sentinela.env"), (penv, "painel.env")):
        if os.path.isfile(o):
            shutil.copy2(o, os.path.join(d, nome))
    _copiar_listas(listas, os.path.join(d, "listas"))
    if os.path.isdir(extras):
        shutil.copytree(extras, os.path.join(d, "extras"))
    contas = _copiar_banco(dados, os.path.join(d, "painel"))
    ag, bl = _contar(os.path.join(d, "listas"))
    gravar_info(d, {"data": agora_br(), "motivo": motivo, "versao": versao, "servidor": socket.gethostname(),
                    "sistema_operacional": "Windows" if os.name == "nt" else "Linux",
                    "dominios": _dominios(env, penv), "agentes": ag, "bloqueios": bl, "contas": contas})
    # guarda os MANTER mais recentes (os importados e os das desinstalações ficam: podem ser a única
    # cópia do servidor antigo ou da configuração de antes de desinstalar)
    feitos = sorted(x for x in os.listdir(b) if re.match(r"^\d{8}-\d{6}", x)
                    and "importado" not in x and not x[16:].startswith("desinstalacao"))
    for x in feitos[:-MANTER]:
        shutil.rmtree(os.path.join(b, x), ignore_errors=True)
    return d


# ---- cifra do pacote (a mesma construção do 2FA do painel) --------------------------------
def _derivar(mestra, nome):
    return hmac.new(mestra, b"sentinela-cifra:" + nome, hashlib.sha256).digest()


def _fluxo(chave, nonce, tamanho):
    partes, ctr, n = [], 0, 0
    while n < tamanho:
        p = hmac.new(chave, nonce + ctr.to_bytes(8, "big"), hashlib.sha256).digest()
        partes.append(p)
        n += len(p)
        ctr += 1
    return b"".join(partes)[:tamanho]


def _xor(a, b):
    return (int.from_bytes(a, "big") ^ int.from_bytes(b, "big")).to_bytes(len(a), "big") if a else b""


def cifrar(senha, dados):
    sal, nonce = os.urandom(16), os.urandom(16)
    mestra = hashlib.pbkdf2_hmac("sha256", senha.encode("utf-8"), sal, ITERACOES)
    c = _xor(dados, _fluxo(_derivar(mestra, b"enc"), nonce, len(dados)))
    etiqueta = hmac.new(_derivar(mestra, b"mac"), b"v1" + nonce + c, hashlib.sha256).digest()
    return CABECALHO + sal + ITERACOES.to_bytes(4, "big") + b"v1" + nonce + c + etiqueta


def decifrar(senha, blob):
    if not blob.startswith(CABECALHO):
        raise ValueError("o arquivo não é um pacote de migração do Sentinela Lite")
    r = blob[len(CABECALHO):]
    if len(r) < 16 + 4 + 2 + 16 + 32:
        raise ValueError("pacote incompleto")
    sal, it, ver, nonce, c, etiqueta = r[:16], int.from_bytes(r[16:20], "big"), r[20:22], r[22:38], r[38:-32], r[-32:]
    if ver != b"v1" or not 100000 <= it <= 5000000:
        raise ValueError("versão do pacote desconhecida")
    mestra = hashlib.pbkdf2_hmac("sha256", senha.encode("utf-8"), sal, it)
    if not hmac.compare_digest(etiqueta, hmac.new(_derivar(mestra, b"mac"), ver + nonce + c, hashlib.sha256).digest()):
        raise ValueError("senha errada ou pacote alterado")
    return _xor(c, _fluxo(_derivar(mestra, b"enc"), nonce, len(c)))


def ler_senha(arq):
    with open(arq, encoding="utf-8") as f:
        s = f.read().rstrip("\r\n")
    if len(s) < 10:
        erro("a senha do pacote precisa ter pelo menos 10 caracteres")
    return s


# ---- exportar / importar -----------------------------------------------------------------
def _ultimo(b):
    nomes = sorted(n for n in os.listdir(b) if n != "original" and os.path.isfile(os.path.join(b, n, "info.txt"))) if os.path.isdir(b) else []
    return nomes[-1] if nomes else ""


def _zip_pasta(z, pasta, prefixo):
    for r, _, arqs in os.walk(pasta):
        for a in arqs:
            c = os.path.join(r, a)
            z.write(c, prefixo + "/" + os.path.relpath(c, pasta).replace(os.sep, "/"))


def cmd_exportar(raiz, arq_senha, destino, instantaneo):
    senha = ler_senha(arq_senha)
    mem = io.BytesIO()
    itens = {"sentinela": os.path.basename(instantaneo), "sistemas": {}}
    with zipfile.ZipFile(mem, "w", zipfile.ZIP_DEFLATED) as z:
        _zip_pasta(z, instantaneo, "sentinela")
        for tipo in ("esus", "sais"):
            b = os.path.join(raiz, tipo)
            esc = [n for n in ("original", _ultimo(b)) if n and os.path.isdir(os.path.join(b, n))]
            for n in esc:
                _zip_pasta(z, os.path.join(b, n), f"sistemas/{tipo}/{n}")
            if esc:
                itens["sistemas"][tipo] = esc
        z.writestr("manifesto.json", json.dumps({"formato": 1, "data": agora_br(), "servidor": socket.gethostname(),
                                                  "itens": itens}, ensure_ascii=False, indent=1))
    blob = cifrar(senha, mem.getvalue())
    with open(destino, "wb") as f:
        f.write(blob)
    if os.name != "nt":
        os.chmod(destino, 0o644)   # dentro da pasta temporária da conta do painel (só ela entra)
    saida(f"OK: pacote de migração criado ({len(blob) // 1024} KB).")


def _nome_seguro(n):
    p = n.split("/")
    return (not n.startswith("/") and "\\" not in n and ":" not in n and all(x not in ("", ".", "..") for x in p)
            and len(n) < 300)


def cmd_importar(raiz, arq_senha, pacote):
    senha = ler_senha(arq_senha)
    if os.path.getsize(pacote) > LIMITE_PACOTE:
        erro("pacote grande demais")
    with open(pacote, "rb") as f:
        blob = f.read()
    try:
        dados = decifrar(senha, blob)
    except ValueError as x:
        erro(str(x))
    z = zipfile.ZipFile(io.BytesIO(dados))
    nomes = z.namelist()
    if "manifesto.json" not in nomes or not all(_nome_seguro(n) for n in nomes):
        erro("pacote com conteúdo inesperado")
    if sum(i.file_size for i in z.infolist()) > 4 * LIMITE_PACOTE:
        erro("pacote grande demais")
    man = json.loads(z.read("manifesto.json").decode("utf-8"))
    origem = re.sub(r"[^A-Za-z0-9._-]", "", str(man.get("servidor", "")))[:60] or "outro-servidor"
    carimbo = agora_br("%Y%m%d-%H%M%S")
    privado(raiz)
    destinos = {}
    for n in nomes:
        p = n.split("/")
        if p[0] == "sentinela" and len(p) >= 2:
            destinos.setdefault("sentinela", os.path.join(raiz, "sentinela", f"{carimbo}-importado"))
        elif p[0] == "sistemas" and len(p) >= 4 and p[1] in ("esus", "sais") and RX_NOME.match(p[2]):
            destinos.setdefault((p[1], p[2]), os.path.join(raiz, p[1], f"{carimbo}-importado-{p[2][:40]}"))
        elif n != "manifesto.json":
            erro(f"pacote com conteúdo inesperado: {n}")
    if "sentinela" not in destinos:
        erro("o pacote não tem a configuração do Sentinela")
    for n in nomes:
        if n.endswith("/") or n == "manifesto.json":
            continue
        p = n.split("/")
        if p[0] == "sentinela":
            alvo = os.path.join(destinos["sentinela"], *p[1:])
        else:
            alvo = os.path.join(destinos[(p[1], p[2])], *p[3:])
        os.makedirs(os.path.dirname(alvo), exist_ok=True)
        with open(alvo, "wb") as f:
            f.write(z.read(n))
    for k, d in destinos.items():
        privado(os.path.dirname(d))
        i = ler_info(d)
        original = isinstance(k, tuple) and k[1] == "original"
        i["motivo"] = f"importado do servidor {origem}" + (" (como estava ORIGINALMENTE lá)" if original else "")
        i["origem"] = origem
        i["data_original"] = i.get("data", "")
        i["data"] = agora_br()
        gravar_info(d, i)
    saida(f"NOME={os.path.basename(destinos['sentinela'])}")
    saida(f"OK: pacote do servidor {origem} importado.")


# ---- restaurar o Sentinela ----------------------------------------------------------------
def cmd_restaurar_sentinela(raiz, nome, env, penv, listas, extras, dados):
    if not RX_NOME.match(nome):
        erro("nome de backup inválido")
    d = os.path.join(raiz, "sentinela", nome)
    if not os.path.isfile(os.path.join(d, "info.txt")) or not os.path.isfile(os.path.join(d, "sentinela.env")):
        erro(f"backup do Sentinela não encontrado: {nome}")
    shutil.copy2(os.path.join(d, "sentinela.env"), env)
    if os.path.isfile(os.path.join(d, "painel.env")):
        shutil.copy2(os.path.join(d, "painel.env"), penv)
    elif os.path.isfile(penv):
        os.remove(penv)
    if os.path.isdir(os.path.join(d, "listas")):
        _copiar_listas(os.path.join(d, "listas"), listas)
    if os.path.isdir(os.path.join(d, "extras")):
        shutil.rmtree(extras, ignore_errors=True)
        shutil.copytree(os.path.join(d, "extras"), extras)
    # contas do painel: o próprio painel troca o banco ao reiniciar (não dá com ele aberto)
    if os.path.isfile(os.path.join(d, "painel", "painel.db")):
        r = os.path.join(dados, "restaurar")
        shutil.rmtree(r, ignore_errors=True)
        shutil.copytree(os.path.join(d, "painel"), r)
        saida("PAINEL=1")
    saida(f"OK: arquivos do backup {nome} no lugar.")


def main(a):
    try:
        if len(a) == 2 and a[0] == "listar":
            return cmd_listar(a[1])
        if len(a) == 9 and a[0] == "guardar-sentinela":
            print(guardar_sentinela(*a[1:]))
            return
        if len(a) == 5 and a[0] == "exportar":
            return cmd_exportar(*a[1:])
        if len(a) == 4 and a[0] == "importar":
            return cmd_importar(*a[1:])
        if len(a) == 8 and a[0] == "restaurar-sentinela":
            return cmd_restaurar_sentinela(*a[1:])
    except (OSError, sqlite3.Error, zipfile.BadZipFile, json.JSONDecodeError) as x:
        erro(str(x))
    erro("uso: listar | guardar-sentinela | exportar | importar | restaurar-sentinela (veja o início do arquivo)")


if __name__ == "__main__":
    main(sys.argv[1:])
