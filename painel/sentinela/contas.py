"""Administrador único (master), login, esperas por login + IP, sessões e 2FA.

Regras (plano, seção 3.5):
- um só administrador: o índice usuarios_um_master recusa um segundo, mesmo inserido direto;
- criação só no servidor (CLI/instalador) ou pelo assistente com chave de uso único;
- erro de login não revela se o login existe (mesma mensagem, tempo parecido);
- esperas contam por login + IP: quem erra de fora não tranca quem entra de dentro;
- 2FA (TOTP) ligável: depois de cadastrado, passa a ser exigido; desligar só no servidor;
- enquanto não houver 2FA cadastrado, só a rede interna entra (quem decide se a origem é
  interna é o nginx, que passa o cabeçalho X-AR-Interna)."""
import hashlib
import hmac
import ipaddress
import os
import sqlite3

from . import auditoria, cifra, hora, identidade, senhas, totp

MAX_SESSAO = 8 * 3600
ESPERA_DEPOIS_DE = 3          # erros seguidos antes da primeira espera
ESPERA_MAX = 15 * 60
FORA = "*fora"                # soma de TODAS as tentativas de fora da rede interna (força bruta distribuída)
FORA_DEPOIS_DE = 10           # de fora, somando todos os IPs: espera a partir da 10ª
SESSAO_2FA_MAX = 5            # códigos errados na mesma sessão de login: a sessão cai
# Mensagens de entrada: nunca dizem SE o erro foi no login ou na senha, nem se a senha estava certa.
MSG_GENERICA = "Login ou senha incorretos."
# de fora da rede interna: a MESMA resposta para senha errada e para "senha certa, mas sem 2FA"
MSG_FORA = ("Login ou senha incorretos. Fora da rede interna, só entra quem tem a verificação em duas etapas "
            "ligada (ligue em Minha conta, entrando pela rede interna).")
MSG_CODIGO = "Código incorreto ou já usado."


class ErroConta(Exception):
    pass


def _agora():
    return int(hora.agora())


def _h(token):
    return hashlib.sha256(token.encode()).hexdigest()


# ---------------------------------------------------------------- administrador
def admin(banco):
    return banco.um("SELECT * FROM usuarios WHERE papel = 'master'")


def recusar_se_ja_existe(banco):
    a = admin(banco)
    if a:
        raise ErroConta(f"o painel já tem um administrador (login: {identidade.mascarar(a['login_tipo'], a['login'])}). "
                        "Para trocar a senha ou o 2FA: acesso-restrito painel redefinir-senha | redefinir-2fa")


_ALFABETO_SENHA = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"   # sem 0/O, 1/l/I


def gerar_senha():
    """Senha provisória forte e fácil de copiar: 4 grupos de 5 (cerca de 115 bits)."""
    import secrets
    return "-".join("".join(secrets.choice(_ALFABETO_SENHA) for _ in range(5)) for _ in range(4))


def criar_admin(banco, login_texto, senha, quem, provisoria=False):
    recusar_se_ja_existe(banco)
    tipo, login, prob = identidade.normalizar(login_texto)
    if prob:
        raise ErroConta(prob)
    p = senhas.problema(senha, login)
    if p:
        raise ErroConta(p)
    try:
        banco.exec("INSERT INTO usuarios(login, login_tipo, senha_hash, papel, criado_em, senha_trocada_em, trocar_senha) "
                   "VALUES (?,?,?,?,?,?,?)", login, tipo, senhas.gerar_hash(senha), "master", _agora(), _agora(), int(provisoria))
    except sqlite3.IntegrityError:
        raise ErroConta("o painel já tem um administrador")
    auditoria.registrar(banco, "criar-admin", "ok", usuario=quem, alvo=identidade.mascarar(tipo, login))


def redefinir_senha(banco, senha, quem, provisoria=False):
    a = admin(banco)
    if not a:
        raise ErroConta("o painel ainda não tem administrador (crie com: acesso-restrito painel criar-admin)")
    p = senhas.problema(senha, a["login"])
    if p:
        raise ErroConta(p)
    banco.exec("UPDATE usuarios SET senha_hash = ?, senha_trocada_em = ?, trocar_senha = ? WHERE id = ?",
               senhas.gerar_hash(senha), _agora(), int(provisoria), a["id"])
    banco.exec("DELETE FROM sessoes WHERE usuario_id = ?", a["id"])   # encerra todas as sessões
    auditoria.registrar(banco, "redefinir-senha", "ok", usuario=quem, detalhes={"sessoes": "encerradas"})


