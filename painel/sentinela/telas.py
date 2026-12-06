"""Telas administrativas: visão geral, consultar IP, exceções (zonas), bloqueios, agentes,
registros, sistemas e diagnóstico. Leitura pelo Servidor (servidor.py); alterações SÓ
pelo executor (lista fechada, executor.py), sempre com auditoria."""
import os
import re
import time
import urllib.parse

from . import auditoria, executor, hora, implantar, origem, saude, servidor
from .paginas import (POR_PAGINA, abas, campo, cartao, copiavel, e, escolha, form, icone, layout, numero, oculto, pagina_de,
                      paginacao, selo, tabela, url)

SIT_TIPO = {"Conectado": "ok", "Atrasado": "aviso", "Sem sinal": "neutro", "Nunca conectou": "info", "Problema": "perigo"}
CAT_TIPO = {"AUTENTICADO": "ok", "TESTE": "info", "DESCONHECIDO": "perigo", "FALHA": "perigo", "REPETIDO": "perigo",
            "ALERTA": "aviso", "IP_DIVERGENTE": "aviso", "FORA_DA_JANELA": "aviso"}
ACAO_ROTULO = {"liberar": "Exceção criada", "bloquear": "Bloqueio", "remover": "Removido", "desbloquear": "Desbloqueio",
               "expirou": "Bloqueio venceu", "agente-novo": "Agente criado", "agente-revogado": "Agente revogado",
               "falso-positivo-removido": "Falso positivo removido", "config-aplicada": "Configuração aplicada",
               "config-confirmada": "Configuração mantida", "config-revertida": "Configuração desfeita",
               "backup-guardado": "Backup guardado", "backup-restaurado": "Backup restaurado",
               "sistemas-ajustar": "Sistema ajustado", "sistemas-reverter": "Sistema voltou ao original"}


def _q(h):
    return dict(urllib.parse.parse_qsl(urllib.parse.urlsplit(h.path).query))


def _u(h):
    return h.painel.banco.um("SELECT * FROM usuarios WHERE id = ?", h.sessao["usuario_id"])


def _srv(h):
    return h.painel.servidor


def _pagina(h, titulo, corpo, ativo, subtitulo="", acoes="", cod=200, aviso="", erro=""):
    fa, fe = h.pegar_aviso()
    h.html(layout(titulo, corpo, _u(h), h.sessao["csrf"], aviso=aviso or fa, erro=erro or fe, ativo=ativo,
                  subtitulo=subtitulo, acoes=acoes, volta=h.path), cod)


def _nao_instalado(h):
    if _srv(h).instalado():
        return ""
    return (f'<div class="msg msg-erro">{icone("alerta")}<p>As listas da proxy não foram encontradas em '
            f'<code>{e(_srv(h).conf)}</code>. A proxy está instalada nesta máquina? '
            f'(variável PAINEL_CONF_DIR do painel)</p></div>')


def _executar(h, acao, p, alvo=""):
    """Roda uma ação da lista fechada; registra na auditoria. Devolve o Resultado (ou None se inválida)."""
    u = _u(h)
    quem = u["login"] if u["login_tipo"] == "nome" else "admin"
    try:
        r = h.painel.executor.executar(acao, p, quem=quem, ip_admin=h.ip)
    except executor.ErroAcao as x:
        h.audit(acao, "recusado", alvo, {"motivo": str(x)})
        h.avisar(erro=str(x))
        return None
    h.audit(acao, "ok" if r.ok else ("confirmar" if r.pede_confirmacao else "erro"), alvo,
            {"saida": r.mensagem()[:300], "codigo": r.rc})
    return r


def _resultado(h, r, destino, sucesso=""):
    if r is not None:
        if r.ok:
            avisos = [re.sub(r"^AVISO:\s*", "", l.strip()) for l in r.saida.splitlines() if l.strip().startswith("AVISO")]
            h.avisar(aviso=(sucesso or r.mensagem()) + "".join(" Atenção: " + a for a in avisos))
        else:
            h.avisar(erro=r.saida.replace("ERRO: ", "") or r.mensagem())
    h.ir(destino)


def _ip_f(h):
    """O IP do formulário já normalizado (como a ferramenta grava)."""
    try:
        return executor.montar("remover", {"ip": h.f.get("ip", "")})[1]
    except executor.ErroAcao:
        return h.f.get("ip", "").strip()


def _quando(b):
    return f'{e(b.get("quando") or "-")}'


def _validade(b, agora):
    if not b["expira"]:
        return selo("Permanente", "neutro")
    if b["expira"] <= agora:
        return selo("Vencido (sai em 1 min)", "aviso")
    resta = b["expira"] - agora
    txt = f"até {time.strftime('%d/%m %H:%M', hora.local(b['expira']))}"
    return selo(txt, "aviso" if resta < 3 * 3600 else "info") + f'<span class="sub">{e(_resta(resta))}</span>'


def _resta(s):
    s = int(s)
    if s < 3600:
        return f"faltam {max(1, s // 60)} min"
    if s < 172800:
        return f"faltam {s // 3600} h"
    return f"faltam {s // 86400} dias"


def _opcoes_cliente(s, geral="Sem cliente (geral)"):
    return [("", geral)] + [(c["codigo"], f'{c["codigo"]} · {c["nome"]}') for c in s.clientes()]


def _campo_cliente(s, rotulo, atual="", geral="Sem cliente (geral)", ajuda=""):
    """Seleção de cliente; vazio quando o servidor não tem clientes."""
    if not s.codigos_clientes():
        return ""
    return escolha("cliente", rotulo, _opcoes_cliente(s, geral), atual, ajuda)


def _cli_selo(c, geral="Geral"):
    return selo(c, "info") if c else selo(geral, "neutro")


def _nome_unidade(nome):
    """"ITABUNA__UBS_CENTRO" -> "UBS_CENTRO" com o cliente embaixo."""
    c, x = servidor.cliente_de(nome)
    return f'{e(x)}<span class="sub">cliente {e(c)}</span>' if c else e(x)


def _quem_curto(q):
    q = q or ""
    return e(q[7:] + " (painel)") if q.startswith("painel/") else e(q)


def _quem_selo(q):
    if servidor.eh_automatico(q):
        return selo("Automático", "aviso")
    if (q or "").startswith("painel/"):
        return f'{e(q[7:])}<span class="sub">pelo painel</span>'
    return e(q or "-")


