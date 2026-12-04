"""Telas de configuração: hosts, clientes, rede e acesso, recursos e página de bloqueio.

Tudo o que se edita vai para um RASCUNHO; nada muda no servidor até "Aplicar". Aplicar
mostra as diferenças, manda o conjunto novo para a ferramenta (config aplicar), que valida
com o gerador, reinstala com reversão automática e, se a mudança puder cortar o acesso,
espera a confirmação ("Manter") por 2 minutos antes de voltar sozinha."""
import re
import threading
import urllib.parse

from . import configuracao as C
from . import executor
from .paginas import campo as _campo
from .paginas import cartao, e, escolha, form, icone, layout, oculto, selo, tabela, url
from . import hora

GRUPO = "/config"


def cmp(nome, rotulo, valor="", tipo="text", extra="", ajuda=""):
    return _campo(nome, rotulo, tipo, valor, extra, ajuda)


def _q(h):
    return dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.path).query))


def _u(h):
    return h.painel.banco.um("SELECT * FROM usuarios WHERE id = ?", h.sessao["usuario_id"])


def _rascunho(h):
    return C.Rascunho(h.painel.cfg.dados)


def _atual(h):
    """Configuração em vigor no servidor (ferramenta: config mostrar). None se não deu para ler."""
    return _atual_e_base(h)[0]


def _atual_e_base(h):
    """(em vigor, só o .env). A base serve para gravar no painel.env só o que difere do .env."""
    r = h.painel.executor.executar("config-mostrar", {})
    if not r.ok:
        _atual_e_base.erro = r.mensagem()
        return None, None
    return C.ler(r.saida), C.ler_base(r.saida)


def _base(h):
    """O que se edita: o rascunho, se houver; senão, a configuração em vigor."""
    r = _rascunho(h).ler()
    return r if r is not None else _atual(h)


def _pagina(h, titulo, corpo, ativo, subtitulo="", cod=200, erro=""):
    fa, fe = h.pegar_aviso()
    faixa = ""
    if _rascunho(h).ler() is not None and ativo != "/config/aplicar":
        faixa = (f'<div class="msg msg-aviso">{icone("alerta")}<p>Há alterações de configuração <strong>ainda não aplicadas</strong>. '
                 f'<a href="/config/aplicar">Revisar e aplicar</a></p></div>')
    h.html(layout(titulo, faixa + corpo, _u(h), h.sessao["csrf"], aviso=fa, erro=erro or fe, ativo=ativo,
                  subtitulo=subtitulo, volta=h.path), cod)


def _sem_config(h):
    msg = getattr(_atual_e_base, "erro", "")
    if "andamento" in msg or "outra" in msg:   # aplicação ou reversão rodando agora (leva minutos)
        txt = ('<p>Uma aplicação ou reversão da configuração está <strong>em andamento</strong> neste momento. '
               'Aguarde alguns minutos e recarregue a página.</p>')
    else:
        txt = ('<p>Não foi possível ler a configuração do servidor. A proxy está instalada nesta máquina, na versão 1.2.0 '
               'ou mais nova? Veja a <a href="/saude">Saúde do sistema</a>.</p>'
               + (f'<p class="miudo">Detalhe: {e(msg)}</p>' if msg else ""))
    _pagina(h, "Configuração", cartao("", txt), GRUPO, cod=503)


def _salvar(h, cfg, destino, msg):
    if cfg == _base(h):
        h.avisar(aviso="Nada mudou: não há o que salvar.")
        return h.ir(destino)
    _rascunho(h).gravar(cfg)
    h.audit("config-rascunho", "ok", destino, {"resumo": msg[:200]})
    h.avisar(aviso=msg + " Ainda não vale: revise e aplique quando terminar.")
    h.ir(destino)


# ---- componentes de formulário -----------------------------------------------------------
def interruptor(nome, rotulo, ligado, ajuda=""):
    aj = f'<small>{e(ajuda)}</small>' if ajuda else ""
    return (f'<label class="interruptor"><input type="checkbox" name="{e(nome)}" value="1"{" checked" if ligado else ""}>'
            f'<span class="trilho" aria-hidden="true"></span><span class="texto-interruptor"><strong>{e(rotulo)}</strong>{aj}</span></label>')


def area(nome, rotulo, valor="", ajuda="", extra=""):
    aj = f'<small>{e(ajuda)}</small>' if ajuda else ""
    return f'<label><span>{e(rotulo)}</span><textarea name="{e(nome)}" rows="3" {extra}>{e(valor)}</textarea>{aj}</label>'


def secao(titulo, corpo, descricao=""):
    d = f'<p class="miudo">{descricao}</p>' if descricao else ""
    return f'<fieldset class="secao"><legend>{e(titulo)}</legend>{d}{corpo}</fieldset>'


# ======================================================================== hosts
def _acesso_txt(z, cli):
    if not z:
        return selo("Livre", "neutro")
    if z == "TODAS":
        return selo("Todas as zonas" + (f" de {cli}" if cli else ""), "info")
    return '<div class="selos">' + "".join(selo(x, "info") for x in C.lista(z)) + "</div>"


