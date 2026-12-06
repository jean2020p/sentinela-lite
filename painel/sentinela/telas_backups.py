"""Tela Backups: o que foi guardado de cada sistema e do próprio Sentinela, e a migração.

Três partes, separadas de propósito:
1. Sistemas como estavam ORIGINALMENTE (antes do Sentinela mexer em qualquer coisa): o backup
   "original" do e-SUS e do SAIS, guardado na primeira vez e nunca apagado.
2. Sistemas: configurações guardadas depois (na instalação, a pedido, antes de cada ajuste ou
   restauração, e as que vieram de outro servidor no pacote de migração).
3. Sentinela Lite: a configuração da proteção (.env, configuração do painel, listas, páginas
   próprias e contas do painel), com o pacote de migração para outro servidor.

Restaurar um sistema: a ferramenta guarda o estado atual antes e espera o sistema voltar a
responder. Restaurar o Sentinela roda em segundo plano (o painel reinicia no fim).
"""
import json
import re
import time

from . import contas, executor, hora, senhas
from .paginas import campo, cartao, e, form, icone, oculto, selo, tabela
from .telas_config import _pagina, _u

NOMES = {"esus": "e-SUS PEC", "sais": "SAIS", "sentinela": "Sentinela Lite"}
MOTIVOS = {
    "deteccao": "Guardado na instalação do Sentinela",
    "manual": "Guardado a pedido",
    "antes-de-preparar": "Antes do ajuste para ficar atrás da proxy",
    "antes-de-reverter": "Antes de restaurar outro backup",
    "antes-de-restaurar": "Antes de restaurar outro backup",
    "migracao": "Guardado para um pacote de migração",
}


def _motivo(m):
    return MOTIVOS.get(m, m[:1].upper() + m[1:] if m else "-")


def _quem(h):
    u = _u(h)
    return u["login"] if u["login_tipo"] == "nome" else "admin"


def listar(h):
    """(itens, restauracao, falha): itens = [{tipo, nome, data, motivo, original, resumo, origem}]."""
    try:
        r = h.painel.executor.executar("backups-listar", {})
    except executor.ErroAcao as x:
        return [], None, str(x)
    itens, rest = [], None
    for l in (r.saida or "").splitlines():
        try:
            if l.startswith("ITEM "):
                i = json.loads(l[5:])
                if i.get("tipo") in NOMES and executor.RX_BACKUP.fullmatch(str(i.get("nome", ""))):
                    itens.append(i)
            elif l.startswith("RESTAURACAO "):
                rest = json.loads(l[12:])
        except ValueError:
            continue
    return itens, rest, ("" if r.ok else r.mensagem())


def _botao_restaurar(h, i):
    nome = NOMES[i["tipo"]]
    if i["tipo"] == "sentinela":
        conf = ("Restaurar o Sentinela para este backup? A configuração da proteção, as listas e as contas do painel voltam "
                "ao que eram nele (o estado atual é guardado antes, dá para desfazer). Leva alguns minutos; o painel "
                "reinicia e pode pedir para entrar de novo.")
    else:
        conf = (f"Restaurar a configuração do {nome} de {i.get('data', '')}? O {nome} será reiniciado. Antes, a configuração "
                f"atual dele é guardada (dá para desfazer). Atenção: se este backup usa as portas 80/443 e a proxy já atende "
                f"o {nome} nelas, remova o host em Hosts antes.")
    return form("/backups/restaurar", h.sessao["csrf"], oculto("sistema", i["tipo"]) + oculto("nome", i["nome"]),
                "Restaurar este", "", conf, "perigo-leve")


def _linhas(h, itens, mostrar_sistema=False):
    linhas = []
    for i in itens:
        orig = f' <span class="sub">veio do servidor {e(i["origem"])}</span>' if i.get("origem") else ""
        linhas.append((f'<tr><td>{e(NOMES[i["tipo"]])}</td>' if mostrar_sistema else "<tr>")
                      + f'<td class="data">{e(i.get("data", ""))}</td><td>{e(_motivo(i.get("motivo", "")))}{orig}</td>'
                      f'<td>{e(i.get("resumo", ""))}</td><td class="acoes">{_botao_restaurar(h, i)}</td></tr>')
    return linhas


