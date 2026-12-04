"""Configuração feita pelo painel (painel.env): leitura, rascunho, diferenças e riscos.

A configuração é um dicionário CHAVE -> valor, com as mesmas chaves do .env (a ferramenta
"acesso-restrito config mostrar" devolve os valores atuais; "config aplicar" recebe o
conjunto novo). Aqui ficam só a organização em hosts/clientes, a validação de formulário
(a validação definitiva é a do gerador, no servidor) e o cálculo do que muda.

O rascunho (edições ainda não aplicadas) fica num arquivo JSON na pasta de dados do painel."""
import ipaddress
import json
import os
import re

RX_PREFIXO = re.compile(r"^[A-Z][A-Z0-9_]{1,20}$")
RX_CLIENTE = re.compile(r"^[A-Z][A-Z0-9]{1,11}$")
RX_DOMINIO = re.compile(r"^(?=.{4,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$")
RX_HOST = re.compile(r"^(?:[A-Za-z0-9.-]{1,253}|\[[0-9A-Fa-f:]+\])$")
RX_ROTA = re.compile(r"^/[A-Za-z0-9/_.-]+$")
RX_ZONA = re.compile(r"^[A-Z][A-Z0-9_]{1,30}$")
RX_EMAIL = re.compile(r"^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$")
RX_ARQ = re.compile(r"^(/|[A-Za-z]:/)[A-Za-z0-9_-][A-Za-z0-9_.-]*(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*$")   # absoluto, sem .., engine:, store:, // (caminho de rede)
CAMPOS_HOST = ("ATIVO", "NOME", "DOMINIO", "UPSTREAM", "SSL", "SSL_CERT", "SSL_KEY", "ROTAS_RESTRITAS",
               "PROTEGER_GRAPHQL_RESET", "ZONAS", "PORTA", "CLIENTE")

# rótulos legíveis das chaves gerais (na tela de diferenças)
ROTULOS = {
    "IPS_LIBERADOS": "Rede interna geral", "USAR_CLOUDFLARE": "Cloudflare", "LETSENCRYPT_EMAIL": "E-mail do Let's Encrypt",
    "APENAS_DOMINIO": "Só pelo domínio", "HTTP2": "HTTP/2", "TLS_SESSION_TICKETS": "TLS session tickets",
    "TLS_EARLY_DATA": "TLS 0-RTT (early data)", "LIMITE_REQ_POR_SEGUNDO": "Requisições por segundo por IP",
    "LIMITE_REQ_RAJADA": "Rajada de requisições", "LIMITE_CONEXOES_POR_IP": "Conexões por IP",
    "TEMPO_LIMITE_CLIENTE": "Tempo limite do cliente (s)", "OCULTAR_ERROS_DO_SISTEMA": "Ocultar erros do sistema",
    "OUVINTE": "Agentes das UBS", "AGENTE_EXPIRA": "Validade do IP do agente (s)", "AUTOBLOQUEIO": "Bloqueio automático de robôs",
    "AUTOBLOQUEIO_LIMITE": "Bloqueio automático: tentativas", "AUTOBLOQUEIO_HORAS": "Bloqueio automático: horas",
    "FIREWALL_RESTRITO": "Firewall restrito", "IPS_GESTAO": "IPs da equipe de TI (gestão)", "PORTAS_PUBLICAS": "Portas públicas",
    "FIREWALL_PROXY_RESTRITA": "Proxy fechada no firewall", "PORTA_AGENTES": "Porta dos agentes", "SISTEMAS": "Hosts (lista)",
    "GEOBLOQUEIO": "Bloqueio por país", "GEO_PAISES": "Países permitidos",
    "CLIENTES": "Clientes (lista)", "TITULO": "Página de bloqueio: título", "SUBTITULO": "Página de bloqueio: subtítulo",
    "ORG_NOME": "Página de bloqueio: órgão", "ORG_SETOR": "Página de bloqueio: setor", "RESPONSAVEL": "Página de bloqueio: responsável",
    "PAINEL_EXTERNO": "Painel: acesso de fora", "PAINEL_DOMINIO": "Painel: domínio", "PAINEL_SSL": "Painel: certificado",
    "PAINEL_SSL_CERT": "Painel: certificado (arquivo)", "PAINEL_SSL_KEY": "Painel: chave (arquivo)",
}
ROTULOS_HOST = {"ATIVO": "ligado", "NOME": "nome", "DOMINIO": "domínio", "UPSTREAM": "destino interno", "SSL": "certificado",
                "SSL_CERT": "certificado (arquivo)", "SSL_KEY": "chave (arquivo)", "ROTAS_RESTRITAS": "rotas restritas",
                "PROTEGER_GRAPHQL_RESET": "proteção do GraphQL", "ZONAS": "quem acessa", "PORTA": "porta externa",
                "CLIENTE": "cliente", "IPS_LIBERADOS": "rede interna", "NOME_CLIENTE": "nome"}
