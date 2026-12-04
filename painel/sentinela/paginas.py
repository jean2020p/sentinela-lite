"""HTML do painel, montado no servidor com escape em TUDO o que vem de fora (uma função
só: e()). Nenhum script inline, nenhum atributo de evento, nenhum style="": a CSP do
painel proíbe. Componentes: layout (menu lateral), cartão, selo, tabela, número."""
import html
import re
import time
import urllib.parse

from . import hora, identidade

DEMO = False          # PAINEL_EXECUTOR=simulado: faixa "demonstração" no topo
TEMAS = ("auto", "claro", "escuro")


def e(x):
    return html.escape("" if x is None else str(x), quote=True)


def data(ts):
    return time.strftime("%d/%m/%Y %H:%M", hora.local(ts)) if ts else "-"


def url(caminho, **q):
    q = {k: v for k, v in q.items() if v not in ("", None)}
    return caminho + ("?" + urllib.parse.urlencode(q) if q else "")


# ---- ícones (traço, 24x24, currentColor) -------------------------------------------------
_IC = {
    "inicio": '<path d="M3 10.5 12 3l9 7.5"/><path d="M5 9.5V21h14V9.5"/><path d="M10 21v-6h4v6"/>',
    "busca": '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
    "escudo": '<path d="M12 3 4 6v6c0 4.5 3.4 8.2 8 9 4.6-.8 8-4.5 8-9V6z"/><path d="m9 12 2 2 4-4"/>',
    "bloqueio": '<circle cx="12" cy="12" r="9"/><path d="m5.6 5.6 12.8 12.8"/>',
    "agente": '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4"/>',
    "registro": '<path d="M8 6h13M8 12h13M8 18h13"/><circle cx="4" cy="6" r="1"/><circle cx="4" cy="12" r="1"/><circle cx="4" cy="18" r="1"/>',
    "sistema": '<rect x="3" y="3" width="18" height="7" rx="2"/><rect x="3" y="14" width="18" height="7" rx="2"/><path d="M7 6.5h.01M7 17.5h.01"/>',
    "diagnostico": '<path d="M3 12h4l3-8 4 16 3-8h4"/>',
    "auditoria": '<path d="M9 3h6l1 2h3v16H5V5h3z"/><path d="m9 13 2 2 4-4"/>',
    "conta": '<circle cx="12" cy="8" r="4"/><path d="M4 21c1.5-4 4.5-6 8-6s6.5 2 8 6"/>',
    "sair": '<path d="M15 4h4v16h-4"/><path d="M10 8l-4 4 4 4M6 12h10"/>',
    "sol": '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/>',
    "lua": '<path d="M20 14.5A8 8 0 0 1 9.5 4 8 8 0 1 0 20 14.5z"/>',
    "auto": '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M12 4v12"/><path d="M8 20h8"/>',
    "mais": '<path d="M12 5v14M5 12h14"/>',
    "alerta": '<path d="M12 3 2 20h20z"/><path d="M12 10v4M12 17h.01"/>',
    "ok": '<circle cx="12" cy="12" r="9"/><path d="m8 12 3 3 5-6"/>',
    "copiar": '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/>',
    "predio": '<path d="M4 21V5l8-3 8 3v16"/><path d="M9 21v-4h6v4"/><path d="M8 8h.01M12 8h.01M16 8h.01M8 12h.01M12 12h.01M16 12h.01"/>',
    "rede": '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z"/>',
    "ajustes": '<path d="M4 6h10M18 6h2M4 12h4M12 12h8M4 18h12M20 18h0"/><circle cx="16" cy="6" r="2"/><circle cx="10" cy="12" r="2"/><circle cx="18" cy="18" r="2"/>',
    "pagina": '<path d="M7 3h7l5 5v13H7z"/><path d="M14 3v5h5M10 13h6M10 17h6"/>',
    "enviar": '<path d="M4 12l16-8-6 16-3-6z"/><path d="M11 14l9-10"/>',
    "caixa": '<path d="M3 7h18v13H3z"/><path d="M2 3h20v4H2z"/><path d="M10 11h4"/>',
    "relogio": '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
}


def icone(nome, classe="ic"):
    return (f'<svg class="{classe}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" '
            f'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{_IC.get(nome, "")}</svg>')


# ---- componentes ---------------------------------------------------------------------------
def selo(texto, tipo="neutro"):
    return f'<span class="selo selo-{e(tipo)}">{e(texto)}</span>'