def redefinir_2fa(banco, quem):
    """Apaga o 2FA (perdeu o celular / desligar). O próximo login cadastra de novo, se exigido."""
    a = admin(banco)
    if not a:
        raise ErroConta("o painel ainda não tem administrador")
    banco.exec("UPDATE usuarios SET totp_segredo_cifrado = NULL, totp_ultimo_passo = NULL WHERE id = ?", a["id"])
    banco.exec("DELETE FROM codigos_recuperacao WHERE usuario_id = ?", a["id"])
    banco.exec("DELETE FROM sessoes WHERE usuario_id = ?", a["id"])
    auditoria.registrar(banco, "redefinir-2fa", "ok", usuario=quem)


def desbloquear(banco, quem):
    n = banco.exec("DELETE FROM esperas_login").rowcount
    auditoria.registrar(banco, "desbloquear-login", "ok", usuario=quem, detalhes={"esperas_zeradas": n})
    return n


def trocar_login(banco, usuario_id, novo_texto, quem, ip):
    tipo, login, prob = identidade.normalizar(novo_texto)
    if prob:
        raise ErroConta(prob)
    a = banco.um("SELECT * FROM usuarios WHERE id = ?", usuario_id)
    try:
        banco.exec("UPDATE usuarios SET login = ?, login_tipo = ? WHERE id = ?", login, tipo, usuario_id)
    except sqlite3.IntegrityError:
        raise ErroConta("esse login já está em uso")
    auditoria.registrar(banco, "trocar-login", "ok", usuario=quem, ip=ip,
                        detalhes={"de": identidade.mascarar(a["login_tipo"], a["login"]), "para": identidade.mascarar(tipo, login)})
    return identidade.mascarar(tipo, login)


def definir_senha_provisoria(banco, usuario_id, nova, quem, ip, manter_token):
    """Primeiro acesso com a senha provisória do instalador: a senha nova (a atual já foi conferida no login)."""
    a = banco.um("SELECT * FROM usuarios WHERE id = ?", usuario_id)
    if not a["trocar_senha"]:
        raise ErroConta("a senha já foi definida")
    p = senhas.problema(nova, a["login"])
    if p:
        raise ErroConta(p)
    if senhas.conferir(nova, a["senha_hash"]):
        raise ErroConta("a senha nova precisa ser diferente da provisória")
    banco.exec("UPDATE usuarios SET senha_hash = ?, senha_trocada_em = ?, trocar_senha = 0 WHERE id = ?",
               senhas.gerar_hash(nova), _agora(), usuario_id)
    banco.exec("DELETE FROM sessoes WHERE usuario_id = ? AND token_hash <> ?", usuario_id, _h(manter_token or ""))
    auditoria.registrar(banco, "definir-senha", "ok", usuario=quem, ip=ip, detalhes={"de": "senha provisória"})


def trocar_senha(banco, usuario_id, atual, nova, quem, ip, manter_token=None):
    a = banco.um("SELECT * FROM usuarios WHERE id = ?", usuario_id)
    if not senhas.conferir(atual, a["senha_hash"]):
        raise ErroConta("a senha atual não confere")
    p = senhas.problema(nova, a["login"])
    if p:
        raise ErroConta(p)
    banco.exec("UPDATE usuarios SET senha_hash = ?, senha_trocada_em = ?, trocar_senha = 0 WHERE id = ?",
               senhas.gerar_hash(nova), _agora(), usuario_id)
    # as outras sessões caem; a atual continua
    banco.exec("DELETE FROM sessoes WHERE usuario_id = ? AND token_hash <> ?", usuario_id, _h(manter_token or ""))
    auditoria.registrar(banco, "trocar-senha", "ok", usuario=quem, ip=ip)


# ---------------------------------------------------------------- esperas (força bruta)
def _ip_chave(ip):
    """IPv6 conta pelo /64 inteiro: quem tem um /64 tem bilhões de endereços para trocar."""
    try:
        a = ipaddress.ip_address(ip)
        if a.version == 6 and not a.ipv4_mapped:
            return str(ipaddress.ip_network(f"{a}/64", strict=False))
    except ValueError:
        pass
    return ip