# mudanças que podem cortar o acesso do administrador: ficam só com confirmação
RISCO_GERAL = {"IPS_LIBERADOS", "IPS_GESTAO", "FIREWALL_RESTRITO", "FIREWALL_PROXY_RESTRITA", "PORTAS_PUBLICAS",
               "PORTA_AGENTES", "USAR_CLOUDFLARE", "APENAS_DOMINIO", "SISTEMAS", "GEOBLOQUEIO", "GEO_PAISES",
               "PAINEL_EXTERNO", "PAINEL_DOMINIO", "PAINEL_SSL", "PAINEL_SSL_CERT", "PAINEL_SSL_KEY"}
RISCO_HOST = {"ATIVO", "DOMINIO", "PORTA", "UPSTREAM", "SSL", "SSL_CERT", "SSL_KEY", "CLIENTE"}
SEGUNDOS_CONFIRMAR = 120


class ErroConfig(Exception):
    pass


def ler(texto):
    """Saída de "config mostrar" (CHAVE=valor por linha) -> dicionário."""
    d = {}
    for linha in (texto or "").splitlines():
        m = re.match(r"^([A-Z_][A-Z0-9_]*)=(.*)$", linha.strip())
        if m:
            d[m.group(1)] = m.group(2)
    return d


def ler_base(texto):
    """As linhas "#ENV CHAVE=valor" de "config mostrar": o .env sozinho (sem o painel.env)."""
    d = {}
    for linha in (texto or "").splitlines():
        m = re.match(r"^#ENV ([A-Z_][A-Z0-9_]*)=(.*)$", linha.strip())
        if m:
            d[m.group(1)] = m.group(2)
    return d


def lista(v):
    return [x for x in re.split(r"[,;\s]+", v or "") if x]


def hosts(cfg):
    """[{prefixo, ATIVO, NOME, ...}] na ordem de SISTEMAS."""
    saida = []
    for p in lista(cfg.get("SISTEMAS", "ESUS,SAIS")):
        h = {"prefixo": p}
        for c in CAMPOS_HOST:
            h[c] = cfg.get(f"{p}_{c}", "")
        saida.append(h)
    return saida


def clientes(cfg):
    return [{"codigo": c, "nome": cfg.get(f"{c}_NOME", ""), "ips": cfg.get(f"{c}_IPS_LIBERADOS", "")}
            for c in lista(cfg.get("CLIENTES", "").upper())]


def destino(upstream):
    """"http://127.0.0.1:8080" -> ("http", "127.0.0.1", "8080")."""
    m = re.match(r"^(https?)://(\[[^\]]+\]|[^:/]+)(?::([0-9]{1,5}))?/?$", upstream or "")
    if not m:
        return "http", "", ""
    return m.group(1), m.group(2), m.group(3) or ("443" if m.group(1) == "https" else "80")


# ---- validação dos formulários (mensagens para quem não conhece o .env) ---------------
# códigos de país (ISO 3166-1; EU aparece nas listas dos registros regionais)
PAISES_ISO = frozenset("AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET EU FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW".split())


def _ips(texto, campo, obrigatorio=False):
    itens = lista(texto)
    if obrigatorio and not itens:
        raise ErroConfig(f"{campo}: informe pelo menos um IP ou faixa")
    for i in itens:
        try:
            n = ipaddress.ip_network(i, strict=False)
        except ValueError:
            raise ErroConfig(f"{campo}: '{i}' não é um IP nem uma faixa (ex.: 200.10.20.30 ou 192.168.0.0/16)")
        if n.prefixlen < (8 if n.version == 4 else 16):
            raise ErroConfig(f"{campo}: '{i}' é uma faixa larga demais (seria boa parte da internet). "
                             "Use o IP público da Secretaria e as redes internas (ex.: 192.168.0.0/16)")
    return ",".join(itens)


