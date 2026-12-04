"""Assistente de implantação de um sistema (a tela que aparece depois da configuração inicial
e sempre que se inclui um sistema novo).

O instalador só instala: o nginx sobe sem nenhum sistema (só o painel, na porta da rede interna)
e o e-SUS segue como está. Aqui se escolhe o sistema, o domínio, o endereço interno, quem pode
abrir as rotas restritas, o certificado e (no primeiro) o texto da página de bloqueio. Tudo vai
para o rascunho, e a tela "Aplicar" mostra as diferenças, aplica com reversão automática e pede
a confirmação quando a mudança pode cortar o acesso, como qualquer outra alteração do painel."""
import ipaddress
import socket
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request

from . import configuracao as C
from . import executor
from .paginas import cartao, e, escolha, form, icone, oculto
from .telas_config import _base, _pagina, _rascunho, _sem_config, _u, area, cmp, interruptor, secao

ESUS = {"prefixo": "ESUS", "nome": "e-SUS PEC", "porta_interna": "8080", "rotas": "/reset", "graphql": "1"}
ORG_PADRAO = "Sistema fornecido pela Prefeitura Municipal de "


def sem_sistema(h):
    """Nenhum sistema publicado no nginx (instalação nova): leitura direta dos arquivos, sem chamar a ferramenta."""
    srv = h.painel.servidor
    return srv.instalado() and not [s for s in srv.sistemas() if not s["arquivo"].startswith("00-")]


def ativos(cfg):
    return [x for x in C.hosts(cfg) if x["ATIVO"] == "1"]


def _esus_ativo(cfg):
    return any(x["prefixo"] == "ESUS" and x["ATIVO"] == "1" for x in C.hosts(cfg))


def _municipio(cfg):
    org = cfg.get("ORG_NOME", "")
    return org[len(ORG_PADRAO):] if org.startswith(ORG_PADRAO) else ""


# ======================================================================== e-SUS e SAIS neste servidor
# O instalador só detecta e guarda o backup da configuração; nada é alterado. Aqui o painel mostra o
# que achou, o backup e o que falta para o sistema ficar atrás da proxy, e quem configura decide:
# "Ajustar para mim" (com backup e volta automática) ou fazer à mão, pelo passo a passo.
NOMES = {"esus": "e-SUS PEC", "sais": "SAIS"}
_cache = {"quando": 0.0, "lista": None}


def detectados(h, novo=False):
    """[{codigo, nome, pasta, servico, executando, ssl, dominio, porta, porta_proxy, pronto, ajustado, backup}]."""
    agora = time.monotonic()
    if not novo and _cache["lista"] is not None and agora - _cache["quando"] < 30:
        return _cache["lista"]
    r = h.painel.executor.executar("sistemas-detectar", {})
    v = dict(l.strip().split("=", 1) for l in (r.saida or "").splitlines() if "=" in l and l.strip()[:4] in ("ESUS", "SAIS"))
    lista = []
    for cod in ("esus", "sais"):
        pre = cod.upper() + "_"
        if v.get(pre + "ENCONTRADO") == "1":
            d = {k[len(pre):].lower(): x for k, x in v.items() if k.startswith(pre)}
            d.update(codigo=cod, nome=NOMES[cod])
            lista.append(d)
    _cache.update(quando=agora, lista=lista)
    return lista


def _falta(d):
    itens = []
    if d.get("ssl") == "1":
        itens.append(f"Desligar o HTTPS próprio do {d['nome']}: a proxy passa a cuidar do HTTPS e do certificado.")
    ocupa = {"80", "443"} & ({d.get("porta")} | set((d.get("escuta") or "").split(",")))
    if ocupa or d.get("porta") != d.get("porta_proxy"):
        itens.append(f"Tirar o {d['nome']} da porta {d.get('porta')} (as portas 80 e 443 passam a ser da proxy): "
                     f"ele vai para a porta {d.get('porta_proxy')}, só por dentro.")
    return itens


