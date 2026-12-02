"""Executor das ações do painel: LISTA FECHADA de ações, argumentos validados aqui e de
novo pela própria ferramenta acesso-restrito (que já protege contra autobloqueio, roda
"nginx -t", recarrega e volta as listas se algo falhar).

  Ferramenta  produção. Linux: "sudo -n /usr/local/sbin/acesso-restrito <ação> ..." (o
              sudoers só libera essa ferramenta para a conta do painel); Windows: o
              acesso-restrito.ps1 (fase H: pelo serviço executor como SYSTEM).
              Sempre lista de argumentos (nunca texto montado para um shell).
  Simulado    desenvolvimento/demonstração (PAINEL_EXECUTOR=simulado): mesmas ações e
              mesmos formatos de arquivo, numa pasta de teste, sem nginx.

Quem fez (AR_QUEM) e o IP de onde o administrador está (AR_IP_ADMIN, que a ferramenta
recusa bloquear) vão por variável de ambiente."""
import ipaddress
import json
import os
import re
import secrets
import subprocess
import threading
import time

from . import listas

RX_ZONA = re.compile(r"^[A-Z][A-Z0-9_]{1,30}$")
RX_CLIENTE = re.compile(r"^[A-Z][A-Z0-9]{1,11}$")
VALIDADES = {"": "permanente", "1h": "1 hora", "24h": "24 horas", "7d": "7 dias", "30d": "30 dias"}
SEGUNDOS = {"1h": 3600, "24h": 86400, "7d": 7 * 86400, "30d": 30 * 86400}


class ErroAcao(Exception):
    pass


class Resultado:
    def __init__(self, rc, saida):
        self.rc, self.saida = rc, (saida or "").strip()
        # a ferramenta do Windows antiga saía com 0 em alguns erros: "ERRO:" no começo vale como falha
        self.ok = rc == 0 and not re.match(r"\s*ERRO:", self.saida)
        # bloqueio que atinge zona/agente/rede interna: a ferramenta pede confirmação
        self.pede_confirmacao = rc != 0 and bool(re.search(r"n[ãa]o confirmado", self.saida))
        self.itens = [m.group(1).strip() for m in re.finditer(r"(?m)^\s+-\s+(.+)$", self.saida)]
        m = re.search(r"(?m)^\s*([0-9a-f]{64})\s*$", self.saida)
        self.token = m.group(1) if m else ""
        m = re.search(r"unidade ([A-Z][A-Z0-9_]{1,30})\.", self.saida)
        self.unidade = m.group(1) if m else ""

    def mensagem(self):
        """Primeira linha útil (sem o token, sem os prefixos OK:/ERRO:)."""
        for linha in self.saida.splitlines():
            t = linha.strip()
            if t and not re.fullmatch(r"[0-9a-f]{64}", t):
                return re.sub(r"^(OK|ERRO):\s*", "", t)
        return "concluído" if self.ok else "a ferramenta não respondeu"


# ---- validação (lista fechada) -----------------------------------------------------------
def _ip(t):
    r, prob = listas.rede(t)
    if not r:
        raise ErroAcao(f"IP ou faixa inválida: {prob}")
    return r


def _zona(t):
    z = str(t or "").strip().upper()
    if not RX_ZONA.fullmatch(z):
        raise ErroAcao("nome inválido: use letras, números e _ (ex.: UBS_CENTRO), começando por letra")
    return z


def _cliente(p):
    c = str(p.get("cliente") or "").strip().upper()
    if not c:
        return []
    if not RX_CLIENTE.fullmatch(c):
        raise ErroAcao("cliente inválido")
    return ["--cliente", c]


def montar(acao, p):
    """Ação + parâmetros do formulário -> argumentos da ferramenta (já validados)."""
    a = _montar(acao, p)
    if acao in ("liberar", "bloquear", "remover", "desbloquear", "agente-novo", "agente-revogar", "agente-desvincular"):
        a += _cliente(p)
    return a