def _porta(texto, campo, minimo=1):
    if not re.fullmatch(r"[0-9]{1,5}", texto or "") or not minimo <= int(texto) <= 65535:
        raise ErroConfig(f"{campo}: porta inválida")
    return str(int(texto))


# códigos que viram começo de chaves do .env: um host/cliente "ORG" gravaria ORG_NOME (a página
# de bloqueio), "PAINEL" mexeria em PAINEL_*, e assim por diante
RESERVADOS = {"PAINEL", "OUVINTE", "INSPECAO", "CONF", "LOG", "SSL", "GEO", "PORTA", "PORTAS", "IPS", "FIREWALL", "AGENTE",
              "AUTOBLOQUEIO", "ATUALIZACAO", "LETSENCRYPT", "CLIENTES", "SISTEMAS", "AR", "NGINX", "TODAS"}


def _reservado(c):
    return c in RESERVADOS or any(k.startswith(c + "_") for k in set(ROTULOS) | set(PADROES))


def host_do_formulario(f, cfg, prefixo_original=""):
    """Formulário do host -> {prefixo, CAMPO: valor}. ErroConfig com a explicação."""
    p = (prefixo_original or f.get("prefixo", "")).strip().upper()
    if not RX_PREFIXO.fullmatch(p):
        raise ErroConfig("Código do host: letras maiúsculas, números e _ (ex.: ESUS, REGULACAO), começando por letra")
    if not prefixo_original and p in lista(cfg.get("SISTEMAS", "")):
        raise ErroConfig(f"Já existe um host com o código {p}")
    if not prefixo_original and _reservado(p):
        raise ErroConfig(f"O código {p} é reservado (usado pelas configurações gerais); escolha outro")
    if p in ("CLIENTES", "SISTEMAS") or RX_CLIENTE.fullmatch(p) and p in lista(cfg.get("CLIENTES", "")):
        raise ErroConfig(f"O código {p} já é usado por um cliente; escolha outro")
    nome = re.sub(r"[\x00-\x1f\x7f\"`$\\]", "", f.get("nome", "")).strip()[:80] or p
    dom = f.get("dominio", "").strip().lower()
    if not RX_DOMINIO.fullmatch(dom):
        raise ErroConfig("Domínio inválido (ex.: esus.seumunicipio.ba.gov.br, sem https:// e sem barra)")
    proto = f.get("protocolo", "http") if f.get("protocolo") in ("http", "https") else "http"
    endereco = f.get("endereco", "").strip()
    if not RX_HOST.fullmatch(endereco):
        raise ErroConfig("Endereço interno inválido (ex.: 127.0.0.1 ou 192.168.0.20)")
    pint = _porta(f.get("porta_interna", ""), "Porta interna")
    externa = f.get("porta_externa", "443").strip() or "443"
    externa = _porta(externa, "Porta externa")
    if externa != "443" and not 1024 <= int(externa) <= 65535:
        raise ErroConfig("Porta externa: use 443 ou uma porta de 1024 a 65535")
    ssl = f.get("ssl", "letsencrypt") if f.get("ssl") in ("letsencrypt", "arquivo") else "letsencrypt"
    cert = key = ""
    if ssl == "arquivo":
        cert, key = f.get("ssl_cert", "").strip(), f.get("ssl_key", "").strip()
        if not (RX_ARQ.fullmatch(cert) and RX_ARQ.fullmatch(key)):
            raise ErroConfig("Certificado próprio: informe o caminho completo do certificado e da chave no servidor, sem espaços "
                             "(ex.: /etc/ssl/esus/fullchain.pem ou C:/nginx/ssl/esus/fullchain.pem)")
    rotas = lista(f.get("rotas", ""))
    for r in rotas:
        if not RX_ROTA.fullmatch(r):
            raise ErroConfig(f"Rota restrita inválida: '{r}' (ex.: /reset, /admin)")
    cli = f.get("cliente", "").strip().upper()
    if cli and cli not in lista(cfg.get("CLIENTES", "").upper()):
        raise ErroConfig("Cliente inexistente")
    acesso = f.get("acesso", "livre")
    if acesso == "todas":
        zonas = "TODAS"
    elif acesso == "zonas":
        zz = [z.upper() for z in lista(f.get("zonas", ""))]
        if not zz:
            raise ErroConfig("Escolha pelo menos uma zona (ou marque 'todas as zonas')")
        for z in zz:
            if not RX_ZONA.fullmatch(z):
                raise ErroConfig(f"Zona inválida: '{z}'")
        zonas = ",".join(zz)
    else:
        zonas = ""
    return {"prefixo": p, "ATIVO": "1" if f.get("ativo") == "1" else "0", "NOME": nome, "DOMINIO": dom,
            "UPSTREAM": f"{proto}://{endereco}:{pint}", "SSL": ssl, "SSL_CERT": cert, "SSL_KEY": key,
            "ROTAS_RESTRITAS": ",".join(rotas), "PROTEGER_GRAPHQL_RESET": "1" if f.get("graphql") == "1" else "0",
            "ZONAS": zonas, "PORTA": externa, "CLIENTE": cli}