def cartao(titulo, corpo, acoes="", classe="", descricao=""):
    cab = ""
    if titulo or acoes:
        d = f'<p class="cartao-desc">{descricao}</p>' if descricao else ""
        cab = f'<div class="cartao-cab"><div><h2>{e(titulo)}</h2>{d}</div><div class="cartao-acoes">{acoes}</div></div>'
    return f'<section class="cartao {e(classe)}">{cab}{corpo}</section>'


def tabela(cabecalhos, linhas, vazio="Nada por aqui."):
    if not linhas:
        return f'<div class="vazio">{icone("ok")}<p>{e(vazio)}</p></div>'
    th = "".join(f"<th>{e(c)}</th>" for c in cabecalhos)
    # telas estreitas: cada linha vira um cartão; o rótulo de cada célula vem do cabeçalho.
    # O tamanho (pelo número de colunas) diz a partir de que largura do cartão isso acontece.
    rotulos = [e(c) for c in cabecalhos]
    n = len(cabecalhos)
    tam = "t-largo" if n >= 7 else "t-medio" if n >= 5 else "t-curto" if n >= 3 else "t-mini"
    return (f'<div class="tabela {tam}"><table><thead><tr>{th}</tr></thead>'
            f'<tbody>{"".join(_rotular(x, rotulos) for x in linhas)}</tbody></table></div>')


def _rotular(linha, rotulos):
    """Põe data-rotulo="<cabeçalho>" em cada <td> da linha, na ordem."""
    i = [0]

    def um(_m):
        r = rotulos[i[0]] if i[0] < len(rotulos) else ""
        i[0] += 1
        return f'<td data-rotulo="{r}"'
    return re.sub(r"<td(?=[\s>])", um, linha)


POR_PAGINA = 50