def _pares(login, ip, interna):
    p = [(login, _ip_chave(ip), ESPERA_DEPOIS_DE)]
    if not interna:
        p.append(("*", _ip_chave(ip), ESPERA_DEPOIS_DE))
        p.append(("*", FORA, FORA_DEPOIS_DE))
    return p


def espera_restante(banco, login, ip, interna=True):
    resta = 0
    for lg, k, _ in _pares(login, ip, interna):
        r = banco.um("SELECT ate FROM esperas_login WHERE login = ? AND ip = ?", lg, k)
        resta = max(resta, (r["ate"] if r else 0) - _agora())
    return resta


def _somar(banco, login, k, depois):
    r = banco.um("SELECT falhas FROM esperas_login WHERE login = ? AND ip = ?", login, k)
    falhas = (r["falhas"] if r else 0) + 1
    ate = 0
    if falhas >= depois:
        ate = _agora() + min(ESPERA_MAX, 60 * 2 ** min(10, falhas - depois))   # 1, 2, 4, 8, 15 min
    banco.exec("INSERT INTO esperas_login(login, ip, falhas, ate) VALUES (?,?,?,?) "
               "ON CONFLICT(login, ip) DO UPDATE SET falhas = excluded.falhas, ate = excluded.ate", login, k, falhas, ate)


def reservar(banco, login, ip, interna=True):
    """Conta a tentativa ANTES de conferir, de uma vez só (trava): 40 pedidos em paralelo não
    testam 40 senhas. Devolve os segundos de espera (0 = pode tentar). Acertar zera a conta."""
    with banco.trava_escrita:
        resta = espera_restante(banco, login, ip, interna)
        if resta:
            return resta
        for lg, k, depois in _pares(login, ip, interna):
            _somar(banco, lg, k, depois)
    return 0