def gravar_host(cfg, h):
    novo = dict(cfg)
    p = h["prefixo"]
    sis = lista(novo.get("SISTEMAS", "ESUS,SAIS"))
    for outro in sis:
        if outro != p and novo.get(f"{outro}_DOMINIO", "").lower() == h["DOMINIO"]:
            raise ErroConfig(f"O domínio {h['DOMINIO']} já é do host {outro}: cada host precisa de um domínio próprio")
    if h["ATIVO"] != "1" and not any(novo.get(f"{x}_ATIVO") == "1" for x in sis if x != p):
        raise ErroConfig("Não dá para desligar o último host ligado (a proxy ficaria sem nenhum sistema)")
    if p not in sis:
        sis.append(p)
    novo["SISTEMAS"] = ",".join(sis)
    for c in CAMPOS_HOST:
        novo[f"{p}_{c}"] = h[c]
    if h["PROTEGER_GRAPHQL_RESET"] == "1":   # só um host por vez inspeciona o GraphQL do reset
        for outro in sis:
            if outro != p and novo.get(f"{outro}_PROTEGER_GRAPHQL_RESET") == "1":
                novo[f"{outro}_PROTEGER_GRAPHQL_RESET"] = "0"
    return novo


def remover_host(cfg, p):
    novo = dict(cfg)
    sis = [x for x in lista(novo.get("SISTEMAS", "")) if x != p]
    if not any(novo.get(f"{x}_ATIVO") == "1" for x in sis):
        raise ErroConfig("Não dá para remover o último host ligado")
    novo["SISTEMAS"] = ",".join(sis)
    for c in CAMPOS_HOST:
        novo.pop(f"{p}_{c}", None)
    return novo


def cliente_do_formulario(f, cfg, codigo_original=""):
    c = (codigo_original or f.get("codigo", "")).strip().upper()
    if not RX_CLIENTE.fullmatch(c):
        raise ErroConfig("Código do cliente: 2 a 12 letras maiúsculas e números, sem _ (ex.: ITABUNA)")
    if not codigo_original and c in lista(cfg.get("CLIENTES", "").upper()):
        raise ErroConfig(f"Já existe o cliente {c}")
    if c in lista(cfg.get("SISTEMAS", "")):
        raise ErroConfig(f"O código {c} já é usado por um host; escolha outro")
    if not codigo_original and _reservado(c):
        raise ErroConfig(f"O código {c} é reservado (usado pelas configurações gerais); escolha outro")
    nome = re.sub(r"[\x00-\x1f\x7f\"`$\\]", "", f.get("nome", "")).strip()[:80]
    if not nome:
        raise ErroConfig("Informe o nome do cliente (ex.: Prefeitura Municipal de Itabuna)")
    return {"codigo": c, "nome": nome, "ips": _ips(f.get("ips", ""), "Rede interna do cliente")}