def _montar(acao, p):
    if acao == "liberar":
        return ["liberar", _ip(p.get("ip")), _zona(p.get("zona")), listas.limpar_motivo(p.get("comentario")) or "pelo painel"]
    if acao == "bloquear":
        v = p.get("validade", "")
        if v not in VALIDADES:
            raise ErroAcao("validade inválida")
        a = ["bloquear", _ip(p.get("ip")), listas.limpar_motivo(p.get("motivo")) or "pelo painel"]
        if v:
            a += ["--expira", v]
        if p.get("confirmar") == "1":
            a.append("--confirmar")
        return a
    if acao == "remover":
        return ["remover", _ip(p.get("ip"))]
    if acao == "desbloquear":
        return ["desbloquear", _ip(p.get("ip"))] + (["--falso-positivo"] if p.get("falso_positivo") == "1" else [])
    if acao == "falso-positivo-remover":
        return ["falso-positivo", "remover", _ip(p.get("ip"))]
    if acao in ("agente-novo", "agente-revogar", "agente-desvincular"):
        return ["agente", acao.split("-", 1)[1], _zona(p.get("unidade"))]
    if acao == "diagnostico":
        return ["diagnostico"]
    raise ErroAcao("ação desconhecida")


def _quem(t):
    return "painel/" + (re.sub(r"[^A-Za-z0-9_.@-]", "", t or "")[:30] or "admin")


def _ip_admin(t):
    try:
        ip = ipaddress.ip_address(t)
    except ValueError:
        return ""
    return "" if ip.is_loopback else ip.compressed


# ---- produção ----------------------------------------------------------------------------
class Ferramenta:
    nome = "ferramenta"

    def __init__(self, caminho=None, timeout=180):
        self.timeout = timeout
        if os.name == "nt":
            self.caminho = caminho or os.path.join(os.environ.get("ProgramFiles", "C:\\Program Files"),
                                                   "nginx-acesso-restrito", "acesso-restrito.ps1")
            self.base = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", self.caminho]
        else:
            self.caminho = caminho or "/usr/local/sbin/acesso-restrito"
            self.base = ([] if os.geteuid() == 0 else ["sudo", "-n"]) + [self.caminho]

    def executar(self, acao, p, quem="", ip_admin=""):
        args = montar(acao, p)
        env = dict(os.environ, AR_QUEM=_quem(quem), AR_IP_ADMIN=_ip_admin(ip_admin), LC_ALL="C.UTF-8")
        try:
            r = subprocess.run(self.base + args, stdin=subprocess.DEVNULL, capture_output=True, timeout=self.timeout,
                               env=env, shell=False)
        except FileNotFoundError:
            return Resultado(127, f"ERRO: ferramenta não encontrada ({self.caminho}). A proxy está instalada?")
        except subprocess.TimeoutExpired:
            return Resultado(124, "ERRO: a ferramenta demorou demais para responder; confira em Registros se a ação foi aplicada.")
        saida = (r.stdout + b"\n" + r.stderr).decode("utf-8", "replace")
        if r.returncode != 0 and "a password is required" in saida:
            saida = "ERRO: o sudo não está liberado para a conta do painel (veja a instalação do painel)."
        return Resultado(r.returncode, saida)