def _situacao(rest):
    if not rest or not rest.get("estado"):
        return ""
    msg = e(rest.get("mensagem", ""))
    if rest["estado"] == "andamento":
        return (f'<div class="msg msg-aviso">{icone("relogio")}<p><strong>Restauração do Sentinela em andamento</strong> '
                f'({e(rest.get("nome", ""))}, desde {e(rest.get("quando", ""))}): {msg}. Atualize esta página em alguns '
                f'minutos.</p></div>')
    if rest["estado"] == "erro":
        return (f'<div class="msg msg-erro">{icone("alerta")}<p><strong>A última restauração do Sentinela não deu certo</strong> '
                f'({e(rest.get("quando", ""))}): {msg}</p></div>')
    return (f'<div class="msg msg-ok">{icone("ok")}<p><strong>Última restauração do Sentinela concluída</strong> '
            f'({e(rest.get("quando", ""))}): {msg}</p></div>')


def backups_get(h):
    itens, rest, falha = listar(h)
    cs = h.sessao["csrf"]
    from . import implantar   # detecção do e-SUS e do SAIS (com cache)
    achados = {d["codigo"]: d for d in implantar.detectados(h)}
    corpo = _situacao(rest)
    if falha:
        corpo += f'<div class="msg msg-erro">{icone("alerta")}<p>Não foi possível ler os backups: {e(falha)}</p></div>'

    # 1) como os sistemas estavam ORIGINALMENTE
    originais = [i for i in itens if i["tipo"] in ("esus", "sais") and i.get("original")]
    corpo += cartao(
        "1. Sistemas: como estavam ANTES do Sentinela (original)",
        tabela(["Sistema", "Guardado em", "Quando foi guardado", "Como estava", ""], _linhas(h, originais, True),
               "Nenhum sistema deste servidor tem backup original ainda (é feito na instalação, quando o e-SUS ou o SAIS "
               "é encontrado)."),
        descricao="A configuração do e-SUS e do SAIS como estava na primeira vez que o Sentinela encontrou cada um, "
                  "antes de qualquer mudança. Nunca é apagada, nem ao desinstalar. Restaurar devolve o sistema a esse estado.")

    # 2) configurações dos sistemas guardadas depois
    blocos = ""
    for cod in ("esus", "sais"):
        lista = [i for i in itens if i["tipo"] == cod and not i.get("original")]
        achado = cod in achados
        if not lista and not achado:
            continue
        botao = (form("/backups/guardar", cs, oculto("sistema", cod), f"Guardar a configuração atual do {NOMES[cod]}",
                      botao_classe="azul-leve") if achado else
                 f'<p class="miudo">O {e(NOMES[cod])} não foi encontrado neste servidor agora.</p>')
        blocos += (f'<h3>{e(NOMES[cod])}</h3>' + tabela(["Guardado em", "Motivo", "Como estava", ""], _linhas(h, lista),
                                                        "Nenhum outro backup ainda.")
                   + f'<div class="acoes-linha esquerda">{botao}</div>')
    corpo += cartao("2. Sistemas: configurações guardadas depois",
                    blocos or '<div class="vazio">' + icone("ok") + '<p>Nenhum e-SUS ou SAIS neste servidor.</p></div>',
                    descricao="Cópias da configuração de cada sistema: a da instalação, as feitas a pedido, as de antes de "
                              "cada ajuste ou restauração e as que vieram de outro servidor no pacote de migração. "
                              "Guardam o arquivo de configuração e o certificado do sistema.")

    # 3) o próprio Sentinela
    sent = [i for i in itens if i["tipo"] == "sentinela"]
    corpo += cartao(
        "3. Sentinela Lite (esta proteção)",
        tabela(["Guardado em", "Motivo", "O que tem", ""], _linhas(h, sent), "Nenhum backup do Sentinela ainda.")
        + '<div class="acoes-linha esquerda">' + form("/backups/guardar", cs, oculto("sistema", "sentinela"),
                                                       "Guardar backup do Sentinela agora", botao_classe="azul") + "</div>",
        descricao="A configuração da proteção (.env e o que foi configurado no painel), as listas (exceções, bloqueios, "
                  "agentes das UBS), as páginas próprias e as contas do painel. Os certificados não entram: no servidor "
                  "novo, o Let's Encrypt emite outros. Guarda os 20 mais recentes.")

    # 4) migração
    if h.interna:
        u = _u(h)
        cod2 = (campo("codigo", "Código do autenticador",
                      extra="inputmode=text autocomplete=one-time-code required maxlength=20",
                      ajuda="Aplicativo ou código reserva.")
                if u and u["totp_segredo_cifrado"] else "")
        exportar = form("/backups/exportar", cs,
                        '<div class="linha-form">'
                        '<label><span>Senha do pacote</span><input type="password" name="senha" minlength="10" maxlength="200" '
                        'required autocomplete="new-password"><small>Pelo menos 10 caracteres. Ela é pedida para restaurar; '
                        'sem ela o pacote não abre.</small></label>'
                        '<label><span>Repita a senha do pacote</span><input type="password" name="senha2" minlength="10" '
                        'maxlength="200" required autocomplete="new-password"></label>'
                        '<label><span>Sua senha do painel</span><input type="password" name="senha_conta" required '
                        'autocomplete="current-password"><small>Confirma que é você.</small></label>'
                        + cod2 + '</div>',
                        "Baixar pacote de migração", botao_classe="azul")
        importar = (f'<form method="post" action="/backups/importar" enctype="multipart/form-data" data-confirmar="'
                    f'{e("Restaurar o pacote neste servidor? A configuração do Sentinela, as listas e as contas do painel passam a ser as do pacote (o estado atual é guardado antes). Leva alguns minutos; depois, entre com uma conta do servidor antigo.")}">'
                    + oculto("csrf", cs) +
                    '<div class="linha-form">'
                    '<label><span>Pacote (.slmig)</span><input type="file" name="pacote" accept=".slmig" required></label>'
                    '<label><span>Senha do pacote</span><input type="password" name="senha" maxlength="200" required '
                    'autocomplete="off"></label>'
                    '<label><span>Sua senha do painel</span><input type="password" name="senha_conta" required '
                    'autocomplete="current-password"></label>'
                    + cod2 + '</div>'
                    '<div class="form-acoes"><button type="submit" class="perigo-leve">Restaurar o pacote neste servidor</button></div></form>')
        mig = (f'<h3>Levar para outro servidor</h3><p>Gera um arquivo único com o backup do Sentinela e os backups dos '
               f'sistemas (o original e o mais recente), <strong>cifrado com a senha que você escolher</strong>. Guarde-o '
               f'em lugar seguro: ele tem os tokens dos agentes e as contas do painel.</p>{exportar}'
               f'<h3>Trazer de outro servidor</h3><p>No servidor novo, com o Sentinela recém-instalado: envie o pacote. A '
               f'configuração da proteção e as contas do painel passam a ser as do servidor antigo, e os backups dos '
               f'sistemas aparecem acima ("veio do servidor ..."), prontos para restaurar se o e-SUS ou o SAIS também '
               f'mudarem de servidor.</p>{importar}')
    else:
        mig = ('<p>Por segurança, o pacote de migração só pode ser baixado ou enviado <strong>de dentro da rede interna</strong>.</p>')
    corpo += cartao("4. Migrar para outro servidor", mig)
    _pagina(h, "Backups", corpo, "/backups", subtitulo="Sistemas como estavam originalmente, configurações guardadas e o Sentinela")