def gravar_cliente(cfg, c):
    novo = dict(cfg)
    cl = lista(novo.get("CLIENTES", "").upper())
    if c["codigo"] not in cl:
        cl.append(c["codigo"])
    novo["CLIENTES"] = ",".join(cl)
    novo[f"{c['codigo']}_NOME"] = c["nome"]
    novo[f"{c['codigo']}_IPS_LIBERADOS"] = c["ips"]
    return novo


def remover_cliente(cfg, codigo):
    em_uso = [h["prefixo"] for h in hosts(cfg) if h["CLIENTE"] == codigo]
    if em_uso:
        raise ErroConfig(f"O cliente {codigo} tem hosts ({', '.join(em_uso)}); troque o cliente deles antes")
    novo = dict(cfg)
    novo["CLIENTES"] = ",".join(x for x in lista(novo.get("CLIENTES", "").upper()) if x != codigo)
    novo.pop(f"{codigo}_NOME", None)
    novo.pop(f"{codigo}_IPS_LIBERADOS", None)
    return novo


GERAIS = {   # chave -> (tipo, validação)
    "IPS_LIBERADOS": "ips_obrigatorio", "IPS_GESTAO": "ips", "LETSENCRYPT_EMAIL": "email",
    "USAR_CLOUDFLARE": "liga", "APENAS_DOMINIO": "liga", "HTTP2": "liga", "TLS_SESSION_TICKETS": "liga", "TLS_EARLY_DATA": "liga",
    "OCULTAR_ERROS_DO_SISTEMA": "liga", "OUVINTE": "liga", "AUTOBLOQUEIO": "liga", "FIREWALL_RESTRITO": "liga",
    "FIREWALL_PROXY_RESTRITA": "liga", "GEOBLOQUEIO": "liga", "GEO_PAISES": "paises",
    "LIMITE_REQ_POR_SEGUNDO": "num:0:99999", "LIMITE_REQ_RAJADA": "num:0:99999", "LIMITE_CONEXOES_POR_IP": "num:0:99999",
    "TEMPO_LIMITE_CLIENTE": "num:0:99999", "AGENTE_EXPIRA": "num:60:999999", "AUTOBLOQUEIO_LIMITE": "num:5:1000",
    "AUTOBLOQUEIO_HORAS": "num:0:8760", "PORTA_AGENTES": "num:1:65535", "PORTAS_PUBLICAS": "portas",
    "TITULO": "texto", "SUBTITULO": "texto", "ORG_NOME": "texto", "ORG_SETOR": "texto", "RESPONSAVEL": "texto",
    # acesso de fora ao painel: ligado como os outros recursos; ligado, o domínio é obrigatório
    "PAINEL_EXTERNO": "liga", "PAINEL_DOMINIO": "dominio", "PAINEL_SSL": "ssl", "PAINEL_SSL_CERT": "arquivo",
    "PAINEL_SSL_KEY": "arquivo",
}