# ======================================================================== visão geral
def visao_geral(h):
    s, b = _srv(h), h.painel.banco
    u = _u(h)
    agora = hora.agora()
    res = s.resumo()
    sit = res["situacoes"]
    con = sit.get("Conectado", 0)
    prob = sit.get("Problema", 0)
    nums = (numero(res["zonas"], "Exceções", f'{res["nomes_zonas"]} zona(s)', "", "/excecoes", "escudo")
            + numero(res["bloqueios"], "Bloqueios", f'{res["auto"]} automático(s)', "t-perigo" if res["bloqueios"] else "", "/bloqueios", "bloqueio")
            + numero(f'{con}/{res["agentes"]}', "Agentes conectados",
                     f'{prob} com problema' if prob else "sinal nos últimos 10 min",
                     "t-perigo" if prob else ("t-ok" if res["agentes"] and con == res["agentes"] else "t-aviso" if res["agentes"] else ""),
                     "/agentes", "agente")
            + numero(res["sistemas"], "Sistemas protegidos", f'{res["clientes"]} cliente(s)' if res["clientes"] else "atrás da proxy",
                     "", "/clientes" if res["clientes"] else "/config/hosts", "sistema"))

    itens = []
    if not s.instalado():
        itens.append(("perigo", f"As listas da proxy não foram encontradas em <code>{e(s.conf)}</code>."))
    sd, sq, sf = h.painel.saude.obter()
    for n, t in sorted(sd or [], key=lambda x: -x[0]):
        if n != saude.OK:
            itens.append(("perigo" if n == saude.ERRO else "aviso", f'{e(t[:1].upper() + t[1:])}. <a href="/saude">Ver saúde</a>'))
    if sf:
        itens.append(("aviso", f'Não foi possível verificar a saúde do sistema: {e(sf)}. <a href="/saude">Ver saúde</a>'))
    for a in s.agentes():
        if a["situacao"] == "Problema":
            itens.append(("perigo", f'Agente <strong>{e(a["unidade"])}</strong> com problema: {e(a["problema"])}. '
                                    f'<a href="/agentes">Ver agentes</a>'))
        elif a["situacao"] in ("Atrasado", "Sem sinal"):
            itens.append(("aviso", f'Agente <strong>{e(a["unidade"])}</strong> {e(a["situacao"].lower())} '
                                   f'(último sinal {e(a["ha"])}). <a href="/agentes">Ver agentes</a>'))
        elif a["situacao"] == "Nunca conectou":
            itens.append(("aviso", f'Agente <strong>{e(a["unidade"])}</strong> ainda não conectou. Foi instalado na UBS?'))
    for c in s.suspeitos(24, agora)[:5]:
        if not c["bloqueado"] and c["n"] >= 5:
            itens.append(("perigo", f'<span class="ip">{e(c["ip"])}</span> errou a rota dos agentes {c["n"]} vez(es) em 24 h. '
                                    f'<a href="{e(url("/bloqueios", ip=c["ip"], motivo="sinais errados na rota dos agentes"))}">Bloquear</a>'))
    for bl in s.bloqueios(agora):
        if bl["expira"] and 0 < bl["expira"] - agora < 86400:
            itens.append(("ok", f'Bloqueio de <span class="ip">{e(bl["ip"])}</span> vence em '
                                f'{e(time.strftime("%d/%m %H:%M", hora.local(bl["expira"])))}.'))
    if not u["totp_segredo_cifrado"]:
        itens.append(("aviso", 'A verificação em duas etapas está <strong>desligada</strong>. '
                               '<a href="/conta">Ligar em Minha conta</a> (obrigatória para entrar de fora da rede interna).'))
    ok_aud, msg_aud = auditoria.conferir(b)
    if not ok_aud:
        itens.append(("perigo", e(msg_aud)))
    if not itens:
        itens.append(("ok", "Tudo em ordem: proxy, certificados e sistemas funcionando; nenhum agente com problema e nenhum "
                            "robô sem bloqueio." if sd is not None else "Verificando a saúde do sistema..."))
    ic = {"perigo": "alerta", "aviso": "alerta", "ok": "ok"}
    atencao = '<ul class="lista-atencao">' + "".join(
        f'<li class="t-{t}">{icone(ic[t])}<p>{txt}</p></li>' for t, txt in itens[:12]) + "</ul>"

    alt = s.alteracoes(8)
    linhas = [f'<tr><td>{e(a["quando"][:16])}</td><td>{_quem_selo(a["quem"])}</td>'
              f'<td>{e(ACAO_ROTULO.get(a["acao"], a["acao"]))}</td><td class="mono">{e(a["ip"])}</td></tr>' for a in alt]
    ult = b.todos("SELECT ip, quando, ok, motivo FROM tentativas_login ORDER BY quando DESC LIMIT 6")
    # lista compacta: uma linha por acesso (data, IP, resultado)
    tent = "".join(
        f'<li><span class="data">{e(time.strftime("%d/%m %H:%M", hora.local(r["quando"])))}</span>'
        f'<span class="mono">{e(r["ip"])}</span>{selo("entrou", "ok") if r["ok"] else selo("recusado", "perigo")}'
        f'{"" if r["ok"] else "<span class=motivo>" + e(r["motivo"] or "") + "</span>"}</li>' for r in ult)
    tent = f'<ul class="lista-compacta">{tent}</ul>' if tent else '<p class="miudo">Nenhum acesso ainda.</p>'
    consulta = ('<form method="get" action="/consultar" class="filtro">'
                + campo("ip", "Consultar um IP", extra='required placeholder="ex.: 200.10.20.30"')
                + f'<button type="submit">{icone("busca")}Consultar</button></form>')
    implantacao = ""
    if implantar.sem_sistema(h):   # instalação nova: ainda não protege nenhum sistema
        det = implantar.detectados(h)
        achou = "".join(f'<li><strong>{e(d["nome"])}</strong> em <span class="mono">{e(d.get("pasta"))}</span>: '
                        + ("pronto para ficar atrás da proxy" if d.get("pronto") == "1" else "precisa de ajuste (veja como)")
                        + (f'; backup da configuração em <span class="mono">{e(d.get("backup"))}</span>' if d.get("backup") else "")
                        + "</li>" for d in det)
        implantacao = cartao("Nenhum sistema configurado ainda",
                             '<p>A proxy está instalada, mas ainda não protege nenhum sistema: o que roda neste servidor '
                             'segue exatamente como estava. Nada foi alterado.</p>'
                             + (f"<p>Encontrado neste servidor:</p><ul>{achou}</ul>" if det else "")
                             + '<p><a class="botao azul" href="/implantar">Configurar o primeiro sistema</a></p>', classe="destaque")
    corpo = (_nao_instalado(h) + implantacao + f'<div class="numeros">{nums}</div>'
             + '<div class="grade-2"><div>'
             + cartao("Precisa de atenção", atencao)
             + cartao("Últimas alterações", tabela(["Quando", "Quem", "O quê", "IP / unidade"], linhas, "Nenhuma alteração registrada."),
                      acoes='<a class="botao discreto" href="/registros">Ver todos</a>')
             + '</div><div>'
             + cartao("Consulta rápida", consulta, descricao="Bloqueado? Em qual zona? Acessa quais sistemas?")
             + _cartao_origem(h)
             + cartao("Acessos ao painel", tent,
                      acoes='<a class="botao discreto" href="/auditoria">Auditoria</a>')
             + '</div></div>')
    _pagina(h, "Visão geral", corpo, "/", subtitulo="Situação da proxy, dos agentes e dos bloqueios")


_ORIGEM_CACHE = {}


def _cartao_origem(h):
    """Visão geral: os países com mais acessos nas últimas 24 h (lido do log no máximo 1 vez por minuto)."""
    c = _ORIGEM_CACHE.get("v")
    if not c or hora.agora() - c[0] > 60:
        c = (hora.agora(), origem.resumo(h.painel.cfg.log_acesso, h.painel.paises, 24))
        _ORIGEM_CACHE["v"] = c
    res = c[1]
    if not res["total"]:
        return ""
    lis = "".join(f'<li><span>{e(p["nome"])} <span class="sub">{e(p["cc"])}</span></span>'
                  f'<progress value="{p["acessos"]}" max="{res["paises"][0]["acessos"]}"></progress>'
                  f'<strong>{p["acessos"]}</strong></li>' for p in res["paises"][:6])
    return cartao("De onde vêm os acessos (24 h)", f'<ul class="lista-barras">{lis}</ul>',
                  acoes='<a class="botao discreto" href="/origem">Ver tudo</a>')


# ======================================================================== origem dos acessos
PERIODOS = {"24h": (24, "24 horas"), "7d": (24 * 7, "7 dias"), "30d": (24 * 30, "30 dias")}