def _minutos(resta):
    return max(1, resta // 60 + (1 if resta % 60 else 0))


def _acertou(banco, login, ip, interna=True):
    banco.exec("DELETE FROM esperas_login WHERE login = ? AND ip IN (?, ?, ?)", login, ip, _ip_chave(ip), FORA)
    if not interna:
        banco.exec("DELETE FROM esperas_login WHERE login = '*' AND ip IN (?, ?)", _ip_chave(ip), FORA)


def falha_na_sessao(banco, token):
    """Mais um código errado nesta sessão de login. Devolve True quando passou do limite
    (a sessão deve cair: trocar de IP a cada tentativa não ajuda)."""
    k = _h(token or "")[:32]
    with banco.trava_escrita:
        _somar(banco, "#sessao", k, 10 ** 6)
        n = banco.um("SELECT falhas FROM esperas_login WHERE login = '#sessao' AND ip = ?", k)["falhas"]
    if n >= SESSAO_2FA_MAX:
        banco.exec("DELETE FROM esperas_login WHERE login = '#sessao' AND ip = ?", k)
        return True
    return False


def _tentativa(banco, ip, login, ok, motivo):
    banco.exec("INSERT INTO tentativas_login(ip, login, quando, ok, motivo) VALUES (?,?,?,?,?)", ip, login[:254], _agora(), int(ok), motivo)
    banco.exec("DELETE FROM tentativas_login WHERE quando < ?", _agora() - 90 * 86400)


# ---------------------------------------------------------------- login
def entrar(banco, login_texto, senha, ip, interna, exige_2fa_cfg=False):
    """Primeira etapa (login + senha). Devolve (etapa, usuario) com etapa em
    'ok' | '2fa' | 'cadastro2fa'. Erros: ErroConta com mensagem segura para a tela."""
    tipo, login, prob = identidade.normalizar(login_texto)
    chave = login or (login_texto or "")[:64].lower()
    resta = reservar(banco, chave, ip, interna)
    if resta:
        _tentativa(banco, ip, chave, False, "em espera")
        raise ErroConta(f"muitas tentativas erradas; tente de novo em {_minutos(resta)} min")
    a = admin(banco)
    alvo = a if (a and not prob and hmac.compare_digest(a["login"], login)) else None
    ok = senhas.conferir(senha, alvo["senha_hash"] if alvo else None)   # sempre roda o scrypt
    falha = MSG_GENERICA if interna else MSG_FORA
    if not ok or not alvo or not alvo["ativo"]:
        _tentativa(banco, ip, chave, False, "senha ou login")
        auditoria.registrar(banco, "login", "falha", usuario=identidade.mascarar(tipo, login) if login else "?", ip=ip,
                            detalhes={"motivo": "login ou senha"})
        raise ErroConta(falha)
    tem_2fa = bool(alvo["totp_segredo_cifrado"])
    if not tem_2fa and not interna:
        # 2FA não cadastrado: só de dentro (ninguém de fora cadastra o próprio celular)
        _tentativa(banco, ip, chave, False, "fora sem 2FA")
        auditoria.registrar(banco, "login", "negado", usuario=_rotulo_conta(alvo), ip=ip,
                            detalhes={"motivo": "acesso de fora sem 2FA cadastrado"})
        raise ErroConta(falha)   # igual à senha errada: não confirma a quem está de fora que a senha estava certa
    if tem_2fa:
        return "2fa", alvo
    if exige_2fa_cfg:
        return "cadastro2fa", alvo
    return "ok", alvo


def _rotulo_conta(u):
    """Quem, na auditoria: o nome como é; CPF e e-mail mascarados (LGPD)."""
    return u["login"] if u["login_tipo"] == "nome" else identidade.mascarar(u["login_tipo"], u["login"])


def concluir_login(banco, alvo, ip, chave_espera):
    _acertou(banco, chave_espera, ip)
    banco.exec("UPDATE usuarios SET ultimo_login = ?, ultimo_ip = ? WHERE id = ?", _agora(), ip, alvo["id"])
    _tentativa(banco, ip, alvo["login"], True, "ok")
    auditoria.registrar(banco, "login", "ok", usuario=_rotulo_conta(alvo), ip=ip)


def conferir_segundo_fator(banco, mestra, usuario_id, codigo, ip, interna=True):
    """Código do autenticador ou de recuperação. True se aceito (marca como usado)."""
    a = banco.um("SELECT * FROM usuarios WHERE id = ?", usuario_id)
    quem = identidade.mascarar(a["login_tipo"], a["login"])
    resta = reservar(banco, a["login"], ip, interna)
    if resta:
        raise ErroConta(f"muitas tentativas erradas; tente de novo em {_minutos(resta)} min")
    c = (codigo or "").strip()
    if a["totp_segredo_cifrado"] and len("".join(ch for ch in c if ch.isdigit())) == 6 and not any(ch.isalpha() for ch in c):
        segredo = cifra.decifrar(mestra, a["totp_segredo_cifrado"]).decode()
        with banco.trava_escrita:   # o mesmo código não vale duas vezes, nem em duas abas ao mesmo tempo
            atual = banco.um("SELECT totp_ultimo_passo FROM usuarios WHERE id = ?", usuario_id)["totp_ultimo_passo"]
            p = totp.conferir(segredo, c, atual)
            if p is not None:
                banco.exec("UPDATE usuarios SET totp_ultimo_passo = ? WHERE id = ?", p, usuario_id)
                _acertou(banco, a["login"], ip, interna)
                return True
    elif any(ch.isalpha() for ch in c):
        h = totp.hash_recuperacao(c, mestra)
        with banco.trava_escrita:
            r = banco.um("SELECT rowid FROM codigos_recuperacao WHERE usuario_id = ? AND hash = ? AND usado_em IS NULL", usuario_id, h)
            if r:
                banco.exec("UPDATE codigos_recuperacao SET usado_em = ? WHERE rowid = ?", _agora(), r["rowid"])
                restam = banco.um("SELECT COUNT(*) n FROM codigos_recuperacao WHERE usuario_id = ? AND usado_em IS NULL", usuario_id)["n"]
                auditoria.registrar(banco, "codigo-recuperacao-usado", "ok", usuario=quem, ip=ip, detalhes={"restam": restam})
                _acertou(banco, a["login"], ip, interna)
                return True
    _tentativa(banco, ip, a["login"], False, "código")
    auditoria.registrar(banco, "login", "falha", usuario=quem, ip=ip, detalhes={"motivo": "código do 2FA"})
    return False


def cadastrar_2fa(banco, mestra, usuario_id, segredo, codigo, ip):
    """Ativa o 2FA se o código do aplicativo confere. Devolve os 10 códigos de recuperação."""
    p = totp.conferir(segredo, codigo)
    if p is None:
        raise ErroConta("o código não confere: confira a hora do celular e digite o código atual do aplicativo")
    codigos = totp.novos_codigos_recuperacao()
    with banco.trava_escrita:
        c = banco.con()
        c.execute("BEGIN IMMEDIATE")
        try:
            c.execute("UPDATE usuarios SET totp_segredo_cifrado = ?, totp_ultimo_passo = ? WHERE id = ?",
                      (cifra.cifrar(mestra, segredo.encode()), p, usuario_id))
            c.execute("DELETE FROM codigos_recuperacao WHERE usuario_id = ?", (usuario_id,))
            c.executemany("INSERT INTO codigos_recuperacao(usuario_id, hash) VALUES (?, ?)",
                          [(usuario_id, totp.hash_recuperacao(x, mestra)) for x in codigos])
            c.execute("COMMIT")
        except Exception:
            c.execute("ROLLBACK")
            raise
    a = banco.um("SELECT * FROM usuarios WHERE id = ?", usuario_id)
    auditoria.registrar(banco, "2fa-cadastrado", "ok", usuario=_rotulo_conta(a), ip=ip)
    return codigos


# ---------------------------------------------------------------- sessões
def criar_sessao(banco, usuario_id, ip, navegador, etapa="ok"):
    token = os.urandom(32).hex()
    csrf = os.urandom(32).hex()
    agora = _agora()
    banco.exec("INSERT INTO sessoes(token_hash, usuario_id, csrf, ip, navegador, criada_em, ultima_atividade, etapa) VALUES (?,?,?,?,?,?,?,?)",
               _h(token), usuario_id, csrf, ip, (navegador or "")[:200], agora, agora, etapa)
    banco.exec("DELETE FROM sessoes WHERE criada_em < ?", agora - MAX_SESSAO)
    return token


def sessao(banco, token, inatividade_s):
    """Sessão válida (renova a atividade) ou None. Expira por inatividade e pelo máximo de 8 h."""
    if not token or len(token) != 64:
        return None
    r = banco.um("SELECT s.*, u.login, u.login_tipo, u.ativo, u.trocar_senha, (u.totp_segredo_cifrado IS NOT NULL) AS tem_2fa "
                 "FROM sessoes s JOIN usuarios u ON u.id = s.usuario_id WHERE token_hash = ?", _h(token))
    agora = _agora()
    limite_inativo = inatividade_s if r is None or r["etapa"] == "ok" else 300   # etapas do login: 5 min
    if not r or not r["ativo"] or agora - r["ultima_atividade"] > limite_inativo or agora - r["criada_em"] > MAX_SESSAO:
        if r:
            banco.exec("DELETE FROM sessoes WHERE token_hash = ?", _h(token))
        return None
    banco.exec("UPDATE sessoes SET ultima_atividade = ? WHERE token_hash = ?", agora, _h(token))
    return r


def trocar_token(banco, token_antigo, etapa="ok"):
    """Novo token a cada mudança de etapa (login, 2FA): o antigo deixa de valer."""
    r = banco.um("SELECT * FROM sessoes WHERE token_hash = ?", _h(token_antigo))
    if not r:
        return None
    novo = os.urandom(32).hex()
    banco.exec("UPDATE sessoes SET token_hash = ?, etapa = ?, csrf = ?, ultima_atividade = ?, totp_pendente = NULL WHERE token_hash = ?",
               _h(novo), etapa, os.urandom(32).hex(), _agora(), _h(token_antigo))
    return novo


def encerrar(banco, token):
    banco.exec("DELETE FROM sessoes WHERE token_hash = ?", _h(token or ""))


def encerrar_outras(banco, usuario_id, token_atual):
    return banco.exec("DELETE FROM sessoes WHERE usuario_id = ? AND token_hash <> ?", usuario_id, _h(token_atual)).rowcount


def elevar(banco, token, minutos=5):
    banco.exec("UPDATE sessoes SET elevada_ate = ? WHERE token_hash = ?", _agora() + minutos * 60, _h(token))