def gerais_do_formulario(f, cfg, chaves):
    """Só as chaves da seção enviada (os checkboxes desmarcados não vêm no formulário)."""
    novo = dict(cfg)
    for k in chaves:
        t = GERAIS[k]
        v = f.get(k, "")
        if t == "liga":
            novo[k] = "1" if v == "1" else "0"
        elif t == "ips_obrigatorio":
            novo[k] = _ips(v, ROTULOS[k], obrigatorio=True)
        elif t == "ips":
            novo[k] = _ips(v, ROTULOS[k])
        elif t == "email":
            v = v.strip()
            if v and not RX_EMAIL.fullmatch(v):
                raise ErroConfig("E-mail inválido")
            novo[k] = v
        elif t.startswith("num:"):
            _, a, b = t.split(":")
            if not re.fullmatch(r"[0-9]{1,6}", v.strip()) or not int(a) <= int(v) <= int(b):
                raise ErroConfig(f"{ROTULOS[k]}: use um número de {a} a {b}")
            novo[k] = str(int(v))
        elif t == "paises":
            pp = [x.upper() for x in lista(v)]
            if not pp or any(not re.fullmatch(r"[A-Z]{2}", x) for x in pp):
                raise ErroConfig("Países permitidos: códigos de 2 letras separados por vírgula (ex.: BR ou BR, PT)")
            ruins = [x for x in pp if x not in PAISES_ISO]
            if ruins:
                raise ErroConfig(f"Países permitidos: código desconhecido {', '.join(ruins)}"
                                 + (" (Reino Unido é GB)" if "UK" in ruins else "") + ". Use os códigos de 2 letras da lista.")
            novo[k] = ",".join(sorted(set(pp), key=pp.index))
        elif t == "dominio":
            v = v.strip().lower().removeprefix("https://").removeprefix("http://").split("/")[0].split(":")[0]
            if v and not RX_DOMINIO.fullmatch(v):
                raise ErroConfig(f"{ROTULOS[k]}: informe só o nome, ex.: painel.seumunicipio.ba.gov.br")
            novo[k] = v
        elif t == "ssl":
            novo[k] = v if v in ("letsencrypt", "arquivo") else "letsencrypt"
        elif t == "arquivo":
            v = v.strip().replace("\\", "/")
            if v and not RX_ARQ.fullmatch(v):
                raise ErroConfig(f"{ROTULOS[k]}: caminho completo do arquivo no servidor, sem espaços (ex.: /etc/ssl/painel/fullchain.pem)")
            novo[k] = v
        elif t == "portas":
            pp = lista(v)
            for x in pp:
                _porta(x, ROTULOS[k])
            novo[k] = ",".join(pp)
        else:
            novo[k] = re.sub(r"[\x00-\x1f\x7f\"`$\\]", "", v).strip()[:200]
    if novo.get("FIREWALL_RESTRITO") == "1" and not lista(novo.get("IPS_GESTAO", "")):
        raise ErroConfig("Firewall restrito exige os IPs da equipe de TI (gestão), senão a equipe perde o acesso à máquina")
    if novo.get("FIREWALL_PROXY_RESTRITA") == "1" and novo.get("FIREWALL_RESTRITO") != "1":
        raise ErroConfig("Proxy fechada no firewall exige o firewall restrito ligado")
    if "PAINEL_EXTERNO" in chaves:
        _painel_externo(novo)
    if "PORTA_AGENTES" in chaves and novo.get("PORTA_AGENTES") in ("80", "443", "18089", "18090", "18091"):
        raise ErroConfig("Porta dos agentes: use outra (80 e 443 são dos sistemas; 18089 a 18091 são internas da proxy). Ex.: 8443")
    return novo


def _painel_externo(novo):
    """Acesso de fora ao painel. Desligado: só as redes liberadas abrem o painel (se houver domínio, ele
    vale só para elas). Ligado: o domínio é obrigatório, com HTTPS (Let's Encrypt, com o e-mail geral,
    ou arquivo próprio), e de fora só entra quem tem a verificação em duas etapas."""
    if novo.get("PAINEL_EXTERNO") != "1":
        return
    dom = novo.get("PAINEL_DOMINIO", "")
    if not dom:
        raise ErroConfig("Para abrir o painel de fora, informe o domínio do painel (ex.: painel.seumunicipio.ba.gov.br)")
    usados = {x["DOMINIO"] for x in hosts(novo) if x.get("DOMINIO")}
    if dom in usados:
        raise ErroConfig(f"O domínio {dom} já é de um sistema protegido: use um domínio só para o painel (ex.: painel.{dom.split('.', 1)[-1]})")
    if novo.get("PAINEL_SSL", "letsencrypt") == "arquivo":
        if not novo.get("PAINEL_SSL_CERT") or not novo.get("PAINEL_SSL_KEY"):
            raise ErroConfig("Certificado próprio do painel: informe o caminho do certificado e o da chave")
    elif not novo.get("LETSENCRYPT_EMAIL"):
        raise ErroConfig("O certificado do painel pelo Let's Encrypt usa o e-mail do Let's Encrypt (acima): preencha-o")


# ---- diferenças e risco ------------------------------------------------------------------
def rotulo(chave, cfg):
    if chave in ROTULOS:
        return ROTULOS[chave]
    for p in sorted(lista(cfg.get("SISTEMAS", "")) + lista(cfg.get("CLIENTES", "")), key=len, reverse=True):
        if chave.startswith(p + "_"):
            c = chave[len(p) + 1:]
            tipo = "Cliente" if p in lista(cfg.get("CLIENTES", "")) else "Host"
            return f"{tipo} {p}: {ROTULOS_HOST.get(c, c.lower())}"
    return chave