# ---- demonstração ------------------------------------------------------------------------
class Simulado:
    """Mesmas ações e formatos da ferramenta, em arquivos de teste (sem nginx)."""
    nome = "simulado"
    trava = threading.Lock()

    def __init__(self, conf_dir):
        self.conf = conf_dir
        self.l = os.path.join(conf_dir, "listas")

    def _a(self, n):
        return os.path.join(self.l, n)

    def _ler(self, n):
        try:
            return open(self._a(n), encoding="utf-8").read()
        except OSError:
            return ""

    def _gravar(self, n, t):
        with open(self._a(n), "w", encoding="utf-8", newline="\n") as f:
            f.write(t)

    def _log(self, quem, acao, ip, motivo=""):
        with open(self._a("alteracoes.log"), "a", encoding="utf-8", newline="\n") as f:
            f.write(f"{time.strftime('%d/%m/%Y %H:%M:%S')}\t{quem}\t{acao}\t{ip}\t{motivo}\n")

    @staticmethod
    def _sem(texto, ip):
        return "".join(l for l in texto.splitlines(True) if (l.split() or [""])[0].lower() != ip.lower())

    @staticmethod
    def _tem(texto, ip):
        return any((l.split() or [""])[0].lower() == ip.lower() for l in texto.splitlines() if not l.lstrip().startswith("#"))

    def _expirar(self):
        for arq in ["bloqueados.conf"] + sorted(f for f in os.listdir(self.l) if re.fullmatch(r"bloqueados-[A-Z0-9]+\.conf", f)):
            t, agora, n = self._ler(arq), time.time(), 0
            for i in listas.ler_conf(t):
                if i["expira"] and i["expira"] <= agora:
                    t, n = self._sem(t, i["ip"]), n + 1
            if n:
                self._gravar(arq, t)
                self._log("automático", "expirou", f"{n} bloqueio(s)", "validade vencida")

    def _zona_cli(self, z):
        if self.cli:
            if "__" in z:
                if z.split("__", 1)[0] != self.cli:
                    raise ErroAcao(f"a zona {z} é de outro cliente")
                return z
            z = f"{self.cli}__{z}"
        elif "__" in z and not os.path.isfile(self._a(f"bloqueados-{z.split('__', 1)[0]}.conf")):
            raise ErroAcao(f"a zona {z} é de um cliente que não existe")
        if not RX_ZONA.fullmatch(z):
            raise ErroAcao(f"nome inválido: {z} (até 31 caracteres com o cliente)")
        return z

    def _log_cli(self, quem, acao, ip, motivo=""):
        self._log(quem, acao, ip, (f"cliente {self.cli}: " if self.cli else "") + motivo)

    def executar(self, acao, p, quem="", ip_admin=""):
        args = montar(acao, p)
        quem = _quem(quem)
        self.cli = ""
        if "--cliente" in args:
            i = args.index("--cliente")
            self.cli = args[i + 1]
            del args[i:i + 2]
            if not os.path.isfile(self._a(f"bloqueados-{self.cli}.conf")):
                return Resultado(1, f"ERRO: o cliente {self.cli} não existe (inclua em CLIENTES no .env, gere e instale).")
        self.blq = f"bloqueados-{self.cli}.conf" if self.cli else "bloqueados.conf"
        with self.trava:
            self._expirar()
            try:
                return Resultado(0, getattr(self, "_" + args[0].replace("-", "_"))(args, quem, _ip_admin(ip_admin)))
            except ErroAcao as x:
                return Resultado(1, f"ERRO: {x}")

    def _liberar(self, a, quem, _adm):
        ip, zona, com = a[1], self._zona_cli(a[2]), a[3]
        t = self._sem(self._ler("zonas.conf"), ip)
        t += f"{ip:<22} {zona};   # {time.strftime('%d/%m/%Y')} {quem}: {com}\n"
        self._gravar("zonas.conf", t)
        self._log_cli(quem, "liberar", ip, f"{zona} {com}")
        return f"OK: liberar {ip} aplicado e nginx recarregado. (demonstração)"

    def _conflitos(self, ip, adm):
        r, c = [], []
        if adm and _sobrepoe(ip, adm):
            r.append(f"{adm}: o IP de onde você está administrando agora (perderia o acesso)")
        for i in listas.ler_conf(self._ler("zonas-dinamicas.conf")):
            if _sobrepoe(ip, i["ip"]):
                c.append(f"{i['ip']}: o IP atual do agente {i['valor']} (bloquear corta o acesso de toda a unidade)")
        for i in listas.ler_conf(self._ler("zonas.conf")):
            if _sobrepoe(ip, i["ip"]):
                c.append(f"{i['ip']}: a zona {i['valor']} (liberada para os sistemas dela)")
        try:
            interna = open(os.path.join(self.conf, "ips-liberados.conf"), encoding="utf-8").read()
        except OSError:
            interna = ""
        for i in listas.ler_conf(interna):
            if _sobrepoe(ip, i["ip"]):
                c.append(f"{i['ip']}: a rede interna/gestão (IPS_LIBERADOS ou IPS_GESTAO)")
        return r, c

    def _bloquear(self, a, quem, adm):
        ip, motivo = a[1], a[2]
        exp = a[a.index("--expira") + 1] if "--expira" in a else ""
        recusa, confirma = self._conflitos(ip, adm)
        if recusa:
            raise ErroAcao(f"{ip} NÃO pode ser bloqueado, porque inclui:\n" + "\n".join(f"  - {x}" for x in recusa))
        if confirma and "--confirmar" not in a:
            return_txt = f"ATENÇÃO: {ip} inclui:\n" + "\n".join(f"  - {x}" for x in confirma)
            raise ErroAcao(f"bloqueio não confirmado (nada foi alterado).\n{return_txt}")
        if confirma:
            motivo = listas.limpar_motivo(f"{motivo} (confirmado apesar de: {confirma[0][:60]})")
        item = {"ip": ip, "motivo": motivo, "expira": int(time.time()) + SEGUNDOS[exp] if exp else 0}
        t = self._sem(self._ler(self.blq), ip) + listas.linha_conf(item, "1", quem) + "\n"
        self._gravar(self.blq, t)
        self._log_cli(quem, "bloquear", ip, motivo)
        return f"OK: bloquear {ip} aplicado e nginx recarregado. (demonstração)"

    def _remover(self, a, quem, _adm):
        ip = a[1]
        z, b = self._ler("zonas.conf"), self._ler(self.blq)
        if not self._tem(z, ip) and not self._tem(b, ip):
            raise ErroAcao(f"{ip} não está cadastrado (nem em zona, nem bloqueado)")
        self._gravar("zonas.conf", self._sem(z, ip))
        self._gravar(self.blq, self._sem(b, ip))
        self._log_cli(quem, "remover", ip)
        return f"OK: remover {ip} aplicado e nginx recarregado. (demonstração)"

    def _desbloquear(self, a, quem, _adm):
        ip = a[1]
        b = self._ler(self.blq)
        if not self._tem(b, ip):
            raise ErroAcao(f"{ip} não está na lista de bloqueados" + (f" do cliente {self.cli}" if self.cli else ""))
        antes = next((i for i in listas.ler_conf(b) if i["ip"].lower() == ip.lower()), {"motivo": ""})
        self._gravar(self.blq, self._sem(b, ip))
        fp = "--falso-positivo" in a
        self._log_cli(quem, "desbloquear", ip, ("falso positivo; " if fp else "") + "era: " + antes["motivo"][:80])
        if fp:
            ig = self._ler("autobloqueio-ignorar.conf") or "# IPs que o bloqueio automático NUNCA pega (falsos positivos revertidos).\n"
            if not self._tem(ig, ip):
                ig += f"{ip:<22} # {time.strftime('%d/%m/%Y %H:%M')} {quem}: era: {antes['motivo'][:80]}\n"
            self._gravar("autobloqueio-ignorar.conf", ig)
            return f"OK: {ip} desbloqueado e marcado como falso positivo. (demonstração)"
        return f"OK: desbloquear {ip} aplicado e nginx recarregado. (demonstração)"

    def _falso_positivo(self, a, quem, _adm):
        ip = a[2]
        ig = self._ler("autobloqueio-ignorar.conf")
        if not self._tem(ig, ip):
            raise ErroAcao(f"{ip} não está na lista de falsos positivos")
        self._gravar("autobloqueio-ignorar.conf", self._sem(ig, ip))
        self._log(quem, "falso-positivo-removido", ip)
        return f"OK: {ip} saiu da lista de falsos positivos (o bloqueio automático volta a valer para ele)."

    def _agente(self, a, quem, _adm):
        sub, un = a[1], self._zona_cli(a[2])
        t = self._ler("agentes.conf")
        existe = any((l.split() or [""])[0] == un for l in t.splitlines())
        if sub == "novo":
            if existe:
                raise ErroAcao(f"a unidade {un} já tem token (revogue antes para gerar outro)")
            tok = secrets.token_hex(32)
            self._gravar("agentes.conf", t + f"{un:<14} {tok}   # criado em {time.strftime('%d/%m/%Y %H:%M')} por {quem}\n")
            self._log(quem, "agente-novo", un)
            return (f"Agente criado para a unidade {un}. Guarde o token (só aparece agora):\n\n  {tok}\n\n"
                    f"  Linux:    sudo ./instalar-agente.sh https://<domínio> {un} {tok}\n")
        if not existe:
            raise ErroAcao(f"unidade {un} não cadastrada")
        for n in ("agentes-maquinas.json",) + (("agentes-estado.json",) if sub == "revogar" else ()):
            try:
                d = json.loads(self._ler(n) or "{}")
            except ValueError:
                d = {}
            d.pop(un, None)
            self._gravar(n, json.dumps(d))
        if sub == "desvincular":
            return f"OK: {un} desvinculada; o próximo sinal válido vincula a máquina nova."
        self._gravar("agentes.conf", "".join(l for l in t.splitlines(True) if (l.split() or [""])[0] != un))
        self._gravar("zonas-dinamicas.conf", "".join(l for l in self._ler("zonas-dinamicas.conf").splitlines(True)
                                                       if not re.search(rf"\s{un};", l)))
        self._log(quem, "agente-revogado", un)
        return f"OK: agente {un} revogado; o IP dele saiu da lista e o nginx foi recarregado."

    def _diagnostico(self, a, quem, _adm):
        return ("Diagnóstico (demonstração: não há nginx nesta máquina)\n"
                "  OK   listas de zonas e bloqueios legíveis\n"
                "  OK   ouvinte dos agentes (simulado)\n"
                "  AVISO  nginx não verificado no modo de demonstração\n"
                "Resultado: 0 erro(s), 1 aviso(s).")