def origem_get(h):
    s = _srv(h)
    q = _q(h)
    per = q.get("periodo", "24h") if q.get("periodo") in PERIODOS else "24h"
    horas, rot = PERIODOS[per]
    res = origem.resumo(h.painel.cfg.log_acesso, h.painel.paises, horas)
    ab = abas([(k, v[1], url("/origem", periodo=k if k != "24h" else "")) for k, v in PERIODOS.items()], per)
    aviso = ""
    if not h.painel.paises.disponivel():
        aviso = (f'<div class="msg msg-aviso">{icone("alerta")}<p>A tabela de países ainda não foi baixada: ela roda sozinha '
                 f'todo dia (listas oficiais dos registros regionais). Até lá, o país aparece como "Desconhecido".</p></div>')
    geo = sum(p["geo"] for p in res["paises"])
    nums = ('<div class="numeros">'
            + numero(res["total"], "Acessos", rot, "", "", "registro")
            + numero(len([p for p in res["paises"] if p["cc"] not in ("--", "LO")]), "Países", "de origem", "", "", "rede")
            + numero(len(res["ips"]), "IPs diferentes", "", "", "", "busca")
            + numero(geo, "Barrados por país", "bloqueio por país", "t-perigo" if geo else "", "/config/recursos", "bloqueio")
            + "</div>")
    maior = res["paises"][0]["acessos"] if res["paises"] else 1
    lp = [f'<tr><td><strong>{e(p["nome"])}</strong><span class="sub">{e(p["cc"])}</span></td>'
          f'<td><div class="barra-num"><progress value="{p["acessos"]}" max="{maior}"></progress><span>{p["acessos"]}</span></div></td>'
          f'<td>{p["ips"]}</td><td>{selo(str(p["geo"]), "perigo") if p["geo"] else "0"}</td>'
          f'<td>{selo(str(p["lista"]), "aviso") if p["lista"] else "0"}</td></tr>' for p in res["paises"][:40]]
    bloq = [b["ip"] for b in s.bloqueios(cliente="")]
    li = []
    for i in res["ips"][:30]:
        if i["interna"]:
            st = selo("rede interna", "ok")
        elif i["zona"]:
            st = selo("exceção", "info")
        elif any(servidor.contem(r, i["ip"]) for r in bloq):
            st = selo("bloqueado", "neutro")
        else:
            st = (f'<a class="botao perigo-leve" href="{e(url("/bloqueios", ip=i["ip"], motivo="muitos acessos de " + origem.nome_pais(i["cc"])))}">'
                  f'Bloquear</a>')
        li.append(f'<tr><td class="mono">{e(i["ip"])}</td><td>{e(origem.nome_pais(i["cc"]))}<span class="sub">{e(i["cc"])}</span></td>'
                  f'<td>{i["acessos"]}{"<span class=sub>" + str(i["negados"]) + " negado(s)</span>" if i["negados"] else ""}</td>'
                  f'<td class="mono">{e(i["host"])}</td>'
                  f'<td class="data">{e(time.strftime("%d/%m %H:%M", hora.local(i["ultimo"])))}</td><td class="acoes">{st}</td></tr>')
    lh = [f'<tr><td class="mono">{e(x["host"])}</td><td>{x["acessos"]}</td><td>{x["negados"]}</td></tr>' for x in res["hosts"][:15]]
    corpo = (aviso + ab + nums
             + cartao("Países", tabela(["País", "Acessos", "IPs", "Barrados por país", "Bloqueados pela lista"], lp,
                                       "Nenhum acesso no período."),
                      descricao="O país vem da tabela local (listas oficiais), sem mandar o IP para fora.")
             + cartao("IPs com mais acessos", tabela(["IP", "País", "Acessos", "Host mais acessado", "Último", ""], li, "Nenhum acesso."))
             + cartao("Hosts mais acessados", tabela(["Host", "Acessos", "Negados"], lh, "Nenhum acesso.")))
    _pagina(h, "Origem dos acessos", _nao_instalado(h) + corpo, "/origem", subtitulo="De onde vêm os acessos e quem mais acessa")


# ======================================================================== consultar
def consultar(h):
    ip = _q(h).get("ip", "").strip()[:60]
    corpo = cartao("", '<form method="get" action="/consultar" class="filtro">'
                       + campo("ip", "Endereço IP", valor=ip, extra='required autofocus placeholder="ex.: 200.10.20.30"')
                       + f'<button type="submit">{icone("busca")}Consultar</button></form>'
                       f'<p class="miudo">Mostra se o IP está bloqueado, em qual zona (exceção) está, se é da rede interna '
                       f'e quais sistemas ele consegue acessar.</p>')
    erro = ""
    if ip:
        try:
            r = _srv(h).consultar(ip)
        except ValueError:
            erro = f"'{ip}' não é um endereço IP válido (consulte um IP, sem /faixa)."
        else:
            cs = h.sessao["csrf"]
            sel = []
            sel.append(selo(f'Bloqueado em todos ({r["bloqueio"]["ip"]})', "perigo") if r["bloqueio"] else
                       selo("Não bloqueado" + (" na lista geral" if r["bloqueio_clientes"] else ""), "ok"))
            for c, b in sorted(r["bloqueio_clientes"].items()):
                sel.append(selo(f'Bloqueado no cliente {c} ({b["ip"]})', "perigo"))
            cc = h.painel.paises.pais(r["ip"])
            if cc not in ("--", "LO"):
                sel.append(selo(f"{origem.nome_pais(cc)} ({cc})", "neutro"))
            geo = _paises_permitidos(_srv(h))
            barrado_pais = bool(geo) and cc not in geo and cc not in ("LO",) and not r["interna"] and not r["zona"]
            if barrado_pais:
                sel.append(selo(f"Barrado pelo bloqueio por país (permitidos: {', '.join(sorted(geo))})", "perigo"))
            zc, zx = servidor.cliente_de(r["zona"])
            sel.append(selo(f'Zona {zx}' + (f' (cliente {zc})' if zc else ""), "info") if r["zona"] else selo("Sem zona", "neutro"))
            if r["interna"]:
                sel.append(selo(f'Rede interna ({r["interna"]})', "ok"))
            if r["falso_positivo"]:
                sel.append(selo("Falso positivo (o automático ignora)", "neutro"))
            acoes = []
            if r["bloqueio"]:
                bl = r["bloqueio"]
                acoes.append(form("/bloqueios/desbloquear", cs, oculto("ip", bl["ip"]), "Desbloquear", "",
                                  f'Desbloquear {bl["ip"]}?', "azul"))
                if bl["automatico"]:
                    acoes.append(form("/bloqueios/desbloquear", cs, oculto("ip", bl["ip"]) + oculto("falso_positivo", "1"),
                                      "Foi engano", "", f'Desbloquear {bl["ip"]} e marcar como falso positivo?', "azul-leve"))
            else:
                acoes.append(f'<a class="botao perigo" href="{e(url("/bloqueios", ip=r["ip"]))}">{icone("bloqueio")}Bloquear</a>')
            for c, b in sorted(r["bloqueio_clientes"].items()):
                acoes.append(form("/bloqueios/desbloquear", cs, oculto("ip", b["ip"]) + oculto("cliente", c), f"Desbloquear no cliente {c}",
                                  "", f'Desbloquear {b["ip"]} no cliente {c}?', "azul"))
            if not r["zona"]:
                acoes.append(f'<a class="botao azul-leve" href="{e(url("/excecoes", ip=r["ip"]))}">{icone("escudo")}Liberar numa zona</a>')
            linhas = [f'<tr><td><strong>{e(a["sistema"])}</strong><span class="sub">{e(a["dominio"])}'
                      f'{"" if a["porta"] == 443 else ":" + str(a["porta"])}</span></td><td>{_cli_selo(a["cliente"], "Sem cliente")}</td>'
                      f'<td>{selo("Negado", "perigo") if barrado_pais else selo("Permitido", "ok") if a["ok"] else selo("Negado", "perigo")}</td>'
                      f'<td>{"bloqueio por país" if barrado_pais else e(a["por"])}</td></tr>'
                      for a in r["acessos"]]
            det = ""
            info = origem.ipinfo(r["ip"], h.painel.cfg.ipinfo_token)
            if info:
                lugar = ", ".join(x for x in (info["cidade"], info["regiao"], info["pais"]) if x)
                det += f'<p class="miudo">{e(lugar)}{" · " + e(info["provedor"]) if info["provedor"] else ""} <span class="sub">(ipinfo.io)</span></p>'
            if r["bloqueio"]:
                bl = r["bloqueio"]
                det += (f'<p class="miudo">Bloqueado em {e(bl["quando"] or "-")} por {e(bl["quem"] or "-")}: '
                       f'{e(bl["motivo"] or "sem motivo")}</p>')
            corpo += cartao("Resultado",
                            f'<div class="resultado-ip"><span class="ip">{e(r["ip"])}</span><div class="selos">{"".join(sel)}</div></div>'
                            f'{det}<div class="acoes-linha">{"".join(acoes)}</div><hr>'
                            + tabela(["Sistema", "Cliente", "Acesso", "Por quê"], linhas, "Nenhum sistema configurado."))
    _pagina(h, "Consultar IP", corpo, "/consultar", erro=erro, subtitulo="Descubra o que a proxy faz com um endereço")