# valores padrão do gerador: chave ausente = padrão (não conta como alteração)
PADROES = {"USAR_CLOUDFLARE": "0", "APENAS_DOMINIO": "1", "HTTP2": "0", "TLS_SESSION_TICKETS": "0", "TLS_EARLY_DATA": "0",
           "OCULTAR_ERROS_DO_SISTEMA": "1", "LIMITE_REQ_POR_SEGUNDO": "50", "LIMITE_REQ_RAJADA": "500", "LIMITE_CONEXOES_POR_IP": "300",
           "TEMPO_LIMITE_CLIENTE": "15", "OUVINTE": "0", "AGENTE_EXPIRA": "1800", "AUTOBLOQUEIO": "1", "AUTOBLOQUEIO_LIMITE": "20",
           "AUTOBLOQUEIO_HORAS": "24", "FIREWALL_RESTRITO": "0", "PORTAS_PUBLICAS": "", "FIREWALL_PROXY_RESTRITA": "0",
           "PORTA_AGENTES": "8443", "SISTEMAS": "ESUS,SAIS", "GEOBLOQUEIO": "0", "GEO_PAISES": "BR",
           "PAINEL_EXTERNO": "0", "PAINEL_DOMINIO": "", "PAINEL_SSL": "letsencrypt", "PAINEL_SSL_CERT": "", "PAINEL_SSL_KEY": ""}
PADROES_HOST = {"ATIVO": "0", "SSL": "letsencrypt", "PROTEGER_GRAPHQL_RESET": "0", "PORTA": "443"}


SUFIXOS_HOST = sorted(set(ROTULOS_HOST) | RISCO_HOST | set(PADROES_HOST), key=len, reverse=True)


def sufixo_host(k, *cfgs):
    """Campo de host/cliente da chave: pelo código cadastrado (que pode ter "_", ex.: PEC_NOVO)
    ou, sem cadastro, pelo final conhecido (_DOMINIO, _SSL_CERT...). "" se não for de host."""
    if k in PADROES or k in RISCO_GERAL:
        return ""
    cods = set()
    for c in cfgs:
        cods |= set(lista(c.get("SISTEMAS", ""))) | set(lista(c.get("CLIENTES", "")))
    for p in sorted(cods, key=len, reverse=True):
        if k.startswith(p + "_"):
            return k[len(p) + 1:]
    for s in SUFIXOS_HOST:
        if k.endswith("_" + s) and len(k) > len(s) + 1:
            return s
    return ""


_LISTAS = re.compile(r"^(IPS_LIBERADOS|IPS_GESTAO|SISTEMAS|CLIENTES|GEO_PAISES|PORTAS_PUBLICAS|.+_IPS_LIBERADOS|.+_ZONAS|.+_ROTAS_RESTRITAS)$")


def _norm(k, v):
    """Valor para comparar: listas sem diferença de separador/espaço/maiúsculas (não é alteração)."""
    if _LISTAS.match(k):
        itens = lista(v)
        if k in ("GEO_PAISES", "SISTEMAS", "CLIENTES") or k.endswith("_ZONAS"):
            itens = [x.upper() for x in itens]
        return ",".join(itens)
    return v


def efetivo(cfg, k):
    if k in cfg:
        return cfg[k]
    if k in PADROES:
        return PADROES[k]
    return PADROES_HOST.get(sufixo_host(k, cfg), "")


def diferencas(atual, novo):
    """[(chave, rótulo, antes, depois, arriscada)] ordenado; chave ausente vale o padrão."""
    saida = []
    base = {**atual, **{k: v for k, v in novo.items()}}
    for k in sorted(set(atual) | set(novo)):
        a, d = efetivo(atual, k), efetivo(novo, k)
        if _norm(k, a) == _norm(k, d):
            continue
        sufixo = sufixo_host(k, atual, novo)
        arriscada = k in RISCO_GERAL or sufixo in RISCO_HOST or k.endswith("_IPS_LIBERADOS")
        saida.append((k, rotulo(k, base), a, d, arriscada))
    return saida