def _executar(h, acao, p, ok_msg):
    try:
        r = h.painel.executor.executar(acao, p, quem=_quem(h), ip_admin=h.ip)
    except executor.ErroAcao as x:
        h.avisar(erro=str(x))
        return None
    h.audit(acao, "ok" if r.ok else "erro", f'{p.get("sistema", "")} {p.get("nome", "")}'.strip(),
            {"saida": r.mensagem()[:300]})
    if r.ok:
        h.avisar(aviso=ok_msg)
    else:
        h.avisar(erro="Não deu certo. " + r.mensagem()[:300])
    return r


def guardar_post(h):
    s = h.f.get("sistema", "")
    if s in NOMES:
        if s != "sentinela":
            from . import implantar
            implantar._cache["lista"] = None
        _executar(h, "backups-guardar", {"sistema": s}, f"Configuração atual do {NOMES[s]} guardada.")
    h.ir("/backups")


def restaurar_post(h):
    s, n = h.f.get("sistema", ""), h.f.get("nome", "")
    if s in NOMES:
        msg = ("Restauração do Sentinela iniciada: leva alguns minutos e o painel reinicia no fim (pode pedir para entrar "
               "de novo)." if s == "sentinela" else f"{NOMES[s]} restaurado e respondendo. A configuração anterior foi guardada.")
        _executar(h, "backups-restaurar", {"sistema": s, "nome": n}, msg)
        from . import implantar
        implantar._cache["lista"] = None
    h.ir("/backups")