# ======================================================================== exceções
def excecoes(h):
    s, cs = _srv(h), h.sessao["csrf"]
    q = _q(h)
    zonas = s.zonas()
    nomes = s.nomes_zonas()
    lista = "".join(f'<option value="{e(servidor.cliente_de(n)[1])}">' for n in nomes)
    nova = form("/excecoes/liberar", cs,
                '<div class="linha-form">'
                + campo("ip", "IP ou faixa", valor=q.get("ip", ""), extra="required maxlength=49 placeholder=\"200.10.20.30 ou 200.10.20.0/24\"")
                + _campo_cliente(s, "Cliente", q.get("cliente", ""), ajuda="A zona fica só para os sistemas desse cliente.")
                + campo("zona", "Zona", valor=q.get("zona", ""), extra="required maxlength=31 list=zonas-existentes placeholder=\"UBS_CENTRO\" autocapitalize=characters",
                        ajuda="Letras, números e _. Use uma existente ou crie outra.")
                + campo("comentario", "Comentário", extra="maxlength=120 placeholder=\"ex.: UBS Centro, link da operadora X\"")
                + f'</div><datalist id="zonas-existentes">{lista}</datalist>',
                "Liberar na zona")
    linhas = []
    for z in sorted(zonas, key=lambda z: (z["cliente"], z["curta"], z["ip"])):
        linhas.append(f'<tr><td>{selo(z["curta"], "info")}</td><td>{_cli_selo(z["cliente"], "Sem cliente")}</td>'
                      f'<td class="mono">{e(z["ip"])}</td><td class="data">{e(z["quando"] or "-")}</td><td>{_quem_selo(z["quem"])}</td>'
                      f'<td>{e(z["motivo"] or "-")}</td><td class="acoes">'
                      + form("/excecoes/remover", cs, oculto("ip", z["ip"]), "Remover", "", f'Remover {z["ip"]} da zona {z["curta"]}? '
                             'Ele deixa de acessar os sistemas que exigem essa zona.', "perigo-leve") + "</td></tr>")
    blocos = tabela(["Zona", "Cliente", "IP / faixa", "Desde", "Por", "Comentário", ""], linhas, "Nenhuma exceção cadastrada.")
    din = s.dinamicas()
    ldin = [f'<tr><td>{_nome_unidade(d["zona"])}</td><td class="mono">{e(d["ip"])}</td></tr>' for d in din]
    interna = [f'<tr><td class="mono">{e(r)}</td><td>{_cli_selo("", "Todos os sistemas")}</td></tr>' for r in s.rede_interna()]
    for c in s.clientes():
        interna += [f'<tr><td class="mono">{e(r)}</td><td>{_cli_selo(c["codigo"])}</td></tr>' for r in c["ips"]]
    sist = ", ".join(f'{x["nome"]} ({x["zonas"]})' for x in s.sistemas()) or "nenhum"
    corpo = (_nao_instalado(h)
             + cartao("Nova exceção", nova, descricao="Coloca um IP (ou faixa) numa zona. Os sistemas que aceitam essa zona "
                                                      f"passam a responder para ele. Sistemas e zonas aceitas: {e(sist)}.")
             + cartao("Exceções cadastradas", blocos)
             + '<div class="grade">'
             + cartao("Zonas dos agentes", tabela(["Unidade", "IP atual"], ldin, "Nenhum agente conectado agora."),
                      descricao="Mantidas sozinhas pelos agentes das UBS. Para mudar, use a tela Agentes.")
             + cartao("Rede interna e gestão", tabela(["Faixa", "Vale para"], interna, "Nenhuma faixa configurada."),
                      descricao='A rede interna geral (vale para todos os sistemas; edite em <a href="/config/rede">Rede e acesso</a>) '
                                'e a de cada cliente (só os sistemas dele; veja em <a href="/clientes">Clientes</a>).')
             + '</div>')
    _pagina(h, "Exceções", corpo, "/excecoes", subtitulo="IPs liberados por zona (UBS, secretarias, parceiros)")


def excecoes_liberar(h):
    r = _executar(h, "liberar", h.f, h.f.get("ip", ""))
    cli = h.f.get("cliente", "").strip().upper()
    _resultado(h, r, "/excecoes", f'{_ip_f(h)} liberado na zona {h.f.get("zona", "").strip().upper()}'
                                  f'{" do cliente " + cli if cli else ""}. O nginx já foi recarregado.')


def excecoes_remover(h):
    r = _executar(h, "remover-zona", h.f, h.f.get("ip", ""))
    _resultado(h, r, "/excecoes", f"{_ip_f(h)} saiu da zona (um bloqueio do mesmo IP, se houver, continua). O nginx já foi recarregado.")


