"""Leitura do estado da proxy para o painel: zonas (exceções), bloqueios, falsos
positivos, agentes, sistemas e registros. SÓ LÊ os arquivos que a ferramenta
acesso-restrito e o ouvinte mantêm (mesmos formatos); toda alteração passa pelo
executor (executor.py), que chama a própria ferramenta.

Cada leitura tolera arquivo ausente ou ilegível (devolve vazio): o painel mostra o que
der e o diagnóstico aponta o resto."""
import ipaddress
import json
import os
import re
from collections import deque

from . import hora, listas

RX_UN = re.compile(r"^\s*([A-Z][A-Z0-9_]{1,30})\s+(?:[0-9a-f]{64}\b|-(?=\s|$))(?:.*#\s*criado em (.*?) por (.*))?")
INTERVALO = 300            # o agente confirma a cada 5 min
SUSPEITAS = ("DESCONHECIDO", "FALHA", "REPETIDO")
PROBLEMAS = ("ALERTA", "FALHA", "IP_DIVERGENTE", "FORA_DA_JANELA")
CATEGORIAS = ("AUTENTICADO", "TESTE", "DESCONHECIDO", "FALHA", "REPETIDO", "ALERTA", "IP_DIVERGENTE", "FORA_DA_JANELA")


PASTA_WINDOWS = os.path.join(os.environ.get("ProgramFiles", "C:\\Program Files"), "nginx-acesso-restrito")


def conf_dir_padrao():
    """Mesma regra da ferramenta: Linux lê o CONF_DIR do estado da instalação."""
    if os.name == "nt":
        return os.path.join(PASTA_WINDOWS, "conf", "acesso-restrito")
    est = os.path.join(os.environ.get("AR_BACKUPS", "/var/backups/acesso-restrito"), "estado.env")
    try:
        with open(est, encoding="utf-8") as f:
            for linha in f:
                if linha.startswith("CONF_DIR=") and linha.strip()[9:]:
                    return linha.strip()[9:]
    except OSError:
        pass
    return "/etc/nginx/acesso-restrito"


