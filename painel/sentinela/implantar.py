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
import urllib.error
import urllib.request

from . import configuracao as C
from .paginas import cartao, e, escolha, form, icone, oculto
from .telas_config import _base, _pagina, _rascunho, _sem_config, area, cmp, secao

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


def _form(h, cfg, erro="", valores=None, avisos=None):
    primeiro = not ativos(cfg)
    esus_livre = not _esus_ativo(cfg)
    v = valores or {"tipo": "esus" if esus_livre else "outro", "protocolo": "http", "endereco": "127.0.0.1",
                    "porta_interna": ESUS["porta_interna"] if esus_livre else "", "ssl": "letsencrypt",
                    "ips": cfg.get("IPS_LIBERADOS", ""), "email": cfg.get("LETSENCRYPT_EMAIL", ""),
                    "municipio": _municipio(cfg), "setor": cfg.get("ORG_SETOR", "") or "Secretaria Municipal de Saúde"}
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
                "Depois de aplicar, a proxy passa a atender esse domínio nas portas 80 e 443. Se o e-SUS estiver nessas "
                "portas neste servidor, o instalador o muda para a 8080, com backup.")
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
    intro = ('<p>Informe o sistema que a proxy vai proteger. Nada muda no servidor agora: na próxima tela você '
             'revisa tudo e aplica.</p>')
    corpo = cartao("", intro + form("/implantar", h.sessao["csrf"], aviso + passos + '<div class="linha-form"></div>',
                                    "Revisar e aplicar", botao_classe="azul"))
    titulo = "Implantar o primeiro sistema" if primeiro else "Implantar um sistema"
    _pagina(h, titulo, corpo, "/config/hosts", erro=erro, cod=400 if erro else 200,
            subtitulo="Domínio, endereço interno, rede interna e certificado")


def implantar_get(h):
    cfg = _base(h)
    if cfg is None:
        return _sem_config(h)
    _form(h, cfg)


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
    if f.get("mesmo_assim") != "1":
        avisos = _conferir(x["DOMINIO"], x["UPSTREAM"])
        if avisos:
            return _form(h, cfg, "", dict(f), avisos)
    _rascunho(h).gravar(novo)
    h.audit("implantar", "ok", x["prefixo"], {"dominio": x["DOMINIO"], "destino": x["UPSTREAM"]})
    h.avisar(aviso=f"{x['NOME']} ({x['DOMINIO']}) pronto para aplicar. Revise abaixo e clique em Aplicar agora.")
    h.ir("/config/aplicar")


ROTAS = {
    ("GET", "/implantar"): (implantar_get, "ok"),
    ("POST", "/implantar"): (implantar_post, "ok"),
}