# ======================================================================== bloqueios
def bloqueios(h, confirmar=None):
    s, cs, q = _srv(h), h.sessao["csrf"], _q(h)
    agora = hora.agora()
    filtro = q.get("filtro", "")
    todos = s.bloqueios(agora)
    vis = [b for b in todos if not filtro or (filtro == "auto") == b["automatico"]]
    pre = confirmar or {}
    validades = [(k, v) for k, v in executor.VALIDADES.items()]
    novo = form("/bloqueios/bloquear", cs,
                '<div class="linha-form">'
                + campo("ip", "IP ou faixa", valor=pre.get("ip", q.get("ip", "")), extra="required maxlength=49 placeholder=\"ex.: 45.155.205.0/24\"")
                + campo("motivo", "Motivo", valor=pre.get("motivo", q.get("motivo", "")), extra="maxlength=120 placeholder=\"ex.: varredura no /reset\"")
                + escolha("validade", "Validade", validades, pre.get("validade", q.get("validade", "")))
                + _campo_cliente(s, "Vale para", pre.get("cliente", q.get("cliente", "")), "Todos os sistemas (lista geral)",
                                 "Robôs e ameaças: lista geral. Só um cliente: lista dele.")
                + "</div>", "Bloquear", botao_classe="perigo")
    aviso_conf = ""
    if confirmar:
        itens = "".join(f"<li>{e(i)}</li>" for i in confirmar["itens"]) or f"<li>{e(confirmar['saida'])}</li>"
        aviso_conf = cartao("Confirme o bloqueio",
                            f'<div class="msg msg-aviso">{icone("alerta")}<p><strong>{e(confirmar["ip"])}</strong> atinge endereços '
                            f'que hoje têm acesso liberado:</p></div><ul>{itens}</ul>'
                            '<p class="miudo">Bloquear mesmo assim corta o acesso deles a todos os sistemas.</p>'
                            + form("/bloqueios/bloquear", cs, oculto("ip", confirmar["ip"]) + oculto("motivo", confirmar["motivo"])
                                   + oculto("validade", confirmar["validade"]) + oculto("cliente", confirmar.get("cliente", ""))
                                   + oculto("confirmar", "1"),
                                   "Bloquear mesmo assim", botao_classe="perigo")
                            + ' <a class="botao secundario" href="/bloqueios">Cancelar</a>', classe="destaque")
    linhas = []
    for b in vis:
        acoes = form("/bloqueios/desbloquear", cs, oculto("ip", b["ip"]) + oculto("cliente", b["cliente"]), "Desbloquear", "",
                     f'Desbloquear {b["ip"]}? Ele volta a acessar como antes.', "azul")
        if not b["cliente"]:   # o bloqueio automático só usa a lista geral
            acoes += form("/bloqueios/desbloquear", cs, oculto("ip", b["ip"]) + oculto("falso_positivo", "1"), "Foi engano", "",
                          f'Desbloquear {b["ip"]} e marcar como falso positivo? O bloqueio automático não vai pegá-lo de novo.',
                          "azul-leve")
        linhas.append(f'<tr><td class="mono">{e(b["ip"])}</td>'
                      f'<td><div class="selos-col">{selo("Automático", "aviso") if b["automatico"] else selo("Manual", "neutro")}'
                      f'{_cli_selo(b["cliente"], "Todos os sistemas")}</div></td>'
                      f'<td class="data">{_quando(b)}<span class="sub">{"" if b["automatico"] else _quem_curto(b["quem"])}</span></td>'
                      f'<td>{_validade(b, agora)}</td><td class="texto">{e(b["motivo"] or "-")}</td>'
                      f'<td class="acoes"><div class="acoes-linha">{acoes}</div></td></tr>')
    n_auto = sum(1 for b in todos if b["automatico"])
    ab = abas([("", f"Todos ({len(todos)})", "/bloqueios"), ("auto", f"Automáticos ({n_auto})", "/bloqueios?filtro=auto"),
               ("manual", f"Manuais ({len(todos) - n_auto})", "/bloqueios?filtro=manual")], filtro)
    fps = s.falsos_positivos()
    lfp = [f'<tr><td class="mono">{e(f["ip"])}</td><td>{e(f["quando"] or "-")}</td><td>{_quem_selo(f["quem"])}</td>'
           f'<td class="texto">{e(f["motivo"] or "-")}</td><td class="acoes">'
           + form("/bloqueios/falso-positivo-remover", cs, oculto("ip", f["ip"]), "Tirar da lista", "",
                  f'Tirar {f["ip"]} da lista de falsos positivos? O bloqueio automático volta a valer para ele.', "perigo-leve")
           + "</td></tr>" for f in fps]
    sus = [c for c in s.suspeitos(24, agora) if not c["bloqueado"]][:10]
    lsus = [f'<tr><td class="mono">{e(c["ip"])}</td><td>{c["n"]}</td><td>{e(time.strftime("%d/%m %H:%M", hora.local(c["ultimo"])))}</td>'
            f'<td class="acoes">'
            + form("/bloqueios/bloquear", cs, oculto("ip", c["ip"]) + oculto("motivo", f'{c["n"]} sinais errados na rota dos agentes')
                   + oculto("validade", "24h"), "Bloquear 24 h", "", f'Bloquear {c["ip"]} por 24 horas?', "perigo")
            + "</td></tr>" for c in sus]
    corpo = (_nao_instalado(h) + aviso_conf
             + cartao("Bloquear um IP", novo, descricao="O bloqueio vence a zona e a rede interna. A ferramenta recusa sozinha "
                                                       "o seu próprio IP, o servidor e os sistemas protegidos.")
             + cartao("Bloqueados", ab + tabela(["IP / faixa", "Origem e alcance", "Desde", "Validade", "Motivo", ""], linhas,
                                                "Nenhum bloqueio" + (" neste filtro." if filtro else ".")),
                      descricao="Bloqueio automático errado? Use <strong>Foi engano</strong>: desbloqueia e o automático não pega mais esse IP.")
             + cartao("Suspeitos sem bloqueio (24 h)", tabela(["IP", "Sinais errados", "Último", ""], lsus, "Nenhum suspeito solto."),
                      descricao="IPs que erraram a rota dos agentes e ainda não foram bloqueados.")
             + cartao("Falsos positivos", tabela(["IP", "Desde", "Por", "Era", ""], lfp, "Lista vazia."),
                      descricao="O bloqueio automático nunca pega estes IPs (o manual continua valendo).")
             )
    _pagina(h, "Bloqueios", corpo, "/bloqueios", subtitulo="Manuais e automáticos, com validade e reversão",
            cod=409 if confirmar else 200)


def bloqueios_bloquear(h):
    r = _executar(h, "bloquear", h.f, h.f.get("ip", ""))
    if r is not None and r.pede_confirmacao:
        ip = h.f.get("ip", "").strip()
        try:
            ip = executor.montar("remover", {"ip": ip})[1]
        except executor.ErroAcao:
            pass
        return bloqueios(h, {"ip": ip, "motivo": h.f.get("motivo", ""), "validade": h.f.get("validade", ""),
                             "cliente": h.f.get("cliente", ""), "itens": r.itens, "saida": r.mensagem()})
    v = executor.VALIDADES.get(h.f.get("validade", ""), "")
    cli = h.f.get("cliente", "").strip().upper()
    _resultado(h, r, "/bloqueios", f"{_ip_f(h)} bloqueado ({v}{', só no cliente ' + cli if cli else ', em todos os sistemas'}). "
                                   "O nginx já foi recarregado.")


def bloqueios_desbloquear(h):
    r = _executar(h, "desbloquear", h.f, h.f.get("ip", ""))
    fp = " e marcado como falso positivo: o bloqueio automático não vai pegá-lo de novo" if h.f.get("falso_positivo") == "1" else ""
    cli = h.f.get("cliente", "").strip().upper()
    _resultado(h, r, "/bloqueios", f"{_ip_f(h)} desbloqueado{' no cliente ' + cli if cli else ''}{fp}.")


def bloqueios_fp_remover(h):
    r = _executar(h, "falso-positivo-remover", h.f, h.f.get("ip", ""))
    _resultado(h, r, "/bloqueios", f"{_ip_f(h)} saiu da lista de falsos positivos; o bloqueio automático volta a valer para ele.")


# ======================================================================== agentes
def _paises_permitidos(s):
    """Países permitidos se o bloqueio por país estiver LIGADO (comum.conf inclui a lista); senão, vazio."""
    if not re.search(r"geo \$ar_pais_ok \{\s*default 0;", _texto_arq(os.path.join(s.conf, "comum.conf"))):
        return set()
    m = re.search(r"(?m)^# Pa[íi]ses permitidos: ([A-Z, ]+) \(", _texto_arq(os.path.join(s.l, "paises-permitidos.conf")))
    return {x.strip() for x in m.group(1).split(",") if x.strip()} if m else set()


def _versao(s):
    m = re.search(r"(?m)^VERSAO=([0-9.]+)", _texto_arq(os.path.join(s.conf, "versao.env")))
    return m.group(1) if m else "<versão>"


def _ouvinte_ligado(s):
    return "zone=ar_sinal" in _texto_arq(os.path.join(s.conf, "comum.conf"))