def pagina_de(q, total, por_pagina=POR_PAGINA):
    """Número da página pedida (?pagina=N), dentro do limite."""
    ultima = max(1, -(-total // por_pagina))
    try:
        n = int(q.get("pagina", "1"))
    except ValueError:
        n = 1
    return min(max(1, n), ultima), ultima


def paginacao(caminho, pagina, total, por_pagina=POR_PAGINA, **filtros):
    """Rodapé: "51-100 de 340" e Anterior / 1 … 4 5 6 … 9 / Próxima (mantém os filtros)."""
    ultima = max(1, -(-total // por_pagina))
    if total <= por_pagina:
        return f'<div class="paginacao"><span class="miudo">{total} registro(s)</span></div>' if total else ""
    ini, fim = (pagina - 1) * por_pagina + 1, min(pagina * por_pagina, total)
    ir = lambda n: url(caminho, pagina=n if n > 1 else "", **filtros)   # noqa: E731
    nums = sorted({1, ultima} | {n for n in range(pagina - 2, pagina + 3) if 1 <= n <= ultima})
    itens, ant = [], 0
    for n in nums:
        if n - ant > 1:
            itens.append('<span class="pag-reticencias">…</span>')
        itens.append(f'<span class="pag-num atual" aria-current="page">{n}</span>' if n == pagina
                     else f'<a class="pag-num" href="{e(ir(n))}">{n}</a>')
        ant = n
    anterior = (f'<a class="botao discreto" href="{e(ir(pagina - 1))}">‹ Anterior</a>' if pagina > 1
                else '<span class="botao discreto desligado">‹ Anterior</span>')
    proxima = (f'<a class="botao discreto" href="{e(ir(pagina + 1))}">Próxima ›</a>' if pagina < ultima
               else '<span class="botao discreto desligado">Próxima ›</span>')
    return (f'<nav class="paginacao" aria-label="Páginas"><span class="miudo">{ini}–{fim} de {total}</span>'
            f'<div class="pag-nav">{anterior}<div class="pag-nums">{"".join(itens)}</div>{proxima}</div></nav>')


def numero(valor, rotulo, detalhe="", tipo="", href="", ic="inicio"):
    inner = (f'<span class="num-ic">{icone(ic)}</span><div><span class="num-rot">{e(rotulo)}</span>'
             f'<strong class="num-val">{e(valor)}</strong><span class="num-det">{detalhe}</span></div>')
    if href:
        return f'<a class="numero {e(tipo)}" href="{e(href)}">{inner}</a>'
    return f'<div class="numero {e(tipo)}">{inner}</div>'


def oculto(nome, valor):
    return f'<input type="hidden" name="{e(nome)}" value="{e(valor)}">'


def form(acao, csrf, corpo, botao, classe="", confirmar="", botao_classe=""):
    conf = f' data-confirmar="{e(confirmar)}"' if confirmar else ""
    bc = f' class="{e(botao_classe)}"' if botao_classe else ""
    return (f'<form method="post" action="{e(acao)}" class="{e(classe)}"{conf}>'
            f'<input type="hidden" name="csrf" value="{e(csrf)}">{corpo}'
            + (f'<div class="form-acoes"><button type="submit"{bc}>{e(botao)}</button></div></form>' if "linha-form" in corpo
               else f'<button type="submit"{bc}>{e(botao)}</button></form>'))


def campo(nome, rotulo, tipo="text", valor="", extra="", ajuda="", classe=""):
    aj = f'<small>{e(ajuda)}</small>' if ajuda else ""
    c = f' class="{e(classe)}"' if classe else ""
    return (f'<label{c}><span>{e(rotulo)}</span><input type="{e(tipo)}" name="{e(nome)}" value="{e(valor)}" {extra}>{aj}</label>')


def escolha(nome, rotulo, opcoes, atual="", ajuda="", classe=""):
    ops = "".join(f'<option value="{e(v)}"{" selected" if v == atual else ""}>{e(t)}</option>' for v, t in opcoes)
    aj = f'<small>{e(ajuda)}</small>' if ajuda else ""
    c = f' class="{e(classe)}"' if classe else ""
    return f'<label{c}><span>{e(rotulo)}</span><select name="{e(nome)}">{ops}</select>{aj}</label>'


def abas(itens, atual):
    return '<nav class="abas">' + "".join(
        f'<a href="{e(h)}"{" aria-current=page" if k == atual else ""}>{e(t)}</a>' for k, t, h in itens) + "</nav>"


def copiavel(texto, ident):
    return (f'<div class="copiavel"><code id="{e(ident)}">{e(texto)}</code>'
            f'<button type="button" class="discreto" data-copiar="{e(ident)}">{icone("copiar")}Copiar</button></div>')


# ---- layout --------------------------------------------------------------------------------
MENU = [
    ("", [("/", "Visão geral", "inicio")]),
    ("Acesso", [("/consultar", "Consultar IP", "busca"), ("/excecoes", "Exceções", "escudo"),
                ("/bloqueios", "Bloqueios", "bloqueio")]),
    ("Clientes e unidades", [("/clientes", "Clientes", "predio"), ("/agentes", "Agentes", "agente")]),
    ("Configuração", [("/config/hosts", "Hosts", "sistema"), ("/config/rede", "Rede e acesso", "rede"),
                      ("/config/recursos", "Recursos", "ajustes"), ("/config/pagina", "Página de bloqueio", "pagina"),
                      ("/config/aplicar", "Aplicar alterações", "enviar")]),
    ("Monitoramento", [("/saude", "Saúde do sistema", "diagnostico"), ("/origem", "Origem dos acessos", "rede"),
                       ("/registros", "Registros", "registro")]),
    ("Administração", [("/backups", "Backups", "caixa"), ("/auditoria", "Auditoria", "auditoria"), ("/conta", "Minha conta", "conta")]),
]


def _seletor_tema(volta):
    v = urllib.parse.quote(volta or "/", safe="")
    ops = [("claro", "Claro", "sol"), ("escuro", "Escuro", "lua"), ("auto", "Automático (do sistema)", "auto")]
    return ('<div class="tema" role="group" aria-label="Tema">' + "".join(
        f'<a href="/tema?v={k}&amp;volta={v}" data-tema-op="{k}" title="{e(t)}" aria-label="Tema {e(t)}">{icone(i)}</a>'
        for k, t, i in ops) + "</div>")


MARCA_SAUDE = "<!--faixa-saude-->"   # o servidor troca pela faixa "operando normalmente" (só logado)
VERSAO = ""      # versão do Sentinela Lite no rodapé; o servidor preenche
PROJETO = "https://github.com/jean2020p/sentinela-lite"


def _marca():
    return f'<a class="marca" href="/">{icone("escudo", "marca-ic")}<span>Sentinela <em>Lite</em></span></a>'


def _cabecalho(usuario, csrf, volta):
    """Cabeçalho de todas as telas: a marca à esquerda; tema e quem está logado à direita. Sem o endereço
    nem o nome do servidor (quem usa já sabe por onde entrou; a quem não é da casa, não dá pista)."""
    conta = ""
    if usuario:
        quem = identidade.mascarar(usuario["login_tipo"], usuario["login"]) if usuario["login_tipo"] != "nome" else usuario["login"]
        conta = (f'<a class="cab-conta" href="/conta" title="Minha conta">{icone("conta")}<span>{e(quem)}</span></a>'
                 + form("/sair", csrf, "", "Sair", "cab-sair", botao_classe="discreto"))
    return (f'<header class="cabecalho"><div class="cab-esq">{_marca()}</div>'
            f'<div class="cab-dir">{_seletor_tema(volta)}{conta}</div></header>')


def _rodape(usuario=None):
    """Público (antes de entrar): nada de versão, nome do servidor ou link do código, que ajudariam
    um atacante a procurar falhas. Depois de entrar: versão e link do projeto."""
    if not usuario:
        return '<footer class="rodape"><div class="rodape-in"><span>Painel administrativo</span></div></footer>'
    ver = f" {e(VERSAO)}" if VERSAO else ""
    return ('<footer class="rodape"><div class="rodape-in">'
            f'<span><strong>Sentinela Lite</strong>{ver} · painel administrativo</span>'
            f'<span>Proteção de acesso para sistemas públicos · <a href="{PROJETO}" rel="noopener noreferrer" target="_blank">'
            'código aberto (EUPL 1.2)</a></span>'
            '</div></footer>')


def layout(titulo, corpo, usuario=None, csrf="", aviso="", erro="", ativo="", subtitulo="", acoes="", volta=""):
    lateral = ""
    if usuario:
        grupos = []
        for g, itens in MENU:
            links = "".join(f'<a href="{h}"{" aria-current=page" if h == ativo else ""}>{icone(i)}<span>{e(t)}</span></a>'
                            for h, t, i in itens)
            grupos.append((f'<p class="menu-grupo">{e(g)}</p>' if g else "") + links)
        lateral = f'<aside class="lateral"><nav class="menu" aria-label="Menu principal">{"".join(grupos)}</nav></aside>'
    msg = ""
    if aviso:
        msg += f'<div class="msg msg-ok" role="status">{icone("ok")}<p>{e(aviso)}</p></div>'
    if erro:
        msg += f'<div class="msg msg-erro" role="alert">{icone("alerta")}<p>{e(erro)}</p></div>'
    demo = ('<div class="demo">Modo de demonstração: as ações alteram só arquivos de teste, '
            'nenhum nginx é recarregado.</div>') if DEMO else ""
    sub = f'<p class="subtitulo">{subtitulo}</p>' if subtitulo else ""
    cab = (f'<div class="topo"><div><h1>{e(titulo)}</h1>{sub}</div>'
           + (f'<div class="topo-acoes">{acoes}</div>' if acoes else "") + '</div>')
    classe = "app" if usuario else "app solo"
    return f"""<!doctype html>
<html lang="pt-BR" data-tema="auto"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="same-origin">
<meta name="color-scheme" content="light dark">
<title>{e(titulo)} · Sentinela Lite</title>
<link rel="stylesheet" href="/estatico/painel.css">
<script src="/estatico/painel.js" defer></script>
</head><body><div class="estrutura">{_cabecalho(usuario, csrf, volta)}{demo}
<div class="{classe}">{lateral}
<main class="conteudo">{MARCA_SAUDE if usuario else ""}{cab}{msg}{corpo}</main></div>
{_rodape(usuario)}</div>
</body></html>"""


def pagina_erro(cod, id_req):
    corpo = cartao("", f'<p>Não foi possível atender o pedido.</p>'
                       f'<p class="miudo">Código {e(cod)} · ID de rastreio: <code>{e(id_req)}</code></p>'
                       f'<p><a class="botao" href="/">Voltar ao início</a></p>', classe="estreito")
    return layout("Página indisponível", corpo)


def login(pre, erro="", login_valor=""):
    corpo = (f'<form method="post" action="/login" class="cartao estreito entrar">'
             f'<input type="hidden" name="pre" value="{e(pre)}">'
             f'{campo("login", "Login", valor=login_valor, extra="autocomplete=username required autofocus maxlength=254")}'
             f'{campo("senha", "Senha", "password", extra="autocomplete=current-password required maxlength=256")}'
             f'<button type="submit" class="largo">Entrar</button></form>')
    return layout("Entrar", corpo, erro=erro, subtitulo="Painel administrativo da proxy", volta="/login")


def setup(pre, erro="", login_valor="admin"):
    """Primeiro acesso: cria o administrador com a chave de instalação (uso único)."""
    corpo = (f'<form method="post" action="/setup" class="cartao estreito entrar">'
             f'<input type="hidden" name="pre" value="{e(pre)}">'
             '<p>Crie o <strong>administrador do painel</strong>. Depois disso, você entra no painel e configura o '
             'resto por lá.</p>'
             f'{campo("chave", "Chave de instalação", extra="autocomplete=off spellcheck=false required maxlength=64 data-chave-setup", ajuda="Mostrada no fim da instalação. Vale por 24 horas. Venceu ou perdeu? Gere outra no servidor: Windows: menu Iniciar > Sentinela Lite > Painel: nova chave de instalação. Linux: sudo acesso-restrito painel setup")}'
             f'{campo("login", "Login", valor=login_valor, extra="autocomplete=username required maxlength=254", ajuda="Pode ser um nome, CPF ou e-mail. Dá para trocar depois em Minha conta.")}'
             f'{campo("senha", "Senha (mínimo 12 caracteres)", "password", extra="autocomplete=new-password required minlength=12 maxlength=256")}'
             f'{campo("senha2", "Repita a senha", "password", extra="autocomplete=new-password required minlength=12 maxlength=256")}'
             '<p class="miudo">Use uma frase ou várias palavras (ex.: três palavras e um número). Depois, ligue a '
             'verificação em duas etapas em Minha conta.</p>'
             '<button type="submit" class="largo azul">Criar administrador e entrar</button></form>')
    return layout("Configuração inicial", corpo, erro=erro, subtitulo="Painel administrativo da proxy", volta="/setup")


def setup_sem_chave():
    """Sem administrador e sem chave válida (venceu, foi usada ou errada demais): como gerar outra.
    Só aparece de dentro (rede liberada, túnel ou o próprio servidor); de fora, o endereço não existe."""
    corpo = ('<div class="cartao estreito entrar">'
             '<p><strong>Falta criar o administrador do painel</strong>, e a chave de instalação desta tela não vale mais.</p>'
             '<p>A chave vale por <strong>24 horas</strong> e uma única vez. Ela também deixa de valer depois de 10 tentativas '
             'erradas ou quando outra é gerada. Gere uma nova no servidor:</p>'
             '<ul><li><strong>Windows:</strong> menu Iniciar &gt; Sentinela Lite &gt; <strong>Painel: nova chave de instalação</strong>. '
             'O navegador abre esta tela com a chave nova já preenchida.</li>'
             '<li><strong>Linux:</strong> <code>sudo acesso-restrito painel setup</code>. A chave nova e o endereço aparecem na tela.</li></ul>'
             '<p>Depois, abra o endereço mostrado, ou recarregue esta página e digite a chave.</p>'
             '<p class="miudo">Prefere sem navegador? Crie o administrador direto no servidor: menu Iniciar &gt; Sentinela Lite &gt; '
             'Painel: criar administrador (Windows) ou <code>sudo acesso-restrito painel criar-admin</code> (Linux).</p>'
             '<a class="botao largo azul" href="/setup">Já gerei a chave nova</a></div>')
    return layout("Configuração inicial", corpo, subtitulo="Painel administrativo da proxy", volta="/setup")


def segundo_fator(csrf, erro=""):
    corpo = (f'<form method="post" action="/2fa" class="cartao estreito">'
             f'<input type="hidden" name="csrf" value="{e(csrf)}">'
             f'{campo("codigo", "Código do aplicativo ou código reserva", extra="inputmode=text autocomplete=one-time-code required autofocus maxlength=20")}'
             f'<p class="miudo">Abra o aplicativo autenticador e digite os 6 números. <strong>Sem o celular?</strong> Digite um dos '
             f'seus <strong>códigos reserva</strong> (ex.: abcde-fghjk); cada um vale uma vez.</p>'
             f'<button type="submit" class="largo">Confirmar</button>'
             f'<p class="miudo">Sem o celular e sem códigos reserva: no servidor, <code>acesso-restrito painel redefinir-2fa</code>.</p></form>'
             + form("/sair", csrf, "", "Cancelar e sair", "estreito centro", botao_classe="discreto"))
    return layout("Verificação em duas etapas", corpo, erro=erro, volta="/2fa")


def cadastro_2fa(csrf, qr_svg, segredo, acao, pedir_senha, erro="", usuario=None, volta=""):
    """Ligar a verificação em duas etapas: QR Code de um lado, confirmação do outro. Pela conta
    (usuario), com o menu e o "Cancelar"; no login obrigatório, só o "Sair"."""
    blocos = " ".join(segredo[i:i + 4] for i in range(0, len(segredo), 4))
    senha = campo("senha", "Sua senha atual", "password", extra="autocomplete=current-password required") if pedir_senha else ""
    esquerda = cartao("1. Leia o QR Code",
                      '<ol class="passos"><li>Instale um aplicativo autenticador no celular: Google Authenticator, Microsoft '
                      'Authenticator, Authy ou FreeOTP.</li><li>No aplicativo, toque em <strong>adicionar</strong> e leia o QR Code.</li></ol>'
                      f'<div class="qr-centro"><div class="qr">{qr_svg}</div></div>'
                      '<p class="miudo">Não consegue ler? Digite esta chave no aplicativo:</p>' + copiavel(blocos, "chave-2fa"))
    voltar = (f'<a class="botao secundario" href="{e(volta)}">Cancelar e voltar</a>' if usuario
              else form("/sair", csrf, "", "Sair", "", botao_classe="secundario"))
    direita = cartao("2. Confirme",
                     f'<form method="post" action="{e(acao)}"><input type="hidden" name="csrf" value="{e(csrf)}">'
                     '<p>Digite o código de 6 números que o aplicativo mostra agora.</p>' + senha
                     + campo("codigo", "Código do aplicativo", extra="inputmode=numeric autocomplete=one-time-code required maxlength=6 placeholder=\"123456\"")
                     + '<button type="submit" class="largo azul">Ativar a verificação em duas etapas</button></form>'
                     '<p class="miudo">Ao ativar, você recebe <strong>10 códigos reserva</strong> para entrar sem o celular.</p>'
                     f'<div class="acoes-linha esquerda">{voltar}</div>')
    corpo = f'<div class="grade-2fa">{esquerda}{direita}</div>'
    return layout("Ligar a verificação em duas etapas", corpo, usuario, csrf, erro=erro, ativo="/conta" if usuario else "",
                  subtitulo="Senha + código do celular: mesmo com a senha vazada, ninguém entra sem o seu celular", volta=acao)


def codigos_recuperacao(codigos, destino="/", usuario=None, csrf="", aviso="Verificação em duas etapas ativada."):
    lis = "".join(f"<li><code>{e(c)}</code></li>" for c in codigos)
    texto = "Sentinela Lite - códigos reserva (verificação em duas etapas)\nCada código vale UMA vez, no lugar do código do celular.\n\n" + "\n".join(codigos) + "\n"
    baixar = "data:text/plain;charset=utf-8," + urllib.parse.quote(texto)
    corpo = cartao("Seus códigos reserva",
                   '<div class="msg msg-aviso">' + icone("alerta") + '<p><strong>Guarde agora</strong>: eles não serão mostrados de novo. '
                   'Cada código entra <strong>uma vez</strong> no lugar do código do celular (se você perder ou trocar de celular). '
                   'Guarde fora do computador: impresso, num cofre de senhas ou num lugar seguro.</p></div>'
                   f'<ol class="codigos">{lis}</ol><pre id="codigos-texto" class="oculto">{e(texto)}</pre>'
                   '<div class="acoes-linha esquerda">'
                   f'<button type="button" class="secundario" data-copiar="codigos-texto">{icone("copiar")}<span>Copiar todos</span></button>'
                   f'<a class="botao secundario" href="{e(baixar)}" download="sentinela-codigos-reserva.txt">Baixar (.txt)</a>'
                   '<button type="button" class="secundario" data-imprimir="1">Imprimir</button>'
                   f'<a class="botao azul" href="{e(destino)}">Já guardei os códigos</a></div>', classe="estreito-largo")
    return layout("Códigos reserva", corpo, usuario, csrf, aviso=aviso, ativo="/conta" if usuario else "")