def _texto(arq):
    try:
        with open(arq, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def _json(arq):
    try:
        with open(arq, encoding="utf-8") as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def _cauda(arq, n):
    try:
        with open(arq, encoding="utf-8", errors="replace") as f:
            return list(deque(f, n))
    except OSError:
        return []


def cliente_de(nome):
    """Zona/unidade "C__X" -> ("C", "X"); sem cliente -> ("", nome)."""
    if "__" in (nome or ""):
        c, x = nome.split("__", 1)
        return c, x
    return "", nome or ""


def eh_automatico(quem):
    return (quem or "").strip().lower() in ("automático", "automatico")


def contem(rede, ip):
    try:
        return ipaddress.ip_address(ip) in ipaddress.ip_network(rede, strict=False)
    except ValueError:
        return False


def sobrepoe(a, b):
    try:
        x, y = ipaddress.ip_network(a, strict=False), ipaddress.ip_network(b, strict=False)
    except ValueError:
        return False
    return x.version == y.version and (x.subnet_of(y) or y.subnet_of(x))


def ha(s):
    s = int(max(0, s))
    if s < 60:
        return f"há {s} s"
    if s < 3600:
        return f"há {s // 60} min"
    if s < 172800:
        return f"há {s // 3600} h {s % 3600 // 60:02d} min"
    return f"há {s // 86400} dias"


class Servidor:
    def __init__(self, conf_dir, agente_expira=1800):
        self.conf = conf_dir
        self.l = os.path.join(conf_dir, "listas")
        self._expira_padrao = agente_expira
        self._expira_cache = (0.0, agente_expira)

    @property
    def expira(self):
        """Validade do IP do agente EM VIGOR (pode ser mudada pelo painel, em Recursos): lida do
        servidor, não do ambiente do serviço (mudar o ambiente reiniciaria o painel no meio da aplicação)."""
        quando, v = self._expira_cache
        if hora.agora() - quando < 60:
            return v
        base = os.path.dirname(os.path.dirname(self.conf))   # Windows: <pasta>/conf/acesso-restrito
        v = self._expira_padrao
        for arq in (os.path.join(self.conf, "instalacao.env"),                  # Linux (gravado pelo instalador)
                    os.path.join(base, "proxy", "painel.env"), os.path.join(base, "proxy", ".env"),   # Windows
                    os.path.join(self.conf, "painel.env"), os.path.join(self.conf, "sentinela.env")):  # demonstração
            m = re.search(r"(?m)^\s*AGENTE_EXPIRA\s*=\s*['\"]?([0-9]{2,6})", _texto(arq))
            if m:
                v = int(m.group(1))
                break
        self._expira_cache = (hora.agora(), v)
        return v

    def _l(self, nome):
        return os.path.join(self.l, nome)

    def instalado(self):
        return os.path.isfile(self._l("zonas.conf")) and os.path.isfile(self._l("bloqueados.conf"))

    # ---- listas --------------------------------------------------------------------
    def zonas(self):
        return [{"ip": i["ip"], "zona": i["valor"], "cliente": cliente_de(i["valor"])[0], "curta": cliente_de(i["valor"])[1],
                 "quando": i["quando"], "quem": i["quem"], "motivo": i["motivo"]}
                for i in listas.ler_conf(_texto(self._l("zonas.conf")))]

    def dinamicas(self):
        return [{"ip": i["ip"], "zona": i["valor"], "cliente": cliente_de(i["valor"])[0]}
                for i in listas.ler_conf(_texto(self._l("zonas-dinamicas.conf")))]

    # ---- clientes (vários municípios/empresas isolados) -------------------------------
    def clientes(self):
        """[{codigo, nome, ips}] a partir do que o gerador instalou (listas/bloqueados-<C>.conf,
        clientes/<c>-ips.conf e o nome no comum.conf)."""
        nomes = dict(re.findall(r"(?m)^# --- Cliente ([A-Z][A-Z0-9]{1,11}): (.*?) ---\s*$", _texto(os.path.join(self.conf, "comum.conf"))))
        try:
            arqs = sorted(f for f in os.listdir(self.l) if re.fullmatch(r"bloqueados-[A-Z][A-Z0-9]{1,11}\.conf", f))
        except OSError:
            arqs = []
        saida = []
        for f in arqs:
            c = f[11:-5]
            arq_ips = os.path.join(self.conf, "clientes", c.lower() + "-ips.conf")
            if c not in nomes and not os.path.isfile(arq_ips):
                continue   # cliente removido: a lista de bloqueio dele fica guardada, mas ele não existe mais
            ips = [i["ip"] for i in listas.ler_conf(_texto(arq_ips))]
            saida.append({"codigo": c, "nome": nomes.get(c, c), "ips": ips})
        return saida

    def codigos_clientes(self):
        return [c["codigo"] for c in self.clientes()]

    def rede_interna(self, cliente=""):
        geral = [i["ip"] for i in listas.ler_conf(_texto(os.path.join(self.conf, "ips-liberados.conf")))]
        if not cliente:
            return geral
        return geral + [i["ip"] for i in listas.ler_conf(_texto(os.path.join(self.conf, "clientes", cliente.lower() + "-ips.conf")))]

    def bloqueios(self, agora=None, cliente=None):
        """Lista geral (cliente "") e a de cada cliente. cliente=None: todas; "": só a geral."""
        agora = hora.agora() if agora is None else agora
        fontes = [("", "bloqueados.conf")] + [(c, f"bloqueados-{c}.conf") for c in self.codigos_clientes()]
        saida = []
        for c, arq in fontes:
            if cliente is not None and c != cliente:
                continue
            for i in listas.ler_conf(_texto(self._l(arq))):
                i["automatico"] = eh_automatico(i["quem"])
                i["vencido"] = bool(i["expira"]) and i["expira"] <= agora
                i["cliente"] = c
                saida.append(i)
        return saida

    def falsos_positivos(self):
        saida = []
        for linha in _texto(self._l("autobloqueio-ignorar.conf")).splitlines():
            m = re.match(r"^\s*([0-9A-Fa-f:./]{2,})\s*(?:#\s*(.*))?$", linha)
            if not m:
                continue
            com = (m.group(2) or "").strip()
            mc = listas.RX_CAB.match(com)
            quando, quem = (mc.group(1), mc.group(2)) if mc else ("", "")
            saida.append({"ip": m.group(1), "quando": quando, "quem": quem, "motivo": mc.group(3) if mc else com})
        return saida

    def nomes_zonas(self):
        return sorted({z["zona"] for z in self.zonas()} | {d["zona"] for d in self.dinamicas()})

    # ---- sistemas ------------------------------------------------------------------
    def sistemas(self):
        pasta = os.path.join(self.conf, "sistemas")
        saida = []
        try:
            arqs = sorted(f for f in os.listdir(pasta) if f.endswith(".conf"))
        except OSError:
            arqs = []
        for f in arqs:
            t = _texto(os.path.join(pasta, f))
            dom = re.search(r"server_name\s+([^_\s;][^\s;]*)", t)
            z = re.search(r"(?m)^# ar-zonas: (\S+)", t)
            up = re.search(r"proxy_pass\s+(https?://[^;\s]+)", t)
            cl = re.search(r"(?m)^# ar-cliente: (\S+)", t)
            pt = re.search(r"(?m)^# ar-porta: ([0-9]+)", t)
            zonas = z.group(1) if z else "livre"
            saida.append({"arquivo": f, "nome": f[:-5].upper(), "dominio": dom.group(1) if dom else "-",
                          "zonas": zonas, "destino": up.group(1) if up else "-",
                          "cliente": "" if not cl or cl.group(1) == "-" else cl.group(1), "porta": int(pt.group(1)) if pt else 443})
        return saida

    # ---- agentes -------------------------------------------------------------------
    def agentes(self, agora=None):
        agora = hora.agora() if agora is None else agora
        est, vin = _json(self._l("agentes-estado.json")), _json(self._l("agentes-maquinas.json"))
        uns, criado = [], {}
        # agentes.conf tem os tokens (só root); a conta do painel lê a cópia sem eles
        lista = _texto(self._l("agentes.conf")) or _texto(self._l("agentes-unidades.conf"))
        for linha in lista.splitlines():
            m = RX_UN.match(linha)
            if m:
                uns.append(m.group(1))
                criado[m.group(1)] = ((m.group(2) or "").strip(), (m.group(3) or "").strip())
        for u in list(est) + list(vin):   # sem permissão de ler agentes.conf: mostra o que der
            if u not in uns and re.fullmatch(r"[A-Z][A-Z0-9_]{1,30}", u):
                uns.append(u)
        ult_ok, ult_prob = {}, {}
        for linha in _cauda(self._l("agentes-eventos.jsonl"), 20000):
            try:
                x = json.loads(linha)
                u, q, c = x.get("unidade", ""), int(x.get("quando", 0)), x.get("cat", "")
            except (ValueError, TypeError, AttributeError):
                continue
            if c == "AUTENTICADO":
                ult_ok[u] = max(ult_ok.get(u, 0), q)
            elif c in PROBLEMAS:
                ult_prob[u] = (q, c, x.get("det", ""))
        saida = []
        for u in uns:
            x = vin.get(u)
            x = x if isinstance(x, dict) else ({"maquina": x} if x else None)
            d = est.get(u) if isinstance(est.get(u), dict) else None
            ultimo = (d or {}).get("ultimo") or ult_ok.get(u) or 0
            if d:
                sit = "Conectado" if agora - d.get("ultimo", 0) < 2 * INTERVALO else "Atrasado"
            elif x:
                sit = "Sem sinal"
            else:
                sit = "Nunca conectou"
            p = ult_prob.get(u)
            problema = ""
            if p and p[0] > ultimo and agora - p[0] < 3600:
                sit, problema = "Problema", f"{p[1]} {ha(agora - p[0])}: {p[2]}"
            saida.append({
                "unidade": u, "cliente": cliente_de(u)[0], "situacao": sit, "ultimo": ultimo, "ha": ha(agora - ultimo) if ultimo else "nunca",
                "ip": (d or {}).get("ip", ""), "versao": (d or {}).get("versao") or ("1.1.0 ou anterior" if d else ""),
                "maquina": (x or {}).get("nome", "") if x else "", "maquina_id": ((x or {}).get("maquina") or "")[:12],
                "criado_em": criado.get(u, ("", ""))[0], "criado_por": criado.get(u, ("", ""))[1], "problema": problema,
            })
        return saida

    # ---- registros -----------------------------------------------------------------
    def alteracoes(self, n=500):
        saida = []
        for linha in reversed(_cauda(self._l("alteracoes.log"), n)):
            p = linha.rstrip("\r\n").split("\t")
            if len(p) >= 4:
                saida.append({"quando": p[0], "quem": p[1], "acao": p[2], "ip": p[3], "motivo": p[4] if len(p) > 4 else ""})
        return saida

    def eventos(self, n=500, cat="", ip="", unidade="", so_suspeitos=False):
        saida = []
        for linha in reversed(_cauda(self._l("agentes-eventos.jsonl"), 20000)):
            try:
                x = json.loads(linha)
                ev = {"quando": int(x.get("quando", 0)), "cat": str(x.get("cat", "")), "ip": str(x.get("ip", "")),
                      "unidade": str(x.get("unidade", "")), "det": str(x.get("det", "")),
                      "repeticoes": int(x.get("repeticoes", 0) or 0)}
            except (ValueError, TypeError, AttributeError):
                continue
            if cat and ev["cat"] != cat or ip and ip not in ev["ip"] or unidade and ev["unidade"] != unidade:
                continue
            if so_suspeitos and ev["cat"] not in SUSPEITAS:
                continue
            saida.append(ev)
            if len(saida) >= n:
                break
        return saida

    def suspeitos(self, horas=24, agora=None):
        """IPs com mais sinais errados na rota dos agentes nas últimas horas (candidatos a bloqueio)."""
        agora = hora.agora() if agora is None else agora
        cont = {}
        for ev in self.eventos(20000, so_suspeitos=True):
            if agora - ev["quando"] > horas * 3600:
                break
            c = cont.setdefault(ev["ip"], {"ip": ev["ip"], "n": 0, "ultimo": 0})
            c["n"] += 1 + ev["repeticoes"]
            c["ultimo"] = max(c["ultimo"], ev["quando"])
        bloq = [b["ip"] for b in self.bloqueios(agora, cliente="")]   # o robô some com a lista geral
        for c in cont.values():
            c["bloqueado"] = any(contem(r, c["ip"]) for r in bloq)
        return sorted(cont.values(), key=lambda c: -c["n"])

    # ---- consultar um IP -----------------------------------------------------------
    def consultar(self, ip):
        ip = ipaddress.ip_address(ip).compressed   # ValueError se inválido
        todos = self.bloqueios()
        bloq = next((b for b in todos if not b["cliente"] and contem(b["ip"], ip)), None)
        bloq_cli = {b["cliente"]: b for b in todos if b["cliente"] and contem(b["ip"], ip)}
        zona, melhor = "", -1
        for z in self.zonas() + self.dinamicas():
            if contem(z["ip"], ip):
                n = ipaddress.ip_network(z["ip"], strict=False).prefixlen
                if n > melhor:
                    melhor, zona = n, z["zona"]
        interna = next((r for r in self.rede_interna() if contem(r, ip)), "")
        fp = next((f["ip"] for f in self.falsos_positivos() if sobrepoe(f["ip"], ip)), "")
        acessos = []
        for s in self.sistemas():
            z, sc = s["zonas"], s["cliente"]
            int2 = interna or (next((r for r in self.rede_interna(sc)[len(self.rede_interna()):] if contem(r, ip)), "") if sc else "")
            zc = cliente_de(zona)[0]
            if bloq:
                ok, por = False, "bloqueado em todos os sistemas"
            elif sc and sc in bloq_cli:
                ok, por = False, f"bloqueado no cliente {sc}"
            elif z in ("", "livre"):
                ok, por = True, "acesso livre"
            elif int2:
                ok, por = True, "rede interna" + (f" do cliente {sc}" if sc and not interna else "")
            elif zona and z == "TODAS" and zc == sc:
                ok, por = True, f"zona {cliente_de(zona)[1]}"
            elif zona and z != "TODAS" and zona in z.split(","):
                ok, por = True, f"zona {cliente_de(zona)[1]}"
            elif sc:
                ok, por = False, f"não é da rede interna nem de uma zona do cliente {sc}"
            else:
                ok, por = False, f"fora das zonas {z}"
            acessos.append({"sistema": s["nome"], "dominio": s["dominio"], "porta": s["porta"], "cliente": sc, "ok": ok, "por": por})
        return {"ip": ip, "bloqueio": bloq, "bloqueio_clientes": bloq_cli, "zona": zona, "interna": interna,
                "falso_positivo": fp, "acessos": acessos}

    def resumo(self):
        bl, ag = self.bloqueios(), self.agentes()
        sit = {}
        for a in ag:
            sit[a["situacao"]] = sit.get(a["situacao"], 0) + 1
        return {"zonas": len(self.zonas()), "nomes_zonas": len({z["zona"] for z in self.zonas()}), "bloqueios": len(bl),
                "clientes": len(self.codigos_clientes()),
                "auto": sum(1 for b in bl if b["automatico"]), "agentes": len(ag), "situacoes": sit,
                "sistemas": len(self.sistemas()), "falsos": len(self.falsos_positivos())}