def _texto_arq(arq):
    try:
        with open(arq, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def _endereco_agentes(s, unidade=""):
    """Endereço que o agente usa: um host do MESMO cliente da unidade (ou sem cliente), com a porta."""
    cli = servidor.cliente_de(unidade)[0] if unidade else ""
    cand = [x for x in s.sistemas() if x["dominio"] != "-"]
    alvo = next((x for x in cand if x["cliente"] == cli), None) or next((x for x in cand if not x["cliente"]), None)
    dom = (alvo["dominio"] + ("" if alvo["porta"] == 443 else f':{alvo["porta"]}')) if alvo else "<domínio-da-proxy>"
    try:
        with open(os.path.join(s.conf, "redes-confiaveis.env"), encoding="utf-8") as f:
            env = f.read()
    except OSError:
        env = ""
    if re.search(r"(?m)^FIREWALL_PROXY_RESTRITA=1\s*$", env):
        m = re.search(r"(?m)^PORTA_AGENTES=([0-9]{2,5})\s*$", env)
        dom = dom.split(":")[0] + ":" + (m.group(1) if m else "8443")
    return "https://" + dom


def agentes(h, criado=None):
    s, cs = _srv(h), h.sessao["csrf"]
    ags = s.agentes()
    cont = {}
    for a in ags:
        cont[a["situacao"]] = cont.get(a["situacao"], 0) + 1
    topo = ""
    if criado:
        un, tok = criado
        srv = _endereco_agentes(s, un)
        topo = cartao(f"Agente criado: {un}",
                      f'<div class="token"><p><strong>Guarde o token agora.</strong> Ele só aparece esta vez; se perder, '
                      f'revogue e crie outro.</p>{copiavel(tok, "tok")}</div>'
                      f'<p><strong>Instalar na máquina da UBS</strong> (instaladores na página de versões do projeto):</p>'
                      f'<p class="miudo">Windows</p>'
                      + copiavel(f"sentinela-lite-agente_setup_v{_versao(s)}_Windows.exe /VERYSILENT /SERVIDOR={srv} /UNIDADE={un} /TOKEN={tok}", "cmd-win")
                      + '<p class="miudo">Linux</p>'
                      + copiavel(f"sudo ./instalar-agente.sh {srv} {un} {tok}", "cmd-lin")
                      + f'<p class="miudo">Para um host aceitar a unidade: em <a href="/config/hosts">Hosts</a>, edite o host e, em '
                        f'<strong>Quem acessa</strong>, escolha "todas as zonas" (ou inclua <code>{e(servidor.cliente_de(un)[1])}</code>).</p>'
                        + ('' if _ouvinte_ligado(s) else
                           '<div class="msg msg-aviso"><p><strong>Os agentes estão desligados neste servidor.</strong> O token foi '
                           'criado, mas o agente só funciona com "Agentes das UBS ligados" em <a href="/config/recursos">Recursos</a>.</p></div>'),
                      classe="destaque")
    nums = "".join(numero(cont.get(k, 0), k, "", "t-" + SIT_TIPO[k] if cont.get(k) else "", "",
                          {"Conectado": "ok", "Atrasado": "relogio", "Problema": "alerta"}.get(k, "agente"))
                   for k in ("Conectado", "Atrasado", "Problema", "Sem sinal", "Nunca conectou") if k in cont or k in ("Conectado", "Problema"))
    novo = form("/agentes/novo", cs, '<div class="linha-form">'
                + _campo_cliente(s, "Cliente", ajuda="A unidade entra só nos sistemas desse cliente.")
                + campo("unidade", "Nome da unidade", extra="required maxlength=31 placeholder=\"UBS_CENTRO\" autocapitalize=characters",
                        ajuda="Letras maiúsculas, números e _; vira a zona dessa UBS.") + "</div>", "Criar agente e gerar token")
    linhas = []
    for a in ags:
        maq = (f'<span class="nowrap">{e(a["maquina"])}</span><span class="sub mono">{e(a["maquina_id"])}</span>'
               if a["maquina"] or a["maquina_id"] else "-")
        sinal = (f'{e(time.strftime("%d/%m %H:%M", hora.local(a["ultimo"])))}<span class="sub">{e(a["ha"])}</span>'
                 if a["ultimo"] else '<span class="miudo">nunca</span>')
        prob = f'<span class="sub">{e(a["problema"])}</span>' if a["problema"] else ""
        acoes = ((form("/agentes/desvincular", cs, oculto("unidade", a["unidade"]), "Trocar de PC", "",
                       f'Desvincular {a["unidade"]} da máquina atual? O próximo sinal válido vincula o computador novo.', "discreto")
                  if a["maquina"] or a["maquina_id"] else "")
                 + form("/agentes/revogar", cs, oculto("unidade", a["unidade"]), "Revogar", "",
                        f'Revogar o agente {a["unidade"]}? O token deixa de valer e o IP da unidade sai da lista na hora.', "perigo-leve"))
        cu, xu = servidor.cliente_de(a["unidade"])
        ip = (f'<span class="mono">{e(a["ip"])}</span>' + (f' <span class="miudo">· agente {e(a["versao"])}</span>' if a["versao"] else "")
              if a["ip"] else '<span class="miudo">sem IP liberado</span>')
        criado = f'<span class="sub">criado em {e(a["criado_em"][:10])}</span>' if a["criado_em"] else ""
        linhas.append(f'<tr><td><div class="titulo-cel"><strong>{e(xu)}</strong>{_cli_selo(cu, "Sem cliente") if cu else ""}</div>{criado}</td>'
                      f'<td>{selo(a["situacao"], SIT_TIPO.get(a["situacao"], "neutro"))}{prob}</td>'
                      f'<td>{sinal}<div class="linha-sub">{ip}</div></td>'
                      f'<td>{maq}</td>'
                      f'<td class="acoes"><div class="acoes-linha">{acoes}</div></td></tr>')
    leg = ('<div class="legenda">'
           f'<div>{selo("Conectado", "ok")} sinal nos últimos 10 min</div>'
           f'<div>{selo("Atrasado", "aviso")} sem sinal recente; o IP continua liberado até {s.expira // 60} min</div>'
           f'<div>{selo("Sem sinal", "neutro")} o IP já saiu da zona</div>'
           f'<div>{selo("Nunca conectou", "info")} token criado, agente não instalado</div>'
           f'<div>{selo("Problema", "perigo")} recusa recente: token errado, outra máquina, relógio</div></div>')
    corpo = (_nao_instalado(h) + topo + f'<div class="numeros">{nums}</div>'
             + cartao("Agentes das unidades", tabela(["Unidade", "Situação", "Último sinal e IP", "Máquina", ""],
                                                    linhas, "Nenhum agente cadastrado."),
                      acoes='<a class="botao discreto" href="/agentes">Atualizar</a>')
             + '<div class="grade">'
             + cartao("Novo agente", novo, descricao="Gera o token da unidade. O agente instalado na UBS manda o IP público "
                                                     "dela a cada 5 min, e a proxy libera esse IP na zona da unidade.")
             + cartao("Como ler a situação", leg)
             + '</div>')
    _pagina(h, "Agentes", corpo, "/agentes", subtitulo="Computadores das UBS que mantêm o IP da unidade liberado")


def agentes_novo(h):
    r = _executar(h, "agente-novo", h.f, h.f.get("unidade", ""))
    if r is not None and r.ok and r.token:
        un = r.unidade or h.f.get("unidade", "").strip().upper()
        return agentes(h, (un, r.token))
    _resultado(h, r, "/agentes")


def agentes_revogar(h):
    _resultado(h, _executar(h, "agente-revogar", h.f, h.f.get("unidade", "")), "/agentes")


def agentes_desvincular(h):
    _resultado(h, _executar(h, "agente-desvincular", h.f, h.f.get("unidade", "")), "/agentes")


# ======================================================================== registros
def registros(h):
    s, q = _srv(h), _q(h)
    aba = q.get("aba", "alteracoes")
    ab = abas([("alteracoes", "Alterações nas listas", "/registros"), ("eventos", "Eventos dos agentes", "/registros?aba=eventos")], aba)
    bloq = [b["ip"] for b in s.bloqueios(cliente="")]
    if aba == "eventos":
        cat = q.get("cat", "") if q.get("cat", "") in servidor.CATEGORIAS else ""
        ip = re.sub(r"[^0-9A-Fa-f:.]", "", q.get("ip", ""))[:45]
        un = re.sub(r"[^A-Z0-9_]", "", q.get("unidade", "").upper())[:31]
        todos_ev = s.eventos(5000, cat, ip, un)
        pag, _ = pagina_de(q, len(todos_ev))
        evs = todos_ev[(pag - 1) * POR_PAGINA:pag * POR_PAGINA]
        filtro = ('<form method="get" action="/registros" class="filtro">' + oculto("aba", "eventos")
                  + escolha("cat", "Categoria", [("", "todas")] + [(c, c) for c in servidor.CATEGORIAS], cat)
                  + campo("ip", "IP contém", valor=ip) + campo("unidade", "Unidade", valor=un)
                  + '<button type="submit" class="secundario">Filtrar</button></form>')
        linhas = []
        for v in evs:
            acao = ""
            if v["cat"] in servidor.SUSPEITAS and v["ip"] not in ("", "?") and not any(servidor.contem(r, v["ip"]) for r in bloq):
                acao = (f'<a class="botao perigo" href="{e(url("/bloqueios", ip=v["ip"], motivo="sinais errados na rota dos agentes"))}">'
                        f'Bloquear</a>')
            elif v["cat"] in servidor.SUSPEITAS:
                acao = selo("bloqueado", "neutro") if v["ip"] not in ("", "?") else ""
            rep = f' <span class="sub">repetido {v["repeticoes"]} vez(es)</span>' if v["repeticoes"] else ""
            linhas.append(f'<tr><td class="data">{e(time.strftime("%d/%m/%Y %H:%M:%S", hora.local(v["quando"])))}</td>'
                          f'<td>{selo(v["cat"], CAT_TIPO.get(v["cat"], "neutro"))}</td><td class="mono">{e(v["ip"])}</td>'
                          f'<td>{e(v["unidade"] or "-")}</td><td class="det">{e(v["det"])}{rep}</td>'
                          f'<td class="acoes">{acao}</td></tr>')
        corpo = cartao("", ab + filtro + tabela(["Quando", "Categoria", "IP", "Unidade", "Detalhe", ""], linhas,
                                                "Nenhum evento com esses filtros.")
                       + paginacao("/registros", pag, len(todos_ev), aba="eventos", cat=cat, ip=ip, unidade=un))
        corpo += cartao("", '<p class="miudo">DESCONHECIDO, FALHA e REPETIDO são típicos de robô e contam para o bloqueio '
                            'automático. ALERTA, IP_DIVERGENTE e FORA_DA_JANELA vêm de um agente de verdade com problema '
                            '(token em outra máquina, relógio errado) e não bloqueiam sozinhos.</p>')
    else:
        todas_alt = s.alteracoes(5000)
        pag, _ = pagina_de(q, len(todas_alt))
        alts = todas_alt[(pag - 1) * POR_PAGINA:pag * POR_PAGINA]
        linhas = [f'<tr><td class="data">{e(a["quando"])}</td><td>{_quem_selo(a["quem"])}</td>'
                  f'<td>{e(ACAO_ROTULO.get(a["acao"], a["acao"]))}</td><td class="mono">{e(a["ip"])}</td>'
                  f'<td class="det">{e(a["motivo"])}</td></tr>' for a in alts]
        corpo = cartao("", ab + tabela(["Quando", "Quem", "O quê", "IP / unidade", "Detalhe"], linhas,
                                       "Nenhuma alteração registrada.")
                       + paginacao("/registros", pag, len(todas_alt)))
    _pagina(h, "Registros", _nao_instalado(h) + corpo, "/registros", subtitulo="Tudo o que mudou nas listas e tudo o que os agentes enviaram")


# ======================================================================== sistemas
def _zonas_selos(x):
    if x["zonas"] in ("", "livre"):
        return selo("Livre (qualquer IP não bloqueado)", "neutro")
    if x["zonas"] == "TODAS":
        return selo("Todas as zonas" + (f' do cliente {x["cliente"]}' if x["cliente"] else ""), "info")
    return '<div class="selos">' + "".join(selo(servidor.cliente_de(n)[1], "info") for n in x["zonas"].split(",")) + "</div>"


def sistemas(h):
    s = _srv(h)
    linhas = []
    for x in s.sistemas():
        porta = selo("443", "neutro") if x["porta"] == 443 else selo(str(x["porta"]), "aviso")
        linhas.append(f'<tr><td><strong>{e(x["nome"])}</strong></td><td>{_cli_selo(x["cliente"], "Sem cliente")}</td>'
                      f'<td class="mono">{e(x["dominio"])}</td><td>{porta}</td><td>{_zonas_selos(x)}</td>'
                      f'<td class="mono">{e(x["destino"])}</td></tr>')
    corpo = (_nao_instalado(h)
             + cartao("Sistemas atrás da proxy", tabela(["Sistema", "Cliente", "Domínio", "Porta", "Quem acessa (além da rede interna)",
                                                        "Destino interno"], linhas, "Nenhum sistema configurado."),
                      descricao='O que está valendo agora. Para cadastrar ou editar, use <a href="/config/hosts">Configuração → Hosts</a>.'))
    _pagina(h, "Sistemas", corpo, "/sistemas", subtitulo="O que a proxy protege, em que porta e quem pode acessar")


# ======================================================================== clientes
def clientes(h):
    s = _srv(h)
    cls = s.clientes()
    sist, zonas, ags, blq = s.sistemas(), s.zonas(), s.agentes(), s.bloqueios()
    cartoes = ""
    for c in cls:
        cod = c["codigo"]
        ss = [x for x in sist if x["cliente"] == cod]
        zz = [z for z in zonas if z["cliente"] == cod]
        aa = [a for a in ags if a["cliente"] == cod]
        bb = [b for b in blq if b["cliente"] == cod]
        con = sum(1 for a in aa if a["situacao"] == "Conectado")
        lis = "".join(f'<li><strong>{e(x["nome"])}</strong> <span class="mono">{e(x["dominio"])}'
                      f'{"" if x["porta"] == 443 else ":" + str(x["porta"])}</span></li>' for x in ss) or "<li>nenhum sistema</li>"
        ips = ", ".join(e(r) for r in c["ips"]) or "nenhuma (só a geral)"
        corpo = (f'<div class="numeros mini">'
                 + numero(len(ss), "Sistemas", "", "", url("/sistemas"), "sistema")
                 + numero(len({z["zona"] for z in zz}), "Zonas", f"{len(zz)} endereço(s)", "", url("/excecoes"), "escudo")
                 + numero(f"{con}/{len(aa)}", "Agentes conectados", "", "t-ok" if aa and con == len(aa) else ("t-aviso" if aa else ""),
                          url("/agentes"), "agente")
                 + numero(len(bb), "Bloqueios próprios", "além da lista geral", "t-perigo" if bb else "", url("/bloqueios"), "bloqueio")
                 + f'</div><p><strong>Rede interna do cliente:</strong> <span class="mono">{ips}</span></p>'
                   f'<ul class="lista-simples">{lis}</ul>')
        cartoes += cartao(f'{c["nome"]}', corpo, acoes=selo(cod, "info"))
    if not cls:
        cartoes = cartao("Nenhum cliente", '<p>Este servidor atende um só município ou empresa: a rede interna e os bloqueios valem para '
                                           'todos os sistemas.</p><p class="miudo">Para atender vários municípios isolados, cadastre cada '
                                           'um em <a href="/config/clientes/novo">Novo cliente</a> e escolha o cliente de cada host em '
                                           '<a href="/config/hosts">Hosts</a>.</p>')
    como = ('<ul class="lista-simples">'
            '<li><strong>Rede interna própria:</strong> a do cliente vale só nos sistemas dele; a geral (equipe do servidor) vale em todos.</li>'
            '<li><strong>Unidades próprias:</strong> zonas e agentes do cliente entram só nos sistemas dele, mesmo com TODAS as zonas.</li>'
            '<li><strong>Bloqueios:</strong> a lista geral (robôs, ameaças, bloqueio automático) vale sempre, para todos. '
            'Cada cliente pode ter a lista dele a mais.</li></ul>')
    from . import telas_config
    base = telas_config._base(h)
    cadastro = telas_config.clientes_lista(h, base, h.sessao["csrf"]) if base is not None else ""
    corpo = _nao_instalado(h) + cadastro + cartoes + cartao("Como funciona o isolamento", como)
    _pagina(h, "Clientes", corpo, "/clientes", subtitulo="Municípios ou empresas isolados no mesmo servidor")


# ======================================================================== diagnóstico
# ======================================================================== saúde do sistema
TITULO_ESTADO = {saude.OK: "Operando normalmente", saude.AVISO: "Atenção", saude.ERRO: "Fora do normal"}
CLASSE_ESTADO = {saude.OK: "s-ok", saude.AVISO: "s-aviso", saude.ERRO: "s-erro"}
ICONE_ESTADO = {saude.OK: "ok", saude.AVISO: "alerta", saude.ERRO: "alerta"}


def _todos_itens(h):
    sd, quando, falha = h.painel.saude.obter()
    painel = saude.itens_painel(_srv(h))
    return (None if sd is None else sd + painel), quando, falha


def faixa_saude(h):
    """Faixa no topo de todas as telas: verde (normal), amarela (atenção), vermelha (fora do normal)."""
    itens, quando, falha = _todos_itens(h)
    if itens is None:
        return (f'<a class="faixa-saude s-neutro" href="/saude">{icone("relogio")}'
                f'<span><strong>Verificando o sistema...</strong> o resultado aparece em instantes</span></a>')
    nivel, erros, avisos = saude.estado(itens, falha)
    ruins = sorted([x for x in itens if x[0] != saude.OK], key=lambda x: -x[0])
    if nivel == saude.OK:
        txt = f'<strong>Operando normalmente</strong> · verificado {e(saude.ha_quanto(quando))}'
    elif ruins:
        n, t = ruins[0]
        mais = f' <span class="faixa-mais">+{len(ruins) - 1}</span>' if len(ruins) > 1 else ""
        txt = f'<strong>{TITULO_ESTADO[n]}:</strong> {e(t)}{mais}'
    else:
        txt = f'<strong>Atenção:</strong> não foi possível verificar o sistema ({e(falha)})'
    destino = "/config/aplicar" if ruins and ("esperando confirmação" in ruins[0][1] or "voltou sozinha" in ruins[0][1]) else "/saude"
    return f'<a class="faixa-saude {CLASSE_ESTADO[nivel]}" href="{destino}">{icone(ICONE_ESTADO[nivel])}<span>{txt}</span></a>'


def _lista_saude(itens):
    grupos = {}
    for n, t in itens:
        grupos.setdefault(saude.area(t), []).append((n, t))
    ordem = [a for a, _ in saude.AREAS] + ["Outros"]
    blocos = []
    for a in sorted(grupos, key=lambda x: (-max(n for n, _ in grupos[x]), ordem.index(x))):
        pior = max(n for n, _ in grupos[a])
        lis = "".join(f'<li class="{CLASSE_ESTADO[n]}">{icone(ICONE_ESTADO[n])}<p>{e(t[:1].upper() + t[1:])}</p></li>'
                      for n, t in sorted(grupos[a], key=lambda x: -x[0]))
        blocos.append(f'<section class="grupo-saude {CLASSE_ESTADO[pior]}"><h3>{e(a)}</h3><ul class="lista-saude">{lis}</ul></section>')
    return f'<div class="grade-saude">{"".join(blocos)}</div>'


def saude_get(h, diag=None):
    cs = h.sessao["csrf"]
    itens, quando, falha = _todos_itens(h)
    if itens is None:
        topo = cartao("", f'<div class="estado-saude s-neutro">{icone("relogio")}<div><h2>Verificando o sistema...</h2>'
                          f'<p>A primeira verificação leva alguns segundos. Recarregue a página.</p></div></div>')
        lista = ""
    else:
        nivel, erros, avisos = saude.estado(itens, falha)
        partes = ([f"{erros} problema(s)"] if erros else []) + ([f"{avisos} aviso(s)"] if avisos else [])
        resumo = ("Proxy, certificados, sistemas e agentes funcionando." if nivel == saude.OK
                  else "Encontrado: " + ", ".join(partes) + ". Veja abaixo o que fazer.")
        quando_txt = time.strftime("%d/%m/%Y %H:%M:%S", hora.local(quando))
        falha_html = (f'<div class="msg msg-aviso">{icone("alerta")}<p>Não foi possível verificar pela ferramenta: {e(falha)}</p></div>'
                      if falha else "")
        topo = cartao("", f'<div class="estado-saude {CLASSE_ESTADO[nivel]}">{icone(ICONE_ESTADO[nivel])}<div>'
                          f'<h2>{TITULO_ESTADO[nivel]}</h2><p>{e(resumo)}</p>'
                          f'<p class="miudo">Verificado em {e(quando_txt)} · repete sozinho a cada minuto enquanto o painel está aberto</p>'
                          f'</div>{form("/saude", cs, "", "Verificar agora", "estado-acao", botao_classe="azul")}</div>{falha_html}')
        lista = _lista_saude(itens)
    res = ""
    if diag is not None:
        di = saude.ler(diag.saida)
        res = cartao("Resultado do diagnóstico completo",
                     (_lista_saude(di) if di else "")
                     + f'<details><summary>Saída completa</summary><pre class="saida">{e(diag.saida)}</pre></details>',
                     acoes=selo("sem erros" if diag.ok else "com problemas", "ok" if diag.ok else "perigo"))
    ex = h.painel.executor
    modo = "demonstração (arquivos de teste)" if ex.nome == "simulado" else f"ferramenta ({getattr(ex, 'caminho', '')})"
    info = ('<dl class="info">'
            f'<dt>Pasta das listas</dt><dd class="mono">{e(_srv(h).conf)}</dd>'
            f'<dt>Executor das ações</dt><dd>{e(modo)}</dd>'
            f'<dt>Listas encontradas</dt><dd>{selo("sim", "ok") if _srv(h).instalado() else selo("não", "perigo")}</dd></dl>')
    corpo = (topo + lista + res
             + '<div class="grade-2"><div>'
             + cartao("Diagnóstico completo", '<p class="miudo">Inclui o que precisa de internet (avisos de segurança do nginx.org) '
                                              'e espera mais pelos sistemas. Pode levar alguns minutos. Também roda sozinho todo dia.</p>'
                      + form("/diagnostico", cs, "", "Rodar diagnóstico completo"))
             + '</div><div>' + cartao("Este painel", info) + '</div></div>')
    _pagina(h, "Saúde do sistema", corpo, "/saude", subtitulo="Está tudo funcionando? O que fazer quando não está")


def saude_post(h):
    h.painel.saude.verificar()
    h.audit("verificar-saude", "ok")
    h.ir("/saude")


def diagnostico_post(h):
    r = _executar(h, "diagnostico", {})
    if r is None:
        return h.ir("/saude")
    h.painel.saude.verificar()   # aproveita: a faixa também fica atualizada
    saude_get(h, r)


ROTAS = {
    ("GET", "/"): (visao_geral, "ok"),
    ("GET", "/consultar"): (consultar, "ok"),
    ("GET", "/excecoes"): (excecoes, "ok"),
    ("POST", "/excecoes/liberar"): (excecoes_liberar, "ok"),
    ("POST", "/excecoes/remover"): (excecoes_remover, "ok"),
    ("GET", "/bloqueios"): (lambda h: bloqueios(h), "ok"),
    ("POST", "/bloqueios/bloquear"): (bloqueios_bloquear, "ok"),
    ("POST", "/bloqueios/desbloquear"): (bloqueios_desbloquear, "ok"),
    ("POST", "/bloqueios/falso-positivo-remover"): (bloqueios_fp_remover, "ok"),
    ("GET", "/agentes"): (lambda h: agentes(h), "ok"),
    ("POST", "/agentes/novo"): (agentes_novo, "ok"),
    ("POST", "/agentes/revogar"): (agentes_revogar, "ok"),
    ("POST", "/agentes/desvincular"): (agentes_desvincular, "ok"),
    ("GET", "/registros"): (registros, "ok"),
    ("GET", "/saude"): (lambda h: saude_get(h), "ok"),
    ("POST", "/saude"): (saude_post, "ok"),
    ("GET", "/sistemas"): (sistemas, "ok"),
    ("GET", "/clientes"): (clientes, "ok"),
    ("GET", "/origem"): (origem_get, "ok"),
    ("GET", "/diagnostico"): (lambda h: h.ir("/saude"), "ok"),   # endereço antigo
    ("POST", "/diagnostico"): (diagnostico_post, "ok"),
}