def _a_mao(d):
    p = d.get("pasta", "")
    if d["codigo"] == "esus":
        passos = [f"Pare o serviço <strong>{e(d.get('servico') or 'e-SUS-PEC')}</strong>."]
        if d.get("ssl") == "1":
            passos.append(f"Desligue o HTTPS próprio: mova para fora da pasta <code>{e(p)}/certmgr/config</code> os arquivos "
                          "<code>ssl.properties</code> e <code>container.p12</code> (é o que o <code>certmgr --disable</code> faz).")
        passos.append(f"Em <code>{e(p)}/config/application.properties</code>, deixe <code>server.port={e(d.get('porta_proxy'))}</code>.")
    else:
        passos = [f"No arquivo <code>{e(p)}/.env</code>, deixe: <code>SSL_DESATIVADO=true</code>, <code>HTTPS_ENABLED=false</code> e "
                  f"<code>APP_PORT={e(d.get('porta_proxy'))}</code>."]
    passos.append(f"Inicie o serviço de novo e confira se ele abre em <code>http://127.0.0.1:{e(d.get('porta_proxy'))}</code> "
                  "neste servidor. Depois, clique em <strong>Conferir de novo</strong>.")
    return "<ol>" + "".join(f"<li>{x}</li>" for x in passos) + "</ol>"


def cartao_detectados(h, lista, protegidos=()):
    if not lista:
        return ""
    cs = h.sessao["csrf"]
    blocos = []
    for d in lista:
        hoje = (f"HTTPS próprio na porta {e(d.get('porta'))}" if d.get("ssl") == "1" else f"HTTP na porta {e(d.get('porta'))}")
        linhas = [("Pasta", f'<span class="mono">{e(d.get("pasta"))}</span>'),
                  ("Serviço", f'{e(d.get("servico") or "-")} ({"em execução" if d.get("executando") == "1" else "parado"})'),
                  ("Como responde hoje", hoje + (f" · domínio {e(d.get('dominio'))}" if d.get("dominio") else "")),
                  ("Backup da configuração", f'<span class="mono">{e(d.get("backup"))}</span>' if d.get("backup")
                   else "ainda não foi feito (é feito na instalação e antes de qualquer ajuste)")]
        corpo = "<dl class=\"info\">" + "".join(f"<dt>{t}</dt><dd>{x}</dd>" for t, x in linhas) + "</dl>"
        cod = d["codigo"]
        acoes = []
        if cod in protegidos:
            corpo += (f'<div class="msg msg-ok">{icone("ok")}<p><strong>Protegido pela proxy.</strong> Para mudar algo, '
                      f'edite o host em <a href="/config/hosts">Hosts</a>.</p></div>')
        elif d.get("pronto") == "1":
            corpo += (f'<div class="msg msg-ok">{icone("ok")}<p><strong>Pronto para ficar atrás da proxy.</strong> '
                      f'Endereço interno: <span class="mono">http://127.0.0.1:{e(d.get("porta_proxy"))}</span>.</p></div>')
            acoes.append(f'<a class="botao azul" href="/implantar?sistema={cod}">Implantar o {e(d["nome"])}</a>')
        else:
            corpo += (f'<div class="msg msg-aviso">{icone("alerta")}<div><p><strong>Nada foi alterado.</strong> Para a proxy '
                      f'proteger o {e(d["nome"])}, falta:</p><ul>' + "".join(f"<li>{e(x)}</li>" for x in _falta(d)) + "</ul></div></div>"
                      f'<details class="recolhido"><summary>Prefiro fazer à mão</summary>{_a_mao(d)}</details>')
            acoes.append(form("/implantar/ajustar", cs, oculto("sistema", cod), "Ajustar para mim", "",
                              f"O {d['nome']} será ajustado e reiniciado (pode levar alguns minutos). Antes, a configuração "
                              "dele é guardada; se ele não voltar a responder, tudo volta sozinho. Continuar?", "azul"))
            acoes.append('<a class="botao azul-leve" href="/implantar?conferir=1">Conferir de novo</a>')
        if d.get("ajustado") == "1" and cod not in protegidos:
            acoes.append(form("/implantar/reverter", cs, oculto("sistema", cod), "Desfazer o ajuste", "",
                              f"Voltar o {d['nome']} à configuração original (de antes da proxy)? Se a proxy já atende "
                              "ele nas portas 80/443, remova-o em Hosts antes.", "perigo-leve"))
        corpo += '<div class="acoes-linha esquerda">' + "".join(acoes) + "</div>"
        blocos.append(cartao(f"{d['nome']} encontrado neste servidor", corpo))
    return "".join(blocos)