def _falhou_conta(h, acao, motivo, msg):
    b = h.painel.banco
    tok = h.cookies.get(h.ck, "")
    h.audit(acao, "negado", "", {"motivo": motivo})
    if contas.falha_na_sessao(b, tok):
        contas.encerrar(b, tok)
        h.cookie(h.ck, "", 0)
        h.ir("/login")
        return True
    h.avisar(erro=msg)
    h.ir("/backups")
    return True


def _confirmar_conta(h, acao):
    """Confirma senha do painel (com espera e limite na sessão) e, se ligado, o 2FA.
    Devolve True se já respondeu com erro/redirecionamento."""
    u = _u(h)
    b = h.painel.banco
    resta = contas.reservar(b, u["login"], h.ip, h.interna)
    if resta:
        return _falhou_conta(h, acao, "em espera",
                             f"Muitas tentativas erradas; tente de novo em {contas._minutos(resta)} min.")
    if not senhas.conferir(h.f.get("senha_conta", ""), u["senha_hash"]):
        return _falhou_conta(h, acao, "senha da conta", "Sua senha do painel não confere.")
    contas._acertou(b, u["login"], h.ip)
    if u["totp_segredo_cifrado"]:
        try:
            ok = contas.conferir_segundo_fator(b, h.painel.mestra, u["id"], h.f.get("codigo", ""), h.ip, h.interna)
        except contas.ErroConta as x:
            msg = str(x)
            return _falhou_conta(h, acao, "2FA em espera", msg[:1].upper() + msg[1:] + ".")
        if not ok:
            return _falhou_conta(h, acao, "código do 2FA", "Código do autenticador inválido.")
    return False


def exportar_post(h):
    f = h.f
    if not h.interna:
        return h.erro(403)
    if _confirmar_conta(h, "backups-exportar"):
        return
    if f.get("senha", "") != f.get("senha2", ""):
        h.avisar(erro="As duas senhas do pacote não são iguais.")
        return h.ir("/backups")
    r = _executar(h, "backups-exportar", {"senha": f.get("senha", "")}, "Pacote de migração gerado.")
    if not r or not r.ok or not r.arquivo:
        if r and r.ok:
            h.avisar(erro="A ferramenta não devolveu o pacote (versão antiga?).")
        return h.ir("/backups")
    h.pegar_aviso()   # o aviso não vai aparecer (a resposta é o arquivo)
    nome = "sentinela-migracao-" + time.strftime("%Y%m%d-%H%M", hora.local()) + ".slmig"
    h._cabecalhos(200, "application/octet-stream", len(r.arquivo), {"Content-Disposition": f'attachment; filename="{nome}"'})
    h.wfile.write(r.arquivo)


def importar_post(h):
    f = h.f
    if not h.interna:
        return h.erro(403)
    if _confirmar_conta(h, "backups-importar"):
        return
    pacote = (getattr(h, "arquivos", {}) or {}).get("pacote") or b""
    _executar(h, "backups-importar", {"senha": f.get("senha", ""), "pacote": pacote},
              "Pacote recebido: a restauração do Sentinela começou. Leva alguns minutos; depois, entre com uma conta do "
              "servidor antigo.")
    h.ir("/backups")


ROTAS = {
    ("GET", "/backups"): (backups_get, "ok"),
    ("POST", "/backups/guardar"): (guardar_post, "ok"),
    ("POST", "/backups/restaurar"): (restaurar_post, "ok"),
    ("POST", "/backups/exportar"): (exportar_post, "ok"),
    ("POST", "/backups/importar"): (importar_post, "ok"),
}