def conteudo(cfg, base=None):
    """Dicionário -> texto CHAVE=valor (o que vai para o servidor). Com a base (o .env), só o que
    difere dela: o .env continua mandando no resto (e editar o .env volta a ter efeito)."""
    if base is None:
        return "".join(f"{k}={v}\n" for k, v in sorted(cfg.items()))
    chaves = sorted(set(cfg) | set(base))
    return "".join(f"{k}={cfg.get(k, '')}\n" for k in chaves if _norm(k, efetivo(cfg, k)) != _norm(k, efetivo(base, k)))


# ---- página de bloqueio (pré-visualização; igual ao gerador) ---------------------------------
LIMITE_PAGINA = 3800   # o nginx limita cada parâmetro a 4096 bytes (a página vai inteira num "return")


def _modelo_pagina():
    aqui = os.path.dirname(os.path.abspath(__file__))
    for d in (os.path.join(aqui, "..", "..", "templates"),                      # repositório e Windows (proxy\painel)
              "/usr/local/lib/sentinela-lite/pacote/templates"):                 # Linux instalado
        arq = os.path.join(d, "404.html.template")
        if os.path.isfile(arq):
            with open(arq, encoding="utf-8") as f:
                return f.read().rstrip("\n")
    return None


def pagina_bloqueio(cfg):
    """(html para ver, tamanho como o gerador mede). html None se o modelo não estiver nesta máquina."""
    import html as _h
    modelo = _modelo_pagina()
    if modelo is None:
        return None, 0
    v = lambda k, p="": efetivo(cfg, k) or p   # noqa: E731
    esc = lambda t: _h.escape(t, quote=True).replace("&#x27;", "&#39;")   # noqa: E731
    rod = ""
    if v("ORG_NOME"):
        rod += f'\n  <div class="a">{esc(v("ORG_NOME"))}</div>'
    if v("ORG_SETOR"):
        rod += f'\n  <div class="b">{esc(v("ORG_SETOR"))}</div>'
    if v("RESPONSAVEL"):
        rod += f'\n  <div>Desenvolvimento e responsabilidade t&eacute;cnica:<br>{esc(v("RESPONSAVEL"))}</div>'
    if rod:
        rod = f"<footer>{rod}\n</footer>"
    p = (modelo.replace("{{TITULO}}", esc(v("TITULO", "Acesso restrito")))
         .replace("{{SUBTITULO}}", esc(v("SUBTITULO", "Acesso restrito aos sistemas internos da instituição")))
         .replace("{{RODAPE}}", rod))
    p = p.replace("\\", "&#92;").replace("'", "&#39;").replace("$", "&#36;")
    tam = len(p.replace("{{AR_ID}}", "$ar_id").replace("{{STATUS}}", "$status").encode("utf-8"))
    return p.replace("{{AR_ID}}", "exemplo-de-id").replace("{{STATUS}}", "404"), tam


# ---- rascunho (edições ainda não aplicadas) ------------------------------------------------
class Rascunho:
    def __init__(self, pasta):
        self.arq = os.path.join(pasta, "rascunho-config.json")

    def ler(self):
        try:
            with open(self.arq, encoding="utf-8") as f:
                d = json.load(f)
            return d if isinstance(d, dict) and all(isinstance(k, str) and isinstance(v, str) for k, v in d.items()) else None
        except (OSError, ValueError):
            return None

    def gravar(self, cfg):
        tmp = self.arq + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(cfg, f, ensure_ascii=False, sort_keys=True)
        os.replace(tmp, self.arq)

    def descartar(self):
        try:
            os.remove(self.arq)
        except OSError:
            pass

    # aplicada esperando confirmação: o rascunho fica guardado até confirmar (se voltar sozinha,
    # as alterações não se perdem: voltam ao rascunho)
    def _pend(self):
        return self.arq.replace(".json", "-pendente.json")

    def guardar_pendente(self):
        if os.path.isfile(self.arq):
            os.replace(self.arq, self._pend())

    def tem_pendente(self):
        return os.path.isfile(self._pend())

    def restaurar_pendente(self):
        if os.path.isfile(self._pend()):
            os.replace(self._pend(), self.arq)

    def descartar_pendente(self):
        try:
            os.remove(self._pend())
        except OSError:
            pass