def _sobrepoe(a, b):
    try:
        x, y = ipaddress.ip_network(a, strict=False), ipaddress.ip_network(b, strict=False)
    except ValueError:
        return False
    return x.version == y.version and (x.subnet_of(y) or y.subnet_of(x))


def criar_demonstracao(conf_dir, agora=None):
    """Pasta de teste parecida com um servidor que atende dois municípios (IPs de documentação)."""
    agora = int(time.time() if agora is None else agora)
    l = os.path.join(conf_dir, "listas")
    for p in (l, os.path.join(conf_dir, "sistemas"), os.path.join(conf_dir, "clientes")):
        os.makedirs(p, exist_ok=True)
    d = lambda s: time.strftime("%d/%m/%Y %H:%M", time.localtime(agora - s))   # noqa: E731
    dd = lambda s: time.strftime("%d/%m/%Y", time.localtime(agora - s))         # noqa: E731
    fim = lambda s: f"[expira {time.strftime('%d/%m/%Y %H:%M', time.localtime(agora + s))} exp={agora + s}]"   # noqa: E731

    def sistema(nome, dom, up, zonas, cliente="-", porta=443):
        return (f"# ar-cliente: {cliente}\n# ar-porta: {porta}\n# ar-zonas: {zonas}\n"
                f"server {{ listen {porta} ssl; server_name {dom}; location / {{ proxy_pass {up}; }} }}\n")

    arqs = {
        os.path.join(conf_dir, "comum.conf"):
            "# --- Cliente ITABUNA: Prefeitura Municipal de Itabuna ---\n# --- Cliente ILHEUS: Prefeitura Municipal de Ilhéus ---\n",
        os.path.join(conf_dir, "ips-liberados.conf"): "# rede interna/gestão (equipe que administra o servidor)\n127.0.0.1 1;\n192.168.10.0/24        1;\n",
        os.path.join(conf_dir, "clientes", "itabuna-ips.conf"): "# rede interna do cliente ITABUNA\n198.51.100.128/28 1;\n",
        os.path.join(conf_dir, "clientes", "ilheus-ips.conf"): "# rede interna do cliente ILHEUS\n203.0.113.40 1;\n",
        os.path.join(conf_dir, "sistemas", "esusita.conf"): sistema("ESUSITA", "esus.itabuna.exemplo", "http://192.168.10.20:8080", "TODAS", "ITABUNA"),
        os.path.join(conf_dir, "sistemas", "esusilh.conf"): sistema("ESUSILH", "esus.ilheus.exemplo", "http://192.168.10.30:8080", "TODAS", "ILHEUS", 9443),
        os.path.join(conf_dir, "sistemas", "relatorios.conf"): sistema("RELATORIOS", "relatorios.exemplo", "http://192.168.10.21:80", "SECRETARIA"),
        os.path.join(conf_dir, "sistemas", "site.conf"): sistema("SITE", "portal.exemplo", "http://192.168.10.22:80", "livre"),
        os.path.join(l, "zonas.conf"):
            "# exceções: IP ou faixa -> zona\n"
            f"198.51.100.10          SECRETARIA;   # {dd(86400 * 40)} jean: secretaria regional (link fixo)\n"
            f"198.51.100.64/28       ITABUNA__UBS_CENTRO;   # {dd(86400 * 12)} jean: UBS Centro, link novo\n"
            f"192.0.2.77             ILHEUS__HOSPITAL;   # {dd(86400 * 3)} jean: hospital municipal\n",
        os.path.join(l, "zonas-dinamicas.conf"):
            "# gerado pelo ouvinte dos agentes; não edite\n203.0.113.21           ITABUNA__UBS_CENTRO;\n203.0.113.35           ITABUNA__UBS_NORTE;\n",
        os.path.join(l, "bloqueados.conf"):
            "# bloqueados em TODOS os sistemas (robôs, ameaças, bloqueio automático)\n"
            f"45.155.205.0/24        1;   # {d(86400 * 20)} jean: varredura no /reset do e-SUS\n"
            f"185.220.101.47         1;   # {d(3600 * 3)} automático: robô na rota dos agentes (42 sinais errados em 10 min) {fim(3600 * 21)}\n"
            f"203.0.113.200          1;   # {d(3600 * 26)} jean: tentativas de senha no e-SUS {fim(86400 * 6)}\n",
        os.path.join(l, "bloqueados-ITABUNA.conf"):
            "# bloqueados só nos sistemas do cliente ITABUNA\n"
            f"177.20.30.40           1;   # {d(86400 * 2)} jean: ex-servidor tentando entrar no e-SUS de Itabuna\n",
        os.path.join(l, "bloqueados-ILHEUS.conf"): "# bloqueados só nos sistemas do cliente ILHEUS\n",
        os.path.join(l, "autobloqueio-ignorar.conf"):
            "# IPs que o bloqueio automático NUNCA pega (falsos positivos revertidos).\n"
            f"198.51.100.99          # {d(86400 * 5)} painel/admin: era: robô na rota dos agentes (agente com relógio errado)\n",
        os.path.join(l, "agentes.conf"):
            "".join(f"{u:<14} {secrets.token_hex(32)}   # criado em {d(86400 * n)} por jean\n"
                    for u, n in (("ITABUNA__UBS_CENTRO", 60), ("ITABUNA__UBS_NORTE", 45), ("ILHEUS__UBS_SUL", 30), ("ILHEUS__UBS_RURAL", 2))),
        os.path.join(l, "agentes-estado.json"): json.dumps({
            "ITABUNA__UBS_CENTRO": {"ip": "203.0.113.21", "desde": agora - 86400 * 2, "ultimo": agora - 70, "versao": "1.2.0"},
            "ITABUNA__UBS_NORTE": {"ip": "203.0.113.35", "desde": agora - 86400, "ultimo": agora - 1100, "versao": "1.1.0"}}),
        os.path.join(l, "agentes-maquinas.json"): json.dumps({
            "ITABUNA__UBS_CENTRO": {"maquina": secrets.token_hex(16), "nome": "RECEPCAO-CENTRO", "desde": agora - 86400 * 59},
            "ITABUNA__UBS_NORTE": {"maquina": secrets.token_hex(16), "nome": "UBSNORTE-PC01", "desde": agora - 86400 * 44},
            "ILHEUS__UBS_SUL": {"maquina": secrets.token_hex(16), "nome": "SUL-ENFERMAGEM", "desde": agora - 86400 * 29}}),
    }
    ev = []
    for i in range(30):
        ev.append({"quando": agora - 3600 * 24 + i * 2700, "cat": "AUTENTICADO", "ip": "203.0.113.21", "unidade": "ITABUNA__UBS_CENTRO", "det": "mesmo IP"})
    ev += [
        {"quando": agora - 3600 * 3 - 600, "cat": "DESCONHECIDO", "ip": "185.220.101.47", "unidade": "", "det": "pedido malformado"},
        {"quando": agora - 3600 * 3 - 540, "cat": "DESCONHECIDO", "ip": "185.220.101.47", "unidade": "ADMIN", "det": "unidade inexistente",
         "repeticoes": 40},
        {"quando": agora - 3600 * 2, "cat": "FALHA", "ip": "91.92.240.13", "unidade": "ITABUNA__UBS_CENTRO", "det": "assinatura inválida", "repeticoes": 6},
        {"quando": agora - 3600, "cat": "DESCONHECIDO", "ip": "91.92.240.13", "unidade": "TESTE", "det": "unidade inexistente"},
        {"quando": agora - 1500, "cat": "ALERTA", "ip": "203.0.113.90", "unidade": "ILHEUS__UBS_SUL", "det": "token usado em outra máquina (NOTEBOOK-JOAO)"},
        {"quando": agora - 900, "cat": "AUTENTICADO", "ip": "203.0.113.35", "unidade": "ITABUNA__UBS_NORTE", "det": "IP mudou (antes 203.0.113.30)"},
        {"quando": agora - 70, "cat": "AUTENTICADO", "ip": "203.0.113.21", "unidade": "ITABUNA__UBS_CENTRO", "det": "mesmo IP"},
    ]
    arqs[os.path.join(l, "agentes-eventos.jsonl")] = "".join(json.dumps(x, ensure_ascii=True) + "\n" for x in sorted(ev, key=lambda x: x["quando"]))
    log = [
        (86400 * 40, "jean", "liberar", "198.51.100.10", "SECRETARIA secretaria regional (link fixo)"),
        (86400 * 20, "jean", "bloquear", "45.155.205.0/24", "varredura no /reset do e-SUS"),
        (86400 * 12, "jean", "liberar", "198.51.100.64/28", "cliente ITABUNA: ITABUNA__UBS_CENTRO UBS Centro, link novo"),
        (86400 * 5, "painel/admin", "desbloquear", "198.51.100.99", "falso positivo; era: robô na rota dos agentes"),
        (86400 * 3, "jean", "liberar", "192.0.2.77", "cliente ILHEUS: ILHEUS__HOSPITAL hospital municipal"),
        (86400 * 2, "jean", "agente-novo", "ILHEUS__UBS_RURAL", ""),
        (86400 * 2, "jean", "bloquear", "177.20.30.40", "cliente ITABUNA: ex-servidor tentando entrar no e-SUS de Itabuna"),
        (3600 * 26, "jean", "bloquear", "203.0.113.200", "tentativas de senha no e-SUS"),
        (3600 * 3, "automático", "bloquear", "185.220.101.47", "robô na rota dos agentes (42 sinais errados em 10 min)"),
    ]
    arqs[os.path.join(l, "alteracoes.log")] = "".join(
        f"{time.strftime('%d/%m/%Y %H:%M:%S', time.localtime(agora - s))}\t{q}\t{a}\t{ip}\t{m}\n" for s, q, a, ip, m in log)
    for arq, t in arqs.items():
        with open(arq, "w", encoding="utf-8", newline="\n") as f:
            f.write(t)