def _conflito_local(h, x):
    """O host aponta para um e-SUS/SAIS deste servidor que ainda ocupa a 80/443 ou usa HTTPS próprio?"""
    _, end, porta = C.destino(x["UPSTREAM"])
    if end not in ("127.0.0.1", "localhost", "::1", "[::1]"):
        return None
    for d in detectados(h, novo=True):
        alvo = (x["prefixo"] == "ESUS" and d["codigo"] == "esus") or (x["prefixo"] == "SAIS" and d["codigo"] == "sais")
        if alvo and d.get("pronto") != "1":
            return d
    return None


def _form(h, cfg, erro="", valores=None, avisos=None, sistema=""):
    primeiro = not ativos(cfg)
    esus_livre = not _esus_ativo(cfg)
    det = detectados(h, novo=bool(h.path.endswith("conferir=1")))
    v = valores or {"tipo": "esus" if esus_livre else "outro", "protocolo": "http", "endereco": "127.0.0.1",
                    "porta_interna": ESUS["porta_interna"] if esus_livre else "", "ssl": "letsencrypt",
                    "ips": cfg.get("IPS_LIBERADOS", ""), "email": cfg.get("LETSENCRYPT_EMAIL", ""),
                    "municipio": _municipio(cfg), "setor": cfg.get("ORG_SETOR", "") or "Secretaria Municipal de Saúde"}
    if not valores:   # já vem preenchido com o que foi encontrado neste servidor
        alvo = next((d for d in det if d["codigo"] == (sistema or ("esus" if esus_livre else ""))), None)
        if alvo and alvo["codigo"] == "esus" and esus_livre:
            v.update(tipo="esus", porta_interna=alvo.get("porta_proxy") or "8080", dominio=alvo.get("dominio", ""))
        elif alvo and alvo["codigo"] == "sais":
            v.update(tipo="outro", prefixo="SAIS", nome="SAIS Relatórios", porta_interna=alvo.get("porta_proxy") or "3000",
                     dominio=alvo.get("dominio", ""))
    tipos = ([("esus", "e-SUS PEC")] if esus_livre else []) + [("outro", "Outro sistema (SAIS, regulação, site...)")]
    n = iter(range(1, 10))
    passos = (
        secao(f"{next(n)}. Sistema", '<div class="linha-form">'
              + escolha("tipo", "Qual sistema", tipos, v.get("tipo", ""),
                        "No e-SUS, o /reset e o reset de senha pelo GraphQL ficam só para a rede interna.")
              + cmp("prefixo", "Código (só em outro sistema)", v.get("prefixo", ""),
                    extra='maxlength=21 placeholder="ex.: SAIS" autocapitalize=characters',
                    ajuda="Letras maiúsculas, números e _. Identifica o sistema na configuração.")
              + cmp("nome", "Nome (só em outro sistema)", v.get("nome", ""), extra='maxlength=80 placeholder="ex.: SAIS Relatórios"')
              + "</div>")
        + secao(f"{next(n)}. Endereço público", '<div class="linha-form">'
                + cmp("dominio", "Domínio", v.get("dominio", ""),
                      extra='required maxlength=253 placeholder="ex.: esus.seumunicipio.ba.gov.br"',
                      ajuda="O endereço que os profissionais digitam, sem https://. Precisa apontar para este servidor.")
                + "</div>",
                "Depois de aplicar, a proxy passa a atender esse domínio nas portas 80 e 443 (o sistema fica atrás dela).")
        + secao(f"{next(n)}. Onde o sistema roda", '<div class="linha-form">'
                + escolha("protocolo", "Protocolo", [("http", "http"), ("https", "https")], v.get("protocolo", "http"))
                + cmp("endereco", "Endereço (IP ou nome)", v.get("endereco", ""), extra='required maxlength=253 placeholder="127.0.0.1"',
                      ajuda="127.0.0.1 se o sistema roda neste servidor.")
                + cmp("porta_interna", "Porta", v.get("porta_interna", ""), "number", 'min=1 max=65535 required placeholder="8080"',
                      ajuda="e-SUS: 8080. A proxy fecha essa porta para quem vem de fora.")
                + "</div>")
        + secao(f"{next(n)}. Rede interna", area("ips", "IPs e faixas da rede interna", v.get("ips", ""),
                                                 "O IP público da Secretaria de Saúde (descubra abrindo https://ifconfig.me num "
                                                 "computador de lá) e as redes locais. Separe por vírgula.",
                                                 'required maxlength=2000'),
                "Só daqui se abrem as rotas restritas (como o /reset do e-SUS) e o próprio painel. "
                "Vale para todos os sistemas.")
        + secao(f"{next(n)}. Certificado (HTTPS)", '<div class="linha-form">'
                + escolha("ssl", "Tipo", [("letsencrypt", "Let's Encrypt (grátis, renova sozinho)"),
                                          ("arquivo", "Certificado próprio (arquivo)")], v.get("ssl", "letsencrypt"),
                          "Let's Encrypt precisa do domínio apontando para cá e da porta 80 aberta para a internet.")
                + cmp("email", "E-mail para os avisos do certificado", v.get("email", ""), "email",
                      'maxlength=200 placeholder="ti@seumunicipio.ba.gov.br"', "Só no Let's Encrypt.")
                + cmp("ssl_cert", "Certificado (caminho no servidor)", v.get("ssl_cert", ""),
                      extra='maxlength=250 placeholder="/etc/ssl/meu/fullchain.pem"', ajuda="Só no certificado próprio.")
                + cmp("ssl_key", "Chave (caminho no servidor)", v.get("ssl_key", ""),
                      extra='maxlength=250 placeholder="/etc/ssl/meu/privkey.pem"', ajuda="Só no certificado próprio.")
                + "</div>")
    )
    if primeiro:
        passos += secao(f"{next(n)}. Página de bloqueio", '<div class="linha-form">'
                        + cmp("municipio", "Município", v.get("municipio", ""), extra='maxlength=100 placeholder="ex.: Itabuna"')
                        + cmp("setor", "Setor", v.get("setor", ""), extra='maxlength=100')
                        + "</div>", "Aparece para quem for bloqueado. Dá para mudar depois em Página de bloqueio.")
    aviso = ""
    if avisos:
        aviso = (f'<div class="msg msg-aviso">{icone("alerta")}<div><p><strong>Confira antes de seguir:</strong></p><ul>'
                 + "".join(f"<li>{e(a)}</li>" for a in avisos)
                 + '</ul><p>Se estiver tudo certo (por exemplo, o domínio ainda vai ser apontado), clique de novo em '
                   '<strong>Revisar e aplicar</strong>.</p></div></div>') + oculto("mesmo_assim", "1")
    topo = ""
    if primeiro:
        achou = ", ".join(d["nome"] for d in det)
        topo = cartao("Nenhum sistema configurado ainda",
                      "<p>A proxy está instalada, mas ainda não protege nenhum sistema: o que roda neste servidor segue "
                      "exatamente como estava.</p>"
                      + (f"<p>Encontrado neste servidor: <strong>{e(achou)}</strong>. Veja abaixo o que foi encontrado, o "
                         "backup da configuração e o que falta para cada um ficar atrás da proxy.</p>" if det
                         else "<p>Nenhum e-SUS ou SAIS foi encontrado neste servidor. Se o sistema roda em outra máquina, "
                              "informe o endereço dela no formulário.</p>"), classe="destaque")
    intro = ('<p>Informe o sistema que a proxy vai proteger. Nada muda no servidor agora: na próxima tela você '
             'revisa tudo e aplica.</p>')
    protegidos = {c for c, pre in (("esus", "ESUS"), ("sais", "SAIS")) if any(x["prefixo"] == pre and x["ATIVO"] == "1" for x in C.hosts(cfg))}
    corpo = topo + cartao_detectados(h, det, protegidos) + cartao(
        "Dados do sistema", intro + form("/implantar", h.sessao["csrf"], aviso + passos + '<div class="linha-form"></div>',
                                         "Revisar e aplicar", botao_classe="azul"))
    titulo = "Implantar o primeiro sistema" if primeiro else "Implantar um sistema"
    _pagina(h, titulo, corpo, "/config/hosts", erro=erro, cod=400 if erro else 200,
            subtitulo="Domínio, endereço interno, rede interna e certificado")


