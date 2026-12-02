"""HTML do painel, montado no servidor com escape em TUDO o que vem de fora (uma função
só: e()). Nenhum script inline, nenhum atributo de evento: a CSP do painel proíbe."""
import html
import time

from . import identidade


def e(x):
    return html.escape("" if x is None else str(x), quote=True)


def data(ts):
    return time.strftime("%d/%m/%Y %H:%M", time.localtime(ts)) if ts else "-"


def form(acao, csrf, corpo, botao, classe="", confirmar=""):
    conf = f' data-confirmar="{e(confirmar)}"' if confirmar else ""
    return (f'<form method="post" action="{e(acao)}" class="{e(classe)}"{conf}>'
            f'<input type="hidden" name="csrf" value="{e(csrf)}">{corpo}'
            f'<button type="submit">{e(botao)}</button></form>')


def campo(nome, rotulo, tipo="text", valor="", extra="", ajuda=""):
    aj = f'<small>{e(ajuda)}</small>' if ajuda else ""
    return (f'<label>{e(rotulo)}<input type="{e(tipo)}" name="{e(nome)}" value="{e(valor)}" {extra}>{aj}</label>')


def layout(titulo, corpo, usuario=None, csrf="", aviso="", erro="", ativo=""):
    nav = ""
    if usuario:
        itens = [("/", "Início"), ("/auditoria", "Auditoria"), ("/conta", "Minha conta")]
        atual = ' aria-current="page"'
        links = "".join(f'<a href="{h}"{atual if h == ativo else ""}>{e(t)}</a>' for h, t in itens)
        quem = identidade.mascarar(usuario["login_tipo"], usuario["login"]) if usuario["login_tipo"] != "nome" else usuario["login"]
        nav = (f'<nav>{links}</nav><div class="quem"><span>{e(quem)}</span>'
               f'{form("/sair", csrf, "", "Sair", "sair")}</div>')
    msg = ""
    if aviso:
        msg += f'<p class="aviso" role="status">{e(aviso)}</p>'
    if erro:
        msg += f'<p class="erro" role="alert">{e(erro)}</p>'
    return f"""<!doctype html>
<html lang="pt-BR"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="same-origin">
<title>{e(titulo)} - Sentinela Lite</title>
<link rel="stylesheet" href="/estatico/painel.css">
<script src="/estatico/painel.js" defer></script>
</head><body>
<header><strong class="marca">Sentinela Lite</strong>{nav}</header>
<main><h1>{e(titulo)}</h1>{msg}{corpo}</main>
<footer>Sentinela Lite · painel administrativo</footer>
</body></html>"""


def pagina_erro(cod, id_req):
    corpo = (f'<p>Não foi possível atender o pedido.</p>'
             f'<p class="miudo">Código {e(cod)} · ID de rastreio: <code>{e(id_req)}</code></p>'
             f'<p><a href="/">Voltar ao início</a></p>')
    return layout("Página indisponível", corpo)


def login(pre, erro="", login_valor=""):
    corpo = (f'<form method="post" action="/login" class="cartao estreito">'
             f'<input type="hidden" name="pre" value="{e(pre)}">'
             f'{campo("login", "Login (nome, CPF ou e-mail)", valor=login_valor, extra="autocomplete=username required autofocus maxlength=254")}'
             f'{campo("senha", "Senha", "password", extra="autocomplete=current-password required maxlength=256")}'
             f'<button type="submit">Entrar</button></form>')
    return layout("Entrar", corpo, erro=erro)


def segundo_fator(csrf, erro=""):
    corpo = (f'<form method="post" action="/2fa" class="cartao estreito">'
             f'<input type="hidden" name="csrf" value="{e(csrf)}">'
             f'{campo("codigo", "Código do aplicativo autenticador", extra="inputmode=numeric autocomplete=one-time-code required autofocus maxlength=20")}'
             f'<small>Perdeu o celular? Use um dos códigos de recuperação (formato abcde-fghjk).</small>'
             f'<button type="submit">Confirmar</button></form>'
             f'<p class="miudo">Sem o celular e sem códigos: no servidor, <code>acesso-restrito painel redefinir-2fa</code>.</p>')
    return layout("Verificação em dois fatores", corpo, erro=erro)


def cadastro_2fa(csrf, qr_svg, segredo, acao, pedir_senha, erro=""):
    blocos = " ".join(segredo[i:i + 4] for i in range(0, len(segredo), 4))
    senha = campo("senha", "Sua senha atual", "password", extra="autocomplete=current-password required") if pedir_senha else ""
    corpo = (f'<div class="cartao">'
             f'<ol><li>Abra o aplicativo autenticador (Google Authenticator, Microsoft Authenticator, Authy, FreeOTP).</li>'
             f'<li>Leia o QR Code abaixo (ou digite a chave manualmente).</li>'
             f'<li>Digite o código de 6 dígitos que o aplicativo mostra.</li></ol>'
             f'<div class="qr">{qr_svg}</div>'
             f'<p>Chave manual: <code class="chave">{e(blocos)}</code></p>'
             f'<form method="post" action="{e(acao)}">'
             f'<input type="hidden" name="csrf" value="{e(csrf)}">{senha}'
             f'{campo("codigo", "Código do aplicativo", extra="inputmode=numeric autocomplete=one-time-code required maxlength=6")}'
             f'<button type="submit">Ativar a verificação em dois fatores</button></form></div>')
    return layout("Cadastrar o aplicativo autenticador", corpo, erro=erro)


def codigos_recuperacao(codigos, destino="/"):
    lis = "".join(f"<li><code>{e(c)}</code></li>" for c in codigos)
    corpo = (f'<div class="cartao"><p><strong>Guarde estes códigos agora.</strong> Cada um vale uma vez, para entrar '
             f'se você perder o celular. Eles não serão mostrados de novo.</p><ol class="codigos">{lis}</ol>'
             f'<p><a class="botao" href="{e(destino)}">Já guardei os códigos</a></p></div>')
    return layout("Códigos de recuperação", corpo, aviso="Verificação em dois fatores ativada.")