def hosts(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    cs = h.sessao["csrf"]
    linhas = []
    for x in C.hosts(cfg):
        proto, end, pint = C.destino(x["UPSTREAM"])
        porta = x["PORTA"] or "443"
        acoes = (f'<a class="botao azul-leve" href="{e(url("/config/hosts/editar", p=x["prefixo"]))}">Editar</a>'
                 + form("/config/hosts/remover", cs, oculto("p", x["prefixo"]), "Remover", "",
                        f'Remover o host {x["prefixo"]} ({x["DOMINIO"]})? A proxy deixa de atender esse domínio depois de aplicar.',
                        "perigo-leve"))
        linhas.append(
            f'<tr><td><div class="titulo-cel"><strong>{e(x["NOME"] or x["prefixo"])}</strong>'
            f'{selo("Ligado", "ok") if x["ATIVO"] == "1" else selo("Desligado", "neutro")}</div>'
            f'<span class="sub">código {e(x["prefixo"])}{" · cliente " + e(x["CLIENTE"]) if x["CLIENTE"] else ""}</span></td>'
            f'<td><span class="mono">{e(x["DOMINIO"] or "-")}</span><span class="sub">porta {e(porta)} · '
            f'{"Let&#39;s Encrypt" if x["SSL"] in ("", "letsencrypt") else "certificado próprio"}</span></td>'
            f'<td><span class="mono">{e(end or "-")}:{e(pint)}</span><span class="sub">{e(proto)}</span></td>'
            f'<td>{_acesso_txt(x["ZONAS"], x["CLIENTE"])}</td>'
            f'<td class="acoes"><div class="acoes-linha">{acoes}</div></td></tr>')
    corpo = cartao("Hosts", tabela(["Host", "Domínio e porta externa", "Destino interno", "Quem acessa", ""], linhas,
                                   "Nenhum host cadastrado."),
                   acoes=('<a class="botao azul-leve" href="/config/hosts/novo">Cadastro avançado</a>'
                          '<a class="botao azul" href="/implantar">+ Implantar sistema</a>'),
                   descricao="Cada host é um sistema que a proxy protege: um domínio público na frente de um endereço interno.")
    _pagina(h, "Hosts", corpo, "/config/hosts", subtitulo="Sistemas atrás da proxy: domínio, portas, certificado e acesso")


def _form_host(h, cfg, x=None, erro="", valores=None):
    novo = x is None
    v = valores or {}
    if x and not valores:
        proto, end, pint = C.destino(x["UPSTREAM"])
        z = x["ZONAS"]
        v = {"prefixo": x["prefixo"], "nome": x["NOME"], "dominio": x["DOMINIO"], "ativo": x["ATIVO"],
             "protocolo": proto, "endereco": end, "porta_interna": pint, "porta_externa": x["PORTA"] or "443",
             "ssl": x["SSL"] or "letsencrypt", "ssl_cert": x["SSL_CERT"], "ssl_key": x["SSL_KEY"],
             "rotas": x["ROTAS_RESTRITAS"], "graphql": x["PROTEGER_GRAPHQL_RESET"], "cliente": x["CLIENTE"],
             "acesso": "todas" if z == "TODAS" else ("zonas" if z else "livre"), "zonas": "" if z == "TODAS" else z}
    elif novo and not valores:
        v = {"ativo": "1", "protocolo": "http", "endereco": "127.0.0.1", "porta_externa": "443", "ssl": "letsencrypt", "acesso": "livre"}
    clientes = [("", "Sem cliente")] + [(c["codigo"], f'{c["codigo"]} · {c["nome"]}') for c in C.clientes(cfg)]
    cod = (cmp("prefixo", "Código", v.get("prefixo", ""), extra='required maxlength=21 placeholder="ex.: REGULACAO" autocapitalize=characters',
                 ajuda="Letras maiúsculas, números e _. Não muda depois.") if novo
           else f'<label><span>Código</span><input type="text" value="{e(v.get("prefixo"))}" disabled></label>')
    corpo = (
        secao("Identificação", '<div class="linha-form">' + cod
              + cmp("nome", "Nome", v.get("nome", ""), extra='maxlength=80 placeholder="ex.: e-SUS PEC"')
              + escolha("cliente", "Cliente", clientes, v.get("cliente", ""), "Vários municípios no mesmo servidor? O host fica só com a rede e as unidades do cliente.")
              + "</div>" + interruptor("ativo", "Host ligado", v.get("ativo") == "1", "Desligado, a proxy deixa de atender este domínio."))
        + secao("Endereço público", '<div class="linha-form">'
                + cmp("dominio", "Domínio", v.get("dominio", ""), extra='required maxlength=253 placeholder="ex.: esus.seumunicipio.ba.gov.br"',
                        ajuda="Sem https:// e sem barra. Precisa apontar para este servidor.")
                + cmp("porta_externa", "Porta externa (HTTPS)", v.get("porta_externa", "443"), "number",
                        'min=443 max=65535 required', "443 (padrão) ou uma porta alta, de 1024 a 65535 (ex.: 9443).")
                + "</div>")
        + secao("Destino interno", '<div class="linha-form">'
                + escolha("protocolo", "Protocolo", [("http", "http"), ("https", "https")], v.get("protocolo", "http"))
                + cmp("endereco", "Endereço (IP ou nome)", v.get("endereco", ""), extra='required maxlength=253 placeholder="127.0.0.1"',
                        ajuda="Onde o sistema roda: 127.0.0.1 se for nesta máquina.")
                + cmp("porta_interna", "Porta interna", v.get("porta_interna", ""), "number", 'min=1 max=65535 required placeholder="8080"',
                        ajuda="Ex.: 8080 do e-SUS. A proxy fecha essa porta para fora.")
                + "</div>")
        + secao("Certificado (HTTPS)", '<div class="linha-form">'
                + escolha("ssl", "Tipo", [("letsencrypt", "Let's Encrypt (grátis, automático)"), ("arquivo", "Certificado próprio (arquivo)")],
                          v.get("ssl", "letsencrypt"), "Let's Encrypt precisa da porta 80 aberta para a internet.")
                + cmp("ssl_cert", "Certificado (caminho no servidor)", v.get("ssl_cert", ""), extra='maxlength=250 placeholder="/etc/ssl/meu/fullchain.pem"',
                        ajuda="Só no certificado próprio.")
                + cmp("ssl_key", "Chave (caminho no servidor)", v.get("ssl_key", ""), extra='maxlength=250 placeholder="/etc/ssl/meu/privkey.pem"',
                        ajuda="Só no certificado próprio.")
                + "</div>")
        + secao("Quem acessa", '<div class="linha-form">'
                + escolha("acesso", "Acesso ao sistema inteiro",
                          [("livre", "Livre: qualquer IP que não esteja bloqueado"), ("todas", "Rede interna e todas as zonas"),
                           ("zonas", "Rede interna e as zonas escolhidas")], v.get("acesso", "livre"),
                          "As zonas são cadastradas em Exceções e pelos agentes das UBS.")
                + cmp("zonas", "Zonas escolhidas", v.get("zonas", ""), extra='maxlength=500 placeholder="ex.: UBS_CENTRO, UBS_RURAL"',
                        ajuda="Só na opção 'zonas escolhidas'. Separe por vírgula. " + _zonas_existentes(h))
                + cmp("rotas", "Rotas só da rede interna", v.get("rotas", ""), extra='maxlength=500 placeholder="ex.: /reset, /admin"',
                        ajuda="Essas rotas ficam só para a rede interna; as demais seguem a regra acima.")
                + "</div>" + interruptor("graphql", "Proteger o GraphQL do reset do e-SUS", v.get("graphql") == "1",
                                         "Só para o e-SUS PEC; um host por vez."))
    )
    acao = "/config/hosts/salvar"
    oculto_p = "" if novo else oculto("original", v.get("prefixo", ""))
    corpo = cartao("", form(acao, h.sessao["csrf"], oculto_p + corpo + '<div class="linha-form"></div>',
                            "Salvar no rascunho", botao_classe="azul")
                   + '<p class="miudo">Salvar não muda nada no servidor: depois, em <a href="/config/aplicar">Aplicar</a>, '
                     'você revisa todas as alterações.</p>')
    _pagina(h, "Novo host" if novo else f"Editar host {v.get('prefixo')}", corpo, "/config/hosts", erro=erro,
            subtitulo="Domínio, portas, certificado e quem acessa", cod=400 if erro else 200)


def host_novo(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    _form_host(h, cfg)


def host_editar(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    p = _q(h).get("p", "")
    x = next((x for x in C.hosts(cfg) if x["prefixo"] == p), None)
    if not x:
        h.avisar(erro="Host não encontrado.")
        return h.ir("/config/hosts")
    _form_host(h, cfg, x)


def host_salvar(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    original = h.f.get("original", "")
    if original and original not in C.lista(cfg.get("SISTEMAS", "")):
        return h.ir("/config/hosts")
    try:
        x = C.host_do_formulario(h.f, cfg, original)
        novo = C.gravar_host(cfg, x)   # também recusa domínio repetido e desligar o último host
    except C.ErroConfig as err:
        base = next((y for y in C.hosts(cfg) if y["prefixo"] == original), None)
        return _form_host(h, cfg, base, str(err), dict(h.f, prefixo=original or h.f.get("prefixo", "")))
    _salvar(h, novo, "/config/hosts", f"Host {x['prefixo']} ({x['DOMINIO']}) salvo no rascunho.")


def host_remover(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    try:
        novo = C.remover_host(cfg, h.f.get("p", ""))
    except C.ErroConfig as err:
        h.avisar(erro=str(err))
        return h.ir("/config/hosts")
    _salvar(h, novo, "/config/hosts", f"Host {h.f.get('p', '')} removido no rascunho.")


# ======================================================================== clientes
def clientes_lista(h, cfg, cs):
    """Bloco da tela Clientes: lista para editar (usa a configuração/rascunho)."""
    linhas = []
    for c in C.clientes(cfg):
        nh = sum(1 for x in C.hosts(cfg) if x["CLIENTE"] == c["codigo"])
        linhas.append(f'<tr><td><strong>{e(c["nome"] or c["codigo"])}</strong><span class="sub">código {e(c["codigo"])}</span></td>'
                      f'<td class="mono">{e(", ".join(C.lista(c["ips"])) or "-")}</td><td>{nh}</td><td class="acoes"><div class="acoes-linha">'
                      f'<a class="botao azul-leve" href="{e(url("/config/clientes/editar", c=c["codigo"]))}">Editar</a>'
                      + form("/config/clientes/remover", cs, oculto("c", c["codigo"]), "Remover", "",
                             f'Remover o cliente {c["codigo"]}? Só dá se nenhum host for dele.', "perigo-leve")
                      + "</div></td></tr>")
    return cartao("Cadastro de clientes", tabela(["Cliente", "Rede interna própria", "Hosts", ""], linhas, "Nenhum cliente cadastrado."),
                  acoes='<a class="botao azul" href="/config/clientes/novo">+ Novo cliente</a>',
                  descricao="Município ou empresa com rede interna, unidades e bloqueios próprios.")


def _form_cliente(h, cfg, c=None, erro="", valores=None):
    novo = c is None
    v = valores or ({"codigo": c["codigo"], "nome": c["nome"], "ips": c["ips"].replace(",", ", ")} if c else {})
    cod = (cmp("codigo", "Código", v.get("codigo", ""), extra='required maxlength=12 placeholder="ex.: ITABUNA" autocapitalize=characters',
                 ajuda="2 a 12 letras maiúsculas e números, sem _. Vira o prefixo das unidades (ITABUNA__UBS_CENTRO).") if novo
           else f'<label><span>Código</span><input type="text" value="{e(v.get("codigo"))}" disabled></label>')
    corpo = ('<div class="linha-form">' + cod
             + cmp("nome", "Nome", v.get("nome", ""), extra='required maxlength=80 placeholder="ex.: Prefeitura Municipal de Itabuna"')
             + "</div>"
             + area("ips", "Rede interna do cliente", v.get("ips", ""),
                    "IPs ou faixas da secretaria desse cliente, separados por vírgula. Valem só nos hosts dele "
                    "(a rede interna geral, da equipe do servidor, vale em todos).", 'placeholder="ex.: 198.51.100.0/28, 203.0.113.40"'))
    corpo = cartao("", form("/config/clientes/salvar", h.sessao["csrf"], ("" if novo else oculto("original", v.get("codigo"))) + corpo
                            + '<div class="linha-form"></div>', "Salvar no rascunho", botao_classe="azul"))
    _pagina(h, "Novo cliente" if novo else f"Editar cliente {v.get('codigo')}", corpo, "/clientes", erro=erro,
            cod=400 if erro else 200)


def cliente_novo(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    _form_cliente(h, cfg)


def cliente_editar(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    c = next((c for c in C.clientes(cfg) if c["codigo"] == _q(h).get("c", "")), None)
    if not c:
        h.avisar(erro="Cliente não encontrado.")
        return h.ir("/clientes")
    _form_cliente(h, cfg, c)


def cliente_salvar(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    original = h.f.get("original", "")
    try:
        c = C.cliente_do_formulario(h.f, cfg, original)
    except C.ErroConfig as err:
        return _form_cliente(h, cfg, None if not original else {"codigo": original, "nome": "", "ips": ""}, str(err),
                             dict(h.f, codigo=original or h.f.get("codigo", "")))
    _salvar(h, C.gravar_cliente(cfg, c), "/clientes", f"Cliente {c['codigo']} salvo no rascunho.")


def cliente_remover(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    try:
        novo = C.remover_cliente(cfg, h.f.get("c", ""))
    except C.ErroConfig as err:
        h.avisar(erro=str(err))
        return h.ir("/clientes")
    _salvar(h, novo, "/clientes", f"Cliente {h.f.get('c', '')} removido no rascunho.")


# ======================================================================== seções gerais
SECOES = {
    "rede": ("Rede e acesso", ["IPS_LIBERADOS", "LETSENCRYPT_EMAIL", "USAR_CLOUDFLARE", "APENAS_DOMINIO", "PAINEL_EXTERNO",
                               "PAINEL_DOMINIO", "PAINEL_SSL", "PAINEL_SSL_CERT", "PAINEL_SSL_KEY"]),
    "recursos": ("Recursos", ["HTTP2", "TLS_SESSION_TICKETS", "TLS_EARLY_DATA", "OCULTAR_ERROS_DO_SISTEMA",
                              "LIMITE_REQ_POR_SEGUNDO", "LIMITE_REQ_RAJADA", "LIMITE_CONEXOES_POR_IP", "TEMPO_LIMITE_CLIENTE",
                              "OUVINTE", "AGENTE_EXPIRA", "AUTOBLOQUEIO", "AUTOBLOQUEIO_LIMITE", "AUTOBLOQUEIO_HORAS",
                              "FIREWALL_RESTRITO", "IPS_GESTAO", "PORTAS_PUBLICAS", "FIREWALL_PROXY_RESTRITA", "PORTA_AGENTES",
                              "GEOBLOQUEIO", "GEO_PAISES"]),
    "pagina": ("Página de bloqueio", ["TITULO", "SUBTITULO", "ORG_NOME", "ORG_SETOR", "RESPONSAVEL"]),
}
def _zonas_existentes(h):
    """Ajuda do campo de zonas: as que já existem (exceções e agentes), pelo nome curto."""
    from .servidor import cliente_de
    nomes = sorted({(f"{cliente_de(z)[1]} ({cliente_de(z)[0]})" if cliente_de(z)[0] else z) for z in h.painel.servidor.nomes_zonas()})
    return ("Existentes: " + ", ".join(nomes[:30]) + ("..." if len(nomes) > 30 else "") + ". Num host de cliente, use o nome curto.") if nomes         else "Ainda não há zonas: crie em Exceções ou ao criar um agente."


def _lista_paises():
    from .origem import NOMES
    ops = "".join(f'<option value="{e(cc)}">{e(n)}</option>' for cc, n in sorted(NOMES.items(), key=lambda x: x[1]))
    return f'<datalist id="lista-paises">{ops}</datalist>'


def _val(cfg, k):
    return C.efetivo(cfg, k)


def _num(cfg, k, rot, ajuda, mi, ma):
    return cmp(k, rot, _val(cfg, k), "number", f"min={mi} max={ma} required", ajuda)


def geral(h, sec, erro="", valores=None):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    if valores:
        cfg = dict(cfg, **valores)
    lig = lambda k: _val(cfg, k) == "1"   # noqa: E731
    if sec == "rede":
        corpo = (secao("Rede interna geral", area("IPS_LIBERADOS", "IPs e faixas", ", ".join(C.lista(_val(cfg, "IPS_LIBERADOS"))),
                                                   "Acessam todos os hosts e as rotas restritas (ex.: /reset). Use o IP público da "
                                                   "Secretaria e as redes internas. Cada cliente tem a rede dele, em Clientes.",
                                                   'required placeholder="ex.: 203.0.113.10, 192.168.0.0/16"'))
                 + secao("Certificados", '<div class="linha-form">'
                         + cmp("LETSENCRYPT_EMAIL", "E-mail do Let's Encrypt", _val(cfg, "LETSENCRYPT_EMAIL"), "email",
                                 'maxlength=120 placeholder="ti@seumunicipio.ba.gov.br"',
                                 "Recebe os avisos de vencimento. Obrigatório se algum host usar Let's Encrypt.") + "</div>")
                 + secao("Acesso", interruptor("APENAS_DOMINIO", "Só pelo domínio", lig("APENAS_DOMINIO"),
                                               "Acesso pelo IP ou por domínio desconhecido tem a conexão recusada (recomendado).")
                         + interruptor("USAR_CLOUDFLARE", "Domínios passam pela Cloudflare", lig("USAR_CLOUDFLARE"),
                                       "Marque só se, no painel da Cloudflare, os domínios estão com a nuvem laranja (proxy ligado). "
                                       "Assim a proxy enxerga o IP real do visitante."))
                 + secao("Acesso ao painel de fora (pela internet)",
                         interruptor("PAINEL_EXTERNO", "Abrir o painel de fora, com domínio próprio e HTTPS", lig("PAINEL_EXTERNO"),
                                     "Desligado: o painel abre só pelas redes liberadas (porta 8090, túnel SSH ou no próprio servidor; "
                                     "o domínio, se houver, também só para elas). "
                                     "Ligado: abre também pelo domínio abaixo, de qualquer lugar, e de fora só entra quem tem a "
                                     "verificação em duas etapas ligada.")
                         + '<div class="linha-form">'
                         + cmp("PAINEL_DOMINIO", "Domínio do painel", _val(cfg, "PAINEL_DOMINIO"),
                               extra='maxlength=253 placeholder="ex.: painel.seumunicipio.ba.gov.br"',
                               ajuda="Obrigatório com o acesso de fora. Só para o painel (não use o de um sistema) e apontando "
                                     "para este servidor.")
                         + escolha("PAINEL_SSL", "Certificado", [("letsencrypt", "Let's Encrypt (grátis, renova sozinho)"),
                                                                ("arquivo", "Certificado próprio (arquivo)")],
                                   _val(cfg, "PAINEL_SSL") or "letsencrypt",
                                   "O Let's Encrypt usa o e-mail acima e precisa da porta 80 aberta para a internet.")
                         + cmp("PAINEL_SSL_CERT", "Certificado (caminho no servidor)", _val(cfg, "PAINEL_SSL_CERT"),
                               extra='maxlength=250 placeholder="/etc/ssl/painel/fullchain.pem"', ajuda="Só no certificado próprio.")
                         + cmp("PAINEL_SSL_KEY", "Chave (caminho no servidor)", _val(cfg, "PAINEL_SSL_KEY"),
                               extra='maxlength=250 placeholder="/etc/ssl/painel/privkey.pem"', ajuda="Só no certificado próprio.")
                         + "</div>",
                         "Para servidor na nuvem (VPS) ou para a equipe abrir de casa. Como qualquer mudança de acesso, "
                         "depois de aplicar você confirma em 2 minutos; sem isso, volta sozinha."))
    elif sec == "recursos":
        corpo = (secao("Proteções do HTTPS", interruptor("HTTP2", "HTTP/2", lig("HTTP2"),
                                                        "Desligado por padrão: concentra boa parte das falhas recentes do nginx.")
                       + interruptor("TLS_SESSION_TICKETS", "Retomada rápida de conexão (TLS session tickets)", lig("TLS_SESSION_TICKETS"),
                                     "Deixa a reconexão um pouco mais rápida. Desligado por padrão: teve falha de segurança conhecida.")
                       + interruptor("TLS_EARLY_DATA", "Envio antecipado (TLS 0-RTT)", lig("TLS_EARLY_DATA"),
                                     "Ganha alguns milissegundos, mas permite que um pedido seja repetido por um atacante. Deixe desligado.")
                       + interruptor("OCULTAR_ERROS_DO_SISTEMA", "Ocultar erros do sistema", lig("OCULTAR_ERROS_DO_SISTEMA"),
                                     "Erros 5xx do sistema saem com a página genérica (não revelam detalhes)."))
                 + secao("Limites por IP", '<div class="linha-form">'
                         + _num(cfg, "LIMITE_REQ_POR_SEGUNDO", "Requisições por segundo", "0 desliga. A rede interna nunca é limitada.", 0, 99999)
                         + _num(cfg, "LIMITE_REQ_RAJADA", "Pico tolerado (rajada)", "Quantos pedidos a mais aceita num pico curto (ex.: abrir uma tela pesada).", 0, 99999)
                         + _num(cfg, "LIMITE_CONEXOES_POR_IP", "Conexões por IP", "Muitos usuários atrás do mesmo IP (UBS)? Aumente.", 0, 99999)
                         + _num(cfg, "TEMPO_LIMITE_CLIENTE", "Tempo limite (s)", "Corta conexões lentas. 0 = padrão do nginx.", 0, 99999)
                         + "</div>", "Valem para quem vem de fora da rede interna.")
                 + secao("Bloqueio por país", interruptor("GEOBLOQUEIO", "Só os países permitidos chegam aos sistemas", lig("GEOBLOQUEIO"),
                                                          "Bloqueia desde o primeiro acesso, pelas listas oficiais de faixas de IP por país "
                                                          "(atualizadas todo dia). Rede interna, exceções, zonas e agentes passam sempre.")
                         + '<div class="linha-form">'
                         + cmp("GEO_PAISES", "Países permitidos", _val(cfg, "GEO_PAISES"), extra='maxlength=200 placeholder="BR" list="lista-paises"',
                               ajuda="Códigos de 2 letras separados por vírgula (ex.: BR ou BR, PT, AR). Comece a digitar para ver a lista.")
                         + "</div>" + _lista_paises(), "Veja de onde vêm os acessos em Monitoramento → Origem dos acessos.")
                 + secao("Agentes das UBS", interruptor("OUVINTE", "Agentes das UBS ligados", lig("OUVINTE"),
                                                         "Unidades com IP dinâmico mantêm o IP liberado pelo agente instalado nelas.")
                         + '<div class="linha-form">'
                         + _num(cfg, "AGENTE_EXPIRA", "Validade do IP sem sinal (s)", "Depois disso sem sinal, o IP da unidade sai.", 60, 999999)
                         + "</div>"
                         + interruptor("AUTOBLOQUEIO", "Bloqueio automático de robôs", lig("AUTOBLOQUEIO"),
                                       "Bloqueia sozinho quem erra a rota dos agentes muitas vezes (nunca pega agente, zona ou rede interna).")
                         + '<div class="linha-form">'
                         + _num(cfg, "AUTOBLOQUEIO_LIMITE", "Tentativas em 10 min", "De 5 a 1000.", 5, 1000)
                         + _num(cfg, "AUTOBLOQUEIO_HORAS", "Horas de bloqueio", "0 = sem validade.", 0, 8760)
                         + "</div>")
                 + secao("Firewall da máquina", interruptor("FIREWALL_RESTRITO", "Firewall restrito", lig("FIREWALL_RESTRITO"),
                                                            "Quem não é de rede confiável não chega a nada nesta máquina, só às portas públicas da proxy.")
                         + area("IPS_GESTAO", "IPs da equipe de TI (gestão)", ", ".join(C.lista(_val(cfg, "IPS_GESTAO"))),
                                "Sempre chegam à máquina (acesso remoto). Obrigatório com o firewall restrito.",
                                'placeholder="ex.: 200.10.20.30"')
                         + '<div class="linha-form">'
                         + cmp("PORTAS_PUBLICAS", "Portas públicas extras", _val(cfg, "PORTAS_PUBLICAS"), extra='placeholder="80,443"',
                                 ajuda="Abertas a qualquer rede. As portas dos hosts entram sozinhas.")
                         + _num(cfg, "PORTA_AGENTES", "Porta dos agentes", "Só com a proxy fechada no firewall.", 1, 65535)
                         + "</div>"
                         + interruptor("FIREWALL_PROXY_RESTRITA", "Proxy fechada no firewall", lig("FIREWALL_PROXY_RESTRITA"),
                                       "Os hosts só abrem para redes confiáveis e unidades com agente ativo. Exige o firewall restrito."),
                         "Mudanças aqui só ficam se você confirmar em 2 minutos depois de aplicar."))
    else:
        corpo = secao("Textos da página de bloqueio", '<div class="linha-form">'
                      + cmp("TITULO", "Título", _val(cfg, "TITULO"), extra="maxlength=120")
                      + cmp("SUBTITULO", "Subtítulo", _val(cfg, "SUBTITULO"), extra="maxlength=200")
                      + cmp("ORG_NOME", "Órgão", _val(cfg, "ORG_NOME"), extra="maxlength=200")
                      + cmp("ORG_SETOR", "Setor", _val(cfg, "ORG_SETOR"), extra="maxlength=200")
                      + cmp("RESPONSAVEL", "Responsável técnico", _val(cfg, "RESPONSAVEL"), extra="maxlength=200",
                              ajuda="Vazio = sem a linha de responsabilidade.")
                      + "</div>", "Aparecem para quem é bloqueado ou acessa uma rota restrita.")
    titulo = SECOES[sec][0]
    extra = ""
    if sec == "pagina":
        _, tam = C.pagina_bloqueio(cfg)
        grande = (f'<div class="msg msg-erro">{icone("alerta")}<p>A página ficou com {tam} bytes, acima do limite de '
                  f'{C.LIMITE_PAGINA} do nginx: a aplicação vai ser recusada. Encurte os textos.</p></div>') if tam > C.LIMITE_PAGINA else ""
        extra = cartao("Como fica", grande + '<p class="miudo">Abre numa aba nova a página que o visitante bloqueado vê, com os textos do '
                                             'rascunho (salve antes de ver).</p><p><a class="botao secundario" href="/config/pagina/previa" '
                                             'target="_blank" rel="noopener">Ver a página de bloqueio</a></p>')
    corpo = cartao("", form(f"/config/{sec}", h.sessao["csrf"], corpo + '<div class="linha-form"></div>', "Salvar no rascunho",
                            botao_classe="azul")) + extra
    _pagina(h, titulo, corpo, f"/config/{sec}", erro=erro, cod=400 if erro else 200,
            subtitulo={"rede": "Rede interna geral, certificados e acesso", "recursos": "Ligar e desligar proteções, agentes e firewall",
                       "pagina": "O que o visitante bloqueado vê"}[sec])


def pagina_previa(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    html_, _ = C.pagina_bloqueio(cfg)
    if html_ is None:
        return _pagina(h, "Página de bloqueio", cartao("", "<p>O modelo da página não está nesta máquina.</p>"), "/config/pagina", cod=404)
    h.html_previa(html_)


def geral_salvar(h, sec):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    try:
        novo = C.gerais_do_formulario(h.f, cfg, SECOES[sec][1])
        if (sec == "rede" and novo.get("PAINEL_EXTERNO") == "1" and C.efetivo(cfg, "PAINEL_EXTERNO") != "1"
                and not _u(h)["totp_segredo_cifrado"]):
            # de fora só entra quem tem 2FA: sem ela, quem liga ficaria trancado do lado de fora
            raise C.ErroConfig("Antes de abrir o painel de fora, ligue a verificação em duas etapas na sua conta "
                               "(Minha conta): de fora, só entra quem a tem ligada.")
    except C.ErroConfig as err:
        return geral(h, sec, str(err), {k: (("1" if h.f.get(k) == "1" else "0") if C.GERAIS[k] == "liga" else h.f.get(k, ""))
                                        for k in SECOES[sec][1]})
    _salvar(h, novo, f"/config/{sec}", f"{SECOES[sec][0]}: salvo no rascunho.")


# ======================================================================== aplicar
def aplicar_get(h):
    cs = h.sessao["csrf"]
    sit = h.painel.executor.executar("config-situacao", {})
    pend = None
    for linha in sit.saida.splitlines():
        if linha.startswith("PENDENTE "):
            pend = [linha.split()[1], 0]
        elif linha.startswith("ATE ") and pend:
            pend[1] = int(linha.split()[1])
    voltou = ""
    rq = _rascunho(h)
    if not pend and rq.tem_pendente():
        # a configuração aplicada não está mais esperando: foi confirmada ou voltou (sozinha ou em outra aba)
        ult = next((a for a in h.painel.servidor.alteracoes(200) if a["acao"] in ("config-confirmada", "config-revertida")), None)
        if ult and ult["acao"] == "config-revertida":
            rq.restaurar_pendente()
            voltou = (f'<div class="msg msg-aviso">{icone("alerta")}<p>A configuração aplicada voltou à anterior às '
                      f'{e(ult["quando"][11:16])} (não foi confirmada a tempo). <strong>Suas alterações continuam no rascunho</strong>: '
                      f'revise, aplique de novo e clique em <strong>Manter</strong>.</p></div>')
        else:
            rq.descartar_pendente()
    if pend:
        resta = max(0, pend[1] - int(hora.agora()))
        corpo = cartao("Confirme a configuração nova",
                       f'<div class="msg msg-aviso">{icone("relogio")}<p>A configuração nova <strong>já está valendo</strong>. '
                       f'Como ela pode cortar o seu acesso, ela volta sozinha à anterior em '
                       f'<strong data-contagem="{pend[1]}">{resta // 60}:{resta % 60:02d}</strong> se você não confirmar. '
                       f'Se você está vendo esta página normalmente, está tudo certo: clique em <strong>Manter</strong>.</p></div>'
                       '<div class="acoes-linha esquerda">'
                       + form("/config/confirmar", cs, oculto("id", pend[0]), "Manter a configuração nova", botao_classe="azul")
                       + form("/config/reverter", cs, oculto("id", pend[0]), "Desfazer agora", "",
                              "Voltar agora à configuração anterior?", "perigo-leve") + "</div>", classe="destaque")
        return _pagina(h, "Aplicar configuração", corpo, "/config/aplicar")
    atual = _atual(h)
    if atual is None:
        return _sem_config(h)
    rasc = _rascunho(h).ler()
    difs = C.diferencas(atual, rasc) if rasc is not None else []
    if not difs:
        if rasc is not None:
            _rascunho(h).descartar()
        corpo = voltou + cartao("", '<div class="vazio">' + icone("ok") + '<p>Nenhuma alteração esperando. Edite em Hosts, Clientes, '
                                    'Rede e acesso, Recursos ou Página de bloqueio; as mudanças aparecem aqui para revisar.</p></div>')
        return _pagina(h, "Aplicar configuração", corpo + _historico(h), "/config/aplicar")
    arrisca = any(d[4] for d in difs)
    linhas = [f'<tr><td>{e(r)}{"<span class=sub>pede confirmação</span>" if a else ""}</td>'
              f'<td class="det">{e(x) if x else "<span class=miudo>(vazio)</span>"}</td>'
              f'<td class="det">{e(y) if y else "<span class=miudo>(vazio)</span>"}</td></tr>'
              for _, r, x, y, a in difs]
    aviso = (f'<div class="msg msg-aviso">{icone("alerta")}<p>Algumas alterações podem cortar o acesso (domínio, porta, rede '
             f'interna, firewall). Depois de aplicar, você terá <strong>2 minutos</strong> para confirmar; sem isso, tudo volta '
             f'à configuração anterior sozinho.</p></div>') if arrisca else ""
    corpo = voltou + (cartao(f"{len(difs)} alteração(ões) para aplicar", aviso + tabela(["O quê", "Antes", "Depois"], linhas)
                    + '<div class="form-acoes">'
                    + form("/config/descartar", cs, "", "Descartar o rascunho", "", "Descartar todas as alterações não aplicadas?", "perigo-leve")
                    + form("/config/aplicar", cs, "", "Aplicar agora", "", "", "azul") + "</div>",
                    descricao="O servidor valida tudo antes de mexer em qualquer coisa; se o nginx recusar, a configuração "
                              "anterior continua valendo. Leva de alguns segundos a poucos minutos."))
    _pagina(h, "Aplicar configuração", corpo + _historico(h), "/config/aplicar")


def aplicar_post(h):
    (atual, base), rasc = _atual_e_base(h), _rascunho(h).ler()
    if atual is None or rasc is None:
        return h.ir("/config/aplicar")
    difs = C.diferencas(atual, rasc)
    if not difs:
        _rascunho(h).descartar()
        return h.ir("/config/aplicar")
    seg = C.SEGUNDOS_CONFIRMAR if any(d[4] for d in difs) else 0
    u = _u(h)
    try:
        r = h.painel.executor.executar("config-aplicar", {"conteudo": C.conteudo(rasc, base), "confirmar_em": str(seg)},
                                       quem=u["login"] if u["login_tipo"] == "nome" else "admin", ip_admin=h.ip)
    except executor.ErroAcao as x:
        h.audit("config-aplicar", "recusado", "", {"motivo": str(x)})
        h.avisar(erro=str(x))
        return h.ir("/config/aplicar")
    h.audit("config-aplicar", "ok" if r.ok else "erro", r.pendente[0] if r.pendente else "",
            {"alteracoes": [d[0] for d in difs][:60], "saida": r.mensagem()[:300]})
    if not r.ok:
        h.avisar(erro=r.saida.replace("ERRO: ", "") or "a configuração não foi aplicada")
        return h.ir("/config/aplicar")
    if r.pendente:
        _rascunho(h).guardar_pendente()   # só some ao confirmar; se voltar, as alterações não se perdem
    else:
        _rascunho(h).descartar()
    threading.Thread(target=h.painel.saude.verificar, daemon=True).start()   # a faixa já mostra a pendência
    if r.pendente:
        h.avisar(aviso="Configuração aplicada. Confirme abaixo para mantê-la.")
    else:
        h.avisar(aviso=f"Configuração aplicada: {len(difs)} alteração(ões). O nginx já foi recarregado.")
    h.ir("/config/aplicar" if r.pendente else "/config/hosts")


ROTULO_HIST = {"config-aplicada": "Aplicada", "config-confirmada": "Mantida (confirmada)", "config-revertida": "Desfeita / voltou"}


def _historico(h):
    """Aplicações anteriores (o servidor guarda as 30 últimas): voltar ao que estava antes de qualquer uma."""
    alts = [a for a in h.painel.servidor.alteracoes(2000) if a["acao"] in ROTULO_HIST and re.fullmatch(r"[0-9]{14}", a["ip"] or "")]
    if not alts:
        return ""
    estado = {}
    for a in alts:                       # mais recente primeiro: o último evento de cada aplicação
        estado.setdefault(a["ip"], a["acao"])
    aplicadas = [a for a in alts if a["acao"] == "config-aplicada"][:30]
    cs = h.sessao["csrf"]
    linhas = []
    for i, a in enumerate(aplicadas):
        st = estado.get(a["ip"], "config-aplicada")
        selo_ = selo("em vigor" if i == 0 and st != "config-revertida" else ROTULO_HIST[st],
                     "ok" if i == 0 and st != "config-revertida" else ("aviso" if st == "config-revertida" else "neutro"))
        botao = form("/config/historico/voltar", cs, oculto("id", a["ip"]), "Voltar ao que era antes desta", "",
                     f'Voltar a configuração ao que estava ANTES da aplicação de {a["quando"][:16]}? Tudo o que foi aplicado '
                     'depois dela também é desfeito. O nginx é reinstalado (leva alguns minutos).', "perigo-leve")
        linhas.append(f'<tr><td class="data">{e(a["quando"][:16])}</td><td>{e(a["quem"])}</td><td class="mono">{e(a["ip"])}</td>'
                      f'<td>{selo_}</td><td class="acoes">{botao}</td></tr>')
    return cartao("Histórico de aplicações", tabela(["Quando", "Quem", "Identificação", "Situação", ""], linhas),
                  descricao="O servidor guarda as 30 últimas. \"Voltar ao que era antes desta\" restaura a configuração do painel "
                            "como estava antes daquela aplicação (o .env não muda). Use se uma mudança antiga causou problema.")


def historico_voltar(h):
    _pendente_acao(h, "config-reverter", "Configuração restaurada ao que era antes dessa aplicação.", historico=True)


def _pendente_acao(h, acao, ok_msg, historico=False):
    u = _u(h)
    try:
        r = h.painel.executor.executar(acao, {"id": h.f.get("id", "")}, quem=u["login"] if u["login_tipo"] == "nome" else "admin",
                                       ip_admin=h.ip)
    except executor.ErroAcao as x:
        h.avisar(erro=str(x))
        return h.ir("/config/aplicar")
    h.audit(acao, "ok" if r.ok else "erro", h.f.get("id", ""), {"saida": r.mensagem()[:300]})
    if r.ok:
        rq = _rascunho(h)
        if acao == "config-confirmar":
            rq.descartar_pendente()
        elif historico:
            pass   # voltar a uma versão antiga não mexe no rascunho
        else:
            rq.restaurar_pendente()
            ok_msg += " Suas alterações continuam no rascunho."
        threading.Thread(target=h.painel.saude.verificar, daemon=True).start()
    h.avisar(aviso=ok_msg) if r.ok else h.avisar(erro=r.saida.replace("ERRO: ", ""))
    h.ir("/config/aplicar")


def confirmar(h):
    _pendente_acao(h, "config-confirmar", "Configuração nova mantida.")


def reverter(h):
    _pendente_acao(h, "config-reverter", "Configuração anterior restaurada.")


def descartar(h):
    _rascunho(h).descartar()
    h.audit("config-rascunho-descartado", "ok")
    h.avisar(aviso="Rascunho descartado: nada foi alterado no servidor.")
    h.ir("/config/aplicar")


ROTAS = {
    ("GET", "/config/hosts"): (hosts, "ok"),
    ("GET", "/config/hosts/novo"): (host_novo, "ok"),
    ("GET", "/config/hosts/editar"): (host_editar, "ok"),
    ("POST", "/config/hosts/salvar"): (host_salvar, "ok"),
    ("POST", "/config/hosts/remover"): (host_remover, "ok"),
    ("GET", "/config/clientes/novo"): (cliente_novo, "ok"),
    ("GET", "/config/clientes/editar"): (cliente_editar, "ok"),
    ("POST", "/config/clientes/salvar"): (cliente_salvar, "ok"),
    ("POST", "/config/clientes/remover"): (cliente_remover, "ok"),
    ("GET", "/config/rede"): (lambda h: geral(h, "rede"), "ok"),
    ("POST", "/config/rede"): (lambda h: geral_salvar(h, "rede"), "ok"),
    ("GET", "/config/recursos"): (lambda h: geral(h, "recursos"), "ok"),
    ("POST", "/config/recursos"): (lambda h: geral_salvar(h, "recursos"), "ok"),
    ("GET", "/config/pagina"): (lambda h: geral(h, "pagina"), "ok"),
    ("POST", "/config/pagina"): (lambda h: geral_salvar(h, "pagina"), "ok"),
    ("GET", "/config/pagina/previa"): (pagina_previa, "ok"),
    ("GET", "/config/aplicar"): (aplicar_get, "ok"),
    ("POST", "/config/aplicar"): (aplicar_post, "ok"),
    ("POST", "/config/confirmar"): (confirmar, "ok"),
    ("POST", "/config/reverter"): (reverter, "ok"),
    ("POST", "/config/descartar"): (descartar, "ok"),
    ("POST", "/config/historico/voltar"): (historico_voltar, "ok"),
}