def implantar_get(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    sistema = urllib.parse.parse_qs(urllib.parse.urlsplit(h.path).query).get("sistema", [""])[0]
    _form(h, cfg, sistema=sistema if sistema in NOMES else "")


def _ajuste(h, acao):
    cod = h.f.get("sistema", "")
    if cod not in NOMES:
        return h.ir("/implantar")
    u = _u(h)
    try:
        r = h.painel.executor.executar(f"sistemas-{acao}", {"sistema": cod}, quem=u["login"] if u["login_tipo"] == "nome" else "admin",
                                       ip_admin=h.ip)
    except executor.ErroAcao as x:
        h.avisar(erro=str(x))
        return h.ir("/implantar")
    _cache["lista"] = None
    h.audit(f"sistema-{acao}", "ok" if r.ok else "erro", cod, {"saida": r.mensagem()[:300]})
    if r.ok:
        h.avisar(aviso=(f"{NOMES[cod]} ajustado: agora responde só por dentro, pronto para ficar atrás da proxy. "
                        "Backup da configuração anterior guardado." if acao == "ajustar"
                        else f"{NOMES[cod]} voltou à configuração original (de antes da proxy)."))
    else:
        h.avisar(erro=(f"O ajuste do {NOMES[cod]} não deu certo e tudo voltou ao que era. "
                       if acao == "ajustar" else f"Não foi possível voltar o {NOMES[cod]}. ") + _ultima(r.mensagem()))
    h.ir("/implantar?conferir=1")


def _ultima(msg):
    linhas = [l.strip() for l in (msg or "").splitlines() if l.strip()]
    return ("Detalhe: " + linhas[-1][:200]) if linhas else ""


def ajustar_post(h):
    _ajuste(h, "ajustar")


def reverter_post(h):
    _ajuste(h, "reverter")


def _conferir(dominio, upstream):
    """Avisos (não impedem): o domínio resolve? o sistema responde no endereço interno?"""
    avisos = []
    try:
        ips = sorted({a[4][0] for a in socket.getaddrinfo(dominio, 443, proto=socket.IPPROTO_TCP)})
        privados = [i for i in ips if ipaddress.ip_address(i.split("%")[0]).is_private]
        if ips and len(privados) == len(ips):
            avisos.append(f"O domínio {dominio} aponta para um IP interno ({', '.join(ips)}): de fora da rede ele não abre, "
                          "e o Let's Encrypt não consegue emitir o certificado.")
    except (OSError, UnicodeError):
        avisos.append(f"O domínio {dominio} não foi encontrado (DNS). Aponte-o para o IP público deste servidor; "
                      "sem isso o Let's Encrypt não emite o certificado.")
    try:
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE   # endereço interno: muitas vezes com certificado próprio
        urllib.request.urlopen(urllib.request.Request(upstream + "/", method="HEAD"), timeout=5, context=ctx).close()
    except urllib.error.HTTPError:
        pass   # respondeu (mesmo com erro HTTP): o sistema está lá
    except (OSError, ValueError):
        avisos.append(f"O sistema não respondeu em {upstream}. Confira o endereço e a porta, e se ele está ligado.")
    return avisos


def implantar_post(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    f = h.f
    primeiro = not ativos(cfg)
    tipo = f.get("tipo", "outro")
    if tipo == "esus":
        if _esus_ativo(cfg):
            return _form(h, cfg, "O e-SUS já está implantado (host ESUS). Para mudar algo, edite-o em Hosts.", dict(f))
        original = "ESUS" if "ESUS" in C.lista(cfg.get("SISTEMAS", "")) else ""
        dados = dict(f, prefixo="ESUS", nome=ESUS["nome"], rotas=ESUS["rotas"], graphql=ESUS["graphql"])
    else:
        original = ""
        dados = dict(f, rotas="", graphql="0")
    dados.update(ativo="1", acesso="livre", porta_externa="443", cliente="")
    try:
        x = C.host_do_formulario(dados, cfg, original)
        novo = C.gravar_host(cfg, x)
        if x["SSL"] == "letsencrypt" and not f.get("email", "").strip():
            raise C.ErroConfig("Informe o e-mail para os avisos do certificado (Let's Encrypt)")
        gerais = {"IPS_LIBERADOS": f.get("ips", ""), "LETSENCRYPT_EMAIL": f.get("email", "") or cfg.get("LETSENCRYPT_EMAIL", "")}
        chaves = ["IPS_LIBERADOS", "LETSENCRYPT_EMAIL"]
        if primeiro:
            mun = f.get("municipio", "").strip()
            gerais.update(ORG_NOME=(ORG_PADRAO + mun) if mun else cfg.get("ORG_NOME", ""), ORG_SETOR=f.get("setor", ""))
            chaves += ["ORG_NOME", "ORG_SETOR"]
        novo = C.gerais_do_formulario(gerais, novo, chaves)
    except C.ErroConfig as err:
        return _form(h, cfg, str(err), dict(f))
    conflito = _conflito_local(h, x)
    if conflito:   # aplicar agora derrubaria a proxy: o sistema ainda ocupa a 80/443 (ou usa HTTPS próprio)
        return _form(h, cfg, f"O {conflito['nome']} deste servidor ainda não está pronto para ficar atrás da proxy: "
                             "use \"Ajustar para mim\" ou o passo a passo no quadro dele, acima, e depois implante.", dict(f))
    if f.get("mesmo_assim") != "1":
        avisos = _conferir(x["DOMINIO"], x["UPSTREAM"])
        if avisos:
            return _form(h, cfg, "", dict(f), avisos)
    _rascunho(h).gravar(novo)
    h.audit("implantar", "ok", x["prefixo"], {"dominio": x["DOMINIO"], "destino": x["UPSTREAM"]})
    h.avisar(aviso=f"{x['NOME']} ({x['DOMINIO']}) pronto para aplicar. Revise abaixo e clique em Aplicar agora.")
    h.ir("/config/aplicar")


# ======================================================================== 1º passo: HTTPS do painel
# Logo depois de criar o administrador: o painel com domínio próprio e HTTPS (e, se quiser, aberto de
# fora), ou deixar para depois (Rede e acesso). Vai para o rascunho, junto com o primeiro sistema.
def _ocupa_80_443(h):
    return [d for d in detectados(h) if d.get("pronto") != "1"
            and ({"80", "443"} & ({d.get("porta")} | set((d.get("escuta") or "").split(","))))]


def acesso_get(h, erro="", valores=None):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    v = valores or {"PAINEL_DOMINIO": C.efetivo(cfg, "PAINEL_DOMINIO"), "LETSENCRYPT_EMAIL": cfg.get("LETSENCRYPT_EMAIL", ""),
                    "PAINEL_EXTERNO": C.efetivo(cfg, "PAINEL_EXTERNO")}
    cs = h.sessao["csrf"]
    aviso = ""
    ocupa = _ocupa_80_443(h)
    if ocupa:
        aviso = (f'<div class="msg msg-aviso">{icone("alerta")}<p>O {e(ocupa[0]["nome"])} deste servidor está nas portas 80/443, '
                 'que o HTTPS do painel vai usar. Ajuste-o antes (na próxima tela, <strong>Ajustar para mim</strong>) e volte a este '
                 'passo em <strong>Rede e acesso</strong>, ou habilite agora e aplique tudo junto depois do ajuste.</p></div>')
    corpo = cartao(
        "HTTPS do painel com domínio próprio",
        '<p>Hoje o painel abre só pelas redes liberadas, na porta 8090, sem HTTPS. Com um <strong>domínio próprio</strong>, '
        'ele passa a abrir com HTTPS (o cadeado do navegador), com certificado gratuito do Let\'s Encrypt que se renova sozinho. '
        '<strong>Recomendado para servidor na nuvem (VPS)</strong> e para abrir o painel de fora.</p>' + aviso
        + form("/implantar/acesso", cs,
               oculto("escolha", "habilitar")
               + '<div class="linha-form">'
               + cmp("PAINEL_DOMINIO", "Domínio do painel", v.get("PAINEL_DOMINIO", ""),
                     extra='maxlength=253 required placeholder="ex.: painel.seumunicipio.ba.gov.br"',
                     ajuda="Só para o painel (não o do e-SUS) e apontando para este servidor.")
               + cmp("LETSENCRYPT_EMAIL", "E-mail do certificado", v.get("LETSENCRYPT_EMAIL", ""), "email",
                     'maxlength=120 required placeholder="ti@seumunicipio.ba.gov.br"',
                     "Recebe os avisos do Let's Encrypt. Vale também para os sistemas cadastrados depois.")
               + '</div>'
               + interruptor("PAINEL_EXTERNO", "Abrir também de fora (pela internet)", v.get("PAINEL_EXTERNO") == "1",
                             "De fora, só entra quem tem a verificação em duas etapas ligada. Sem ela na sua conta, o painel fica "
                             "com HTTPS só para as redes liberadas, e você liga o acesso de fora depois, em Rede e acesso."),
               "Habilitar e continuar", botao_classe="azul")
        + '<div class="acoes-linha esquerda">'
        + form("/implantar/acesso", cs, oculto("escolha", "depois"), "Deixar para depois", "", "", "azul-leve")
        + '<p class="miudo">Dá para habilitar a qualquer momento em <strong>Rede e acesso</strong>.</p></div>',
        classe="destaque")
    _pagina(h, "Acesso ao painel", corpo, "/config/rede", erro=erro, cod=400 if erro else 200,
            subtitulo="Primeiro passo: HTTPS com domínio próprio (opcional)")


def acesso_post(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    if h.f.get("escolha") != "habilitar":
        h.audit("acesso-painel", "ok", "depois")
        h.avisar(aviso="Tudo bem: o HTTPS do painel fica para depois (Rede e acesso). Agora, o sistema que a proxy vai proteger.")
        return h.ir("/implantar")
    f = {k: h.f.get(k, "") for k in ("PAINEL_DOMINIO", "LETSENCRYPT_EMAIL", "PAINEL_EXTERNO")}
    pediu_fora = f["PAINEL_EXTERNO"] == "1"
    tem_2fa = bool(_u(h)["totp_segredo_cifrado"])
    chaves = ["LETSENCRYPT_EMAIL", "PAINEL_DOMINIO", "PAINEL_EXTERNO", "PAINEL_SSL"]
    try:
        if not f["PAINEL_DOMINIO"].strip():
            raise C.ErroConfig("Informe o domínio do painel, ou escolha Deixar para depois")
        if not f["LETSENCRYPT_EMAIL"].strip():
            raise C.ErroConfig("Informe o e-mail do certificado (avisos do Let's Encrypt)")
        dados = {"PAINEL_DOMINIO": f["PAINEL_DOMINIO"], "LETSENCRYPT_EMAIL": f["LETSENCRYPT_EMAIL"], "PAINEL_SSL": "letsencrypt",
                 "PAINEL_EXTERNO": "1" if (pediu_fora and tem_2fa) else "0"}
        novo = C.gerais_do_formulario(dados, cfg, chaves)
        C._painel_externo(dict(novo, PAINEL_EXTERNO="1"))   # mesmas regras do acesso de fora (domínio, e-mail)
    except C.ErroConfig as err:
        return acesso_get(h, str(err), dict(f))
    _rascunho(h).gravar(novo)
    h.audit("acesso-painel", "ok", novo["PAINEL_DOMINIO"], {"de_fora": novo["PAINEL_EXTERNO"]})
    msg = f"HTTPS do painel em {novo['PAINEL_DOMINIO']} pronto para aplicar, junto com o primeiro sistema."
    if pediu_fora and not tem_2fa:
        msg += (" O acesso de fora fica para depois: ligue a verificação em duas etapas em Minha conta e, em seguida, "
                "o acesso de fora em Rede e acesso.")
    try:
        socket.getaddrinfo(novo["PAINEL_DOMINIO"], 443, proto=socket.IPPROTO_TCP)
    except (OSError, UnicodeError):
        msg += f" Atenção: o domínio {novo['PAINEL_DOMINIO']} ainda não foi encontrado (DNS): aponte-o para este servidor antes de aplicar."
    h.avisar(aviso=msg)
    h.ir("/implantar")


ROTAS = {
    ("GET", "/implantar/acesso"): (lambda h: acesso_get(h), "ok"),
    ("POST", "/implantar/acesso"): (acesso_post, "ok"),
    ("GET", "/implantar"): (implantar_get, "ok"),
    ("POST", "/implantar"): (implantar_post, "ok"),
    ("POST", "/implantar/ajustar"): (ajustar_post, "ok"),
    ("POST", "/implantar/reverter"): (reverter_post, "ok"),
}
