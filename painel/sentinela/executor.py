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
import hashlib
import ipaddress
import json
import os
import re
import secrets
import shutil
import subprocess
import tempfile
import threading
import time

from . import hora, listas

RX_ZONA = re.compile(r"^[A-Z][A-Z0-9_]{1,30}$")
RX_CLIENTE = re.compile(r"^[A-Z][A-Z0-9]{1,11}$")
RX_ID_CONFIG = re.compile(r"^[0-9]{14}$")
RX_BACKUP = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$")
PACOTE_CABECALHO = b"SENTINELA-MIGRACAO\x00v1\n"   # pacote de migração (scripts/sentinela-backup.py)
PACOTE_MAX = 64 * 1024 * 1024
# chaves que o painel configura (igual à ferramenta: o resto, como pastas e portas internas, fica no .env)
RX_CHAVE_CONFIG = re.compile(
    r"^(SISTEMAS|CLIENTES|IPS_LIBERADOS|USAR_CLOUDFLARE|LETSENCRYPT_EMAIL|TITULO|SUBTITULO|ORG_NOME|ORG_SETOR|RESPONSAVEL|"
    r"APENAS_DOMINIO|HTTP2|TLS_SESSION_TICKETS|TLS_EARLY_DATA|LIMITE_REQ_POR_SEGUNDO|LIMITE_REQ_RAJADA|LIMITE_CONEXOES_POR_IP|"
    r"TEMPO_LIMITE_CLIENTE|OCULTAR_ERROS_DO_SISTEMA|OUVINTE|AGENTE_EXPIRA|AUTOBLOQUEIO|AUTOBLOQUEIO_LIMITE|AUTOBLOQUEIO_HORAS|"
    r"FIREWALL_RESTRITO|IPS_GESTAO|PORTAS_PUBLICAS|FIREWALL_PROXY_RESTRITA|PORTA_AGENTES|GEOBLOQUEIO|GEO_PAISES|PAINEL_EXTERNO|"
    r"[A-Z][A-Z0-9_]{0,30}_(ATIVO|NOME|DOMINIO|UPSTREAM|SSL|SSL_CERT|SSL_KEY|ROTAS_RESTRITAS|PROTEGER_GRAPHQL_RESET|ZONAS|PORTA|"
    r"CLIENTE|IPS_LIBERADOS))$")
# do painel, só o acesso de fora (domínio, certificado, PAINEL_EXTERNO); portas e o resto, só no .env
RX_FORA_CONFIG = re.compile(r"^(OUVINTE_PORTA|INSPECAO_PORTA|PAINEL|PAINEL_(?!DOMINIO$|EXTERNO$|SSL$|SSL_CERT$|SSL_KEY$)[A-Z0-9_]*)$")
ACOES_LENTAS = ("config-aplicar", "config-reverter", "sistemas-ajustar", "sistemas-reverter", "backups-restaurar",
                "backups-exportar", "backups-importar")   # minutos (o e-SUS demora a subir)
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
        m = re.search(r"(?m)^PENDENTE ([0-9]{14}) ([0-9]+)", self.saida)
        self.pendente = (m.group(1), int(m.group(2))) if m else None
        self.arquivo = None   # pacote de migração gerado (backups-exportar)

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
    if acao == "remover-zona":   # só tira da zona: um bloqueio do mesmo IP continua
        return ["remover", _ip(p.get("ip")), "--so-zona"]
    if acao == "desbloquear":
        return ["desbloquear", _ip(p.get("ip"))] + (["--falso-positivo"] if p.get("falso_positivo") == "1" else [])
    if acao == "falso-positivo-remover":
        return ["falso-positivo", "remover", _ip(p.get("ip"))]
    if acao in ("agente-novo", "agente-revogar", "agente-desvincular"):
        return ["agente", acao.split("-", 1)[1], _zona(p.get("unidade"))]
    if acao == "diagnostico":
        return ["diagnostico"]
    if acao == "saude":   # verificação rápida (sem internet) para a faixa "operando normalmente"
        return ["saude"]
    if acao in ("config-mostrar", "config-situacao"):
        return ["config", acao.split("-", 1)[1]]
    if acao in ("config-confirmar", "config-reverter"):
        i = str(p.get("id", ""))
        if not RX_ID_CONFIG.fullmatch(i):
            raise ErroAcao("identificação da configuração inválida")
        return ["config", acao.split("-", 1)[1], i]
    if acao == "config-aplicar":
        conteudo_config(p.get("conteudo", ""))   # valida antes de qualquer coisa
        seg = str(p.get("confirmar_em", "0"))
        if not re.fullmatch(r"[0-9]{1,4}", seg):
            raise ErroAcao("tempo de confirmação inválido")
        return ["config", "aplicar", "<ARQUIVO>"] + (["--confirmar-em", seg] if int(seg) else [])
    if acao == "sistemas-detectar":   # e-SUS e SAIS deste servidor (só lê)
        return ["sistemas", "detectar"]
    if acao in ("sistemas-ajustar", "sistemas-reverter"):   # a pedido, com backup e volta automática
        if p.get("sistema") not in ("esus", "sais"):
            raise ErroAcao("sistema inválido")
        return ["sistemas", acao.split("-", 1)[1], p["sistema"]]
    if acao == "backups-listar":
        return ["backups", "listar"]
    if acao == "backups-guardar":
        if p.get("sistema") not in ("esus", "sais", "sentinela"):
            raise ErroAcao("backup inválido")
        return ["backups", "guardar", p["sistema"]]
    if acao == "backups-restaurar":
        if p.get("sistema") not in ("esus", "sais", "sentinela") or not RX_BACKUP.fullmatch(str(p.get("nome", ""))):
            raise ErroAcao("backup inválido")
        return ["backups", "restaurar", p["sistema"], p["nome"]]
    if acao in ("backups-exportar", "backups-importar"):
        s = p.get("senha", "")
        if not isinstance(s, str) or not 10 <= len(s) <= 200 or re.search(r"[\x00-\x1f\x7f]", s):
            raise ErroAcao("a senha do pacote precisa ter de 10 a 200 caracteres")
        if acao == "backups-exportar":
            return ["backups", "exportar", "<SENHA>", "<SAIDA>"]
        b = p.get("pacote") or b""
        if not isinstance(b, bytes) or not b.startswith(PACOTE_CABECALHO) or len(b) > PACOTE_MAX:
            raise ErroAcao("o arquivo não é um pacote de migração do Sentinela Lite (.slmig)")
        return ["backups", "importar", "<SENHA>", "<PACOTE>"]
    raise ErroAcao("ação desconhecida")


def conteudo_config(texto):
    """Valida o texto CHAVE=valor da configuração nova (só chaves do painel, sem caracteres perigosos)."""
    if not isinstance(texto, str) or len(texto) > 65536:
        raise ErroAcao("configuração grande demais")
    vistos = set()
    for n, l in enumerate(texto.splitlines(), 1):
        if not l.strip() or l.lstrip().startswith("#"):
            continue
        m = re.match(r"^([A-Z_][A-Z0-9_]*)=(.*)$", l)
        if not m:
            raise ErroAcao(f"linha {n} da configuração inválida")
        k, v = m.groups()
        if not RX_CHAVE_CONFIG.match(k) or RX_FORA_CONFIG.match(k):
            raise ErroAcao(f"{k} não pode ser configurada pelo painel (fica no .env)")
        if re.search(r'[\x00-\x1f\x7f"`$\\]', v) or len(v) > 2000:
            raise ErroAcao(f"valor inválido em {k}")
        if k in vistos:
            raise ErroAcao(f"{k} repetida")
        vistos.add(k)
    return texto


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
        arq = None
        tmp = tempfile.mkdtemp(prefix="sentinela-") if any(x in args for x in ("<SENHA>", "<PACOTE>", "<SAIDA>")) else None
        saida_arq = None
        if tmp:   # pasta 0700 da conta do painel: a senha e o pacote não ficam à vista de ninguém
            for marca, nome, conteudo in (("<SENHA>", "senha.txt", (p.get("senha") or "").encode("utf-8")),
                                          ("<PACOTE>", "pacote.slmig", p.get("pacote") or b""), ("<SAIDA>", "saida.slmig", None)):
                if marca in args:
                    c = os.path.join(tmp, nome)
                    if conteudo is not None:
                        with open(os.open(c, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as f:
                            f.write(conteudo)
                    else:
                        saida_arq = c
                    args[args.index(marca)] = c
        if "<ARQUIVO>" in args:   # a configuração nova vai num arquivo temporário (só leitura para os outros)
            fd, arq = tempfile.mkstemp(prefix="sentinela-config-", suffix=".env")
            with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
                f.write(p.get("conteudo", ""))
            os.chmod(arq, 0o600)   # tem e-mail, IPs de gestão e domínios: só o dono (e o root, que lê tudo)
            args[args.index("<ARQUIVO>")] = arq
        try:
            r = subprocess.run(self.base + args, stdin=subprocess.DEVNULL, capture_output=True,
                               timeout=900 if acao in ACOES_LENTAS else self.timeout, env=env, shell=False)
        except FileNotFoundError:
            return Resultado(127, f"ERRO: ferramenta não encontrada ({self.caminho}). A proxy está instalada?")
        except subprocess.TimeoutExpired:
            return Resultado(124, "ERRO: a ferramenta demorou demais para responder; confira em Registros se a ação foi aplicada.")
        finally:
            if arq:
                try:
                    os.remove(arq)
                except OSError:
                    pass
            pacote = None
            if tmp:
                try:
                    if saida_arq and os.path.isfile(saida_arq):
                        with open(saida_arq, "rb") as f:
                            pacote = f.read()
                finally:
                    shutil.rmtree(tmp, ignore_errors=True)
        saida = (r.stdout + b"\n" + r.stderr).decode("utf-8", "replace")
        if r.returncode != 0 and "a password is required" in saida:
            saida = "ERRO: o sudo não está liberado para a conta do painel (veja a instalação do painel)."
        res = Resultado(r.returncode, saida)
        res.arquivo = pacote if res.ok and pacote and pacote.startswith(PACOTE_CABECALHO) else None
        return res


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
            with open(self._a(n), encoding="utf-8") as f:
                return f.read()
        except OSError:
            return ""

    def _gravar(self, n, t):
        with open(self._a(n), "w", encoding="utf-8", newline="\n") as f:
            f.write(t)

    def _log(self, quem, acao, ip, motivo=""):
        with open(self._a("alteracoes.log"), "a", encoding="utf-8", newline="\n") as f:
            f.write(f"{time.strftime('%d/%m/%Y %H:%M:%S', hora.local())}\t{quem}\t{acao}\t{ip}\t{motivo}\n")

    @staticmethod
    def _sem(texto, ip):
        return "".join(l for l in texto.splitlines(True) if (l.split() or [""])[0].lower() != ip.lower())

    @staticmethod
    def _tem(texto, ip):
        return any((l.split() or [""])[0].lower() == ip.lower() for l in texto.splitlines() if not l.lstrip().startswith("#"))

    def _expirar(self):
        for arq in ["bloqueados.conf"] + sorted(f for f in os.listdir(self.l) if re.fullmatch(r"bloqueados-[A-Z0-9]+\.conf", f)):
            t, agora, n = self._ler(arq), hora.agora(), 0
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
        with self.trava:
            self._vencer_pendente()
        if args[0] == "config":
            with self.trava:
                try:
                    return Resultado(0, self._config(args, p, quem))
                except ErroAcao as x:
                    return Resultado(1, f"ERRO: {x}")
        if args[0] == "backups":
            with self.trava:
                try:
                    return self._backups(args, p, quem)
                except ErroAcao as x:
                    return Resultado(1, f"ERRO: {x}")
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

    # ---- backups (demonstração: um arquivo JSON no lugar das pastas de backup) ----------------
    RESUMO = {"esus": "HTTPS próprio: não; porta 8080", "sais": "HTTPS próprio: não; porta 3000",
              "sentinela": "versão 1.2.1; sistemas: esus.exemplo.gov.br; 2 agente(s); 3 bloqueio(s); 1 conta(s) do painel"}

    def _bk_ler(self):
        try:
            with open(self._c("backups-simulados.json"), encoding="utf-8") as f:
                return json.load(f)
        except (OSError, ValueError):
            return {"itens": [{"tipo": "esus", "nome": "original", "data": "01/12/2026 09:00:00", "motivo": "deteccao",
                               "original": True, "resumo": "HTTPS próprio: sim; porta 443", "origem": ""},
                              {"tipo": "esus", "nome": "20261204-080000-deteccao", "data": "04/12/2026 08:00:00",
                               "motivo": "deteccao", "original": False, "resumo": "HTTPS próprio: sim; porta 443", "origem": ""}],
                    "restauracao": None}

    def _bk_gravar(self, d):
        with open(self._c("backups-simulados.json"), "w", encoding="utf-8", newline="\n") as f:
            json.dump(d, f, ensure_ascii=False)

    def _bk_novo(self, d, tipo, motivo, resumo=None, origem=""):
        nome = time.strftime("%Y%m%d-%H%M%S", hora.local()) + f"-{motivo}"
        while any(i["tipo"] == tipo and i["nome"] == nome for i in d["itens"]):
            nome += "-1"
        d["itens"].append({"tipo": tipo, "nome": nome, "data": time.strftime("%d/%m/%Y %H:%M:%S", hora.local()),
                           "motivo": motivo, "original": False, "resumo": resumo or self.RESUMO[tipo], "origem": origem})
        return nome

    def _backups(self, a, p, quem):
        d = self._bk_ler()
        if a[1] == "listar":
            linhas = ["ITEM " + json.dumps(i) for i in sorted(d["itens"], key=lambda i: (i["tipo"], not i["original"], i["nome"]))]
            if d.get("restauracao"):
                linhas.append("RESTAURACAO " + json.dumps(d["restauracao"]))
            return Resultado(0, "\n".join(linhas))
        if a[1] == "guardar":
            nome = self._bk_novo(d, a[2], "manual")
            self._bk_gravar(d)
            self._log(quem, "backup-guardado", "", f"{a[2]} {nome}")
            return Resultado(0, f"OK: configuração guardada ({nome})")
        if a[1] == "restaurar":
            if not any(i["tipo"] == a[2] and i["nome"] == a[3] for i in d["itens"]):
                raise ErroAcao(f"backup não encontrado: {a[2]} {a[3]}")
            antes = self._bk_novo(d, a[2], "antes-de-reverter" if a[2] != "sentinela" else "antes-de-restaurar")
            if a[2] == "sentinela":
                d["restauracao"] = {"estado": "ok", "quando": time.strftime("%d/%m/%Y %H:%M:%S", hora.local()), "nome": a[3],
                                    "mensagem": f"Sentinela restaurado. Para desfazer, restaure o backup {antes}."}
            self._bk_gravar(d)
            self._log(quem, "backup-restaurado", "", f"{a[2]} {a[3]}")
            return Resultado(0, f"OK: {a[2]} restaurado ({a[3]})")
        if a[1] == "exportar":
            self._bk_novo(d, "sentinela", "migracao")
            self._bk_gravar(d)
            corpo = json.dumps({"senha": hashlib.sha256(p["senha"].encode()).hexdigest(), "servidor": "demonstracao"}).encode()
            r = Resultado(0, "OK: pacote de migração criado.")
            r.arquivo = PACOTE_CABECALHO + corpo
            return r
        if a[1] == "importar":
            try:
                m = json.loads(p["pacote"][len(PACOTE_CABECALHO):].decode())
            except ValueError:
                raise ErroAcao("pacote incompleto")
            if m.get("senha") != hashlib.sha256(p["senha"].encode()).hexdigest():
                raise ErroAcao("senha errada ou pacote alterado")
            nome = self._bk_novo(d, "sentinela", "importado", origem=m.get("servidor", ""))
            self._bk_gravar(d)
            return self._backups(["backups", "restaurar", "sentinela", nome], p, quem)
        raise ErroAcao("ação desconhecida")

    # ---- e-SUS e SAIS deste servidor (demonstração: um arquivo no lugar da detecção) ----------
    def _sistemas(self, a, quem, _adm):
        arq = self._c("sistemas-detectados.env")
        try:
            with open(arq, encoding="utf-8") as f:
                txt = f.read()
        except OSError:
            txt = "ESUS_ENCONTRADO=0\nSAIS_ENCONTRADO=0\n"
        if a[1] == "detectar":
            return txt
        pre = a[2].upper()
        v = dict(l.split("=", 1) for l in txt.splitlines() if "=" in l)
        if v.get(f"{pre}_ENCONTRADO") != "1":
            raise ErroAcao(f"{a[2]} não encontrado neste servidor")
        orig = self._c(f"sistemas-detectados-{a[2]}-original.env")
        if a[1] == "ajustar":
            if not os.path.isfile(orig):
                with open(orig, "w", encoding="utf-8", newline="\n") as f:
                    f.write("".join(f"{k}={x}\n" for k, x in v.items() if k.startswith(pre + "_")))
            v.update({f"{pre}_SSL": "0", f"{pre}_PORTA": v.get(f"{pre}_PORTA_PROXY", ""), f"{pre}_PRONTO": "1", f"{pre}_AJUSTADO": "1"})
        else:
            with open(orig, encoding="utf-8") as f:
                v.update(dict(l.split("=", 1) for l in f.read().splitlines() if "=" in l))
            v[f"{pre}_AJUSTADO"] = "0"
        with open(arq, "w", encoding="utf-8", newline="\n") as f:
            f.write("".join(f"{k}={x}\n" for k, x in v.items()))
        self._log(quem, f"sistemas-{a[1]}", "", a[2])
        return f"OK: {a[2]} {'ajustado' if a[1] == 'ajustar' else 'revertido'} (demonstração)."

    def _liberar(self, a, quem, _adm):
        ip, zona, com = a[1], self._zona_cli(a[2]), a[3]
        t = self._sem(self._ler("zonas.conf"), ip)
        t += f"{ip:<22} {zona};   # {time.strftime('%d/%m/%Y', hora.local())} {quem}: {com}\n"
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
            with open(os.path.join(self.conf, "ips-liberados.conf"), encoding="utf-8") as f:
                interna = f.read()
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
        item = {"ip": ip, "motivo": motivo, "expira": int(hora.agora()) + SEGUNDOS[exp] if exp else 0}
        t = self._sem(self._ler(self.blq), ip) + listas.linha_conf(item, "1", quem) + "\n"
        self._gravar(self.blq, t)
        self._log_cli(quem, "bloquear", ip, motivo)
        return f"OK: bloquear {ip} aplicado e nginx recarregado. (demonstração)"

    def _remover(self, a, quem, _adm):
        ip = a[1]
        z, b = self._ler("zonas.conf"), self._ler(self.blq)
        if "--so-zona" in a:
            if not self._tem(z, ip):
                raise ErroAcao(f"{ip} não está em nenhuma zona")
            self._gravar("zonas.conf", self._sem(z, ip))
            self._log_cli(quem, "remover", ip, "só da zona")
            return f"OK: remover {ip} aplicado e nginx recarregado. (demonstração)"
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
                ig += f"{ip:<22} # {time.strftime('%d/%m/%Y %H:%M', hora.local())} {quem}: era: {antes['motivo'][:80]}\n"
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
            self._gravar("agentes.conf", t + f"{un:<14} {tok}   # criado em {time.strftime('%d/%m/%Y %H:%M', hora.local())} por {quem}\n")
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

    # ---- configuração pelo painel (demonstração: valida com o gerador de verdade) ------------
    def _c(self, n):
        return os.path.join(self.conf, n)

    def _ler_env(self, arq):
        d = {}
        try:
            with open(arq, encoding="utf-8") as f:
                for l in f:
                    m = re.match(r"^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$", l.rstrip("\r\n"))
                    if m:
                        d[m.group(1)] = m.group(2).strip().strip('"')
        except OSError:
            pass
        return d

    def _pendente(self):
        try:
            with open(self._c("config-pendente.json"), encoding="utf-8") as f:
                return json.load(f)
        except (OSError, ValueError):
            return None

    def _vencer_pendente(self):
        """Faz o papel do temporizador do servidor: passou do prazo sem confirmar, volta."""
        p = self._pendente()
        if p and hora.agora() >= p["ate"]:
            self._restaurar(p["id"], "automático")

    def _restaurar(self, ident, quem):
        h = self._c(os.path.join("config-historico", f"painel-{ident}.env"))
        if not os.path.isfile(h):
            raise ErroAcao(f"versão {ident} não encontrada no histórico")
        with open(h, encoding="utf-8") as f:
            t = f.read()
        if t.strip():
            with open(self._c("painel.env"), "w", encoding="utf-8", newline="\n") as f:
                f.write(t)
        elif os.path.exists(self._c("painel.env")):
            os.remove(self._c("painel.env"))
        saida = self._gerar(self._c("painel.env") if t.strip() else None)
        if saida:
            self._instalar_demo(saida)
        p = self._pendente()
        if p and p["id"] == ident:
            os.remove(self._c("config-pendente.json"))
        self._log(quem, "config-revertida", ident)

    @staticmethod
    def _bash():
        for b in (r"C:\Program Files\Git\bin\bash.exe", "/bin/bash", "/usr/bin/bash"):
            if os.path.isfile(b):
                return b
        return shutil.which("bash") if os.name != "nt" else None

    @staticmethod
    def _gerador():
        raiz = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        if os.name == "nt":
            ps = shutil.which("powershell.exe") or shutil.which("powershell")
            if ps and os.path.isfile(os.path.join(raiz, "gerar.ps1")):
                return ([ps, "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", "./gerar.ps1"], "gerar.ps1")
        bash = Simulado._bash()
        if bash and os.path.isfile(os.path.join(raiz, "gerar.sh")):
            return ([bash, "./gerar.sh"], "gerar.sh")
        return None

    def _gerar(self, painel_env):
        """Roda o gerador do projeto (se houver) com o .env da demonstração + painel.env; devolve a
        pasta saida/linux/acesso-restrito ou None (sem gerador). ErroAcao se a configuração não passar."""
        raiz = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        g = self._gerador()
        if not g:
            return None
        cmd, script = g
        tmp = tempfile.mkdtemp(prefix="sentinela-demo-")
        for i in (script, "templates", "scripts", "VERSION", "versoes-seguras.conf"):
            o = os.path.join(raiz, i)
            (shutil.copytree if os.path.isdir(o) else shutil.copy)(o, os.path.join(tmp, i))
        p_env = painel_env or os.path.join(tmp, "nenhum.env")
        s_env = self._c("sentinela.env")
        if script == "gerar.sh":
            p_env = p_env.replace("\\", "/")
            s_env = s_env.replace("\\", "/")
        env = dict(os.environ, AR_PAINEL_ENV=p_env)
        try:
            r = subprocess.run(cmd + [s_env], cwd=tmp, env=env,
                               capture_output=True, timeout=180, stdin=subprocess.DEVNULL)
        except Exception:
            shutil.rmtree(tmp, ignore_errors=True)
            raise
        if r.returncode != 0:
            msg = next((l[6:] for l in (r.stdout + r.stderr).decode("utf-8", "replace").splitlines() if l.startswith("ERRO:")),
                       "o gerador recusou a configuração")
            shutil.rmtree(tmp, ignore_errors=True)
            raise ErroAcao(f"a configuração não passou na validação: {msg}")
        self._tmp = tmp
        return os.path.join(tmp, "saida", "linux", "acesso-restrito")

    def _instalar_demo(self, saida):
        """Copia o que o gerador produziu para a pasta da demonstração (como a instalação faz)."""
        for d in ("sistemas", "clientes"):
            shutil.rmtree(self._c(d), ignore_errors=True)
            if os.path.isdir(os.path.join(saida, d)):
                shutil.copytree(os.path.join(saida, d), self._c(d))
        for f in ("comum.conf", "ips-liberados.conf", "portas-sistemas.conf"):
            if os.path.isfile(os.path.join(saida, f)):
                shutil.copy(os.path.join(saida, f), self._c(f))
        for f in os.listdir(os.path.join(saida, "listas")):   # listas novas (ex.: bloqueio de um cliente novo)
            if not os.path.exists(self._a(f)):
                shutil.copy(os.path.join(saida, "listas", f), self._a(f))
        shutil.rmtree(getattr(self, "_tmp", ""), ignore_errors=True)

    def _config(self, a, p, quem):
        sub = a[1]
        if sub == "mostrar":
            b = self._ler_env(self._c("sentinela.env"))
            v = {**b, **self._ler_env(self._c("painel.env"))}
            ok = lambda k: RX_CHAVE_CONFIG.match(k) and not RX_FORA_CONFIG.match(k)   # noqa: E731
            return ("".join(f"{k}={v[k]}\n" for k in sorted(v) if ok(k))
                    + "".join(f"#ENV {k}={b[k]}\n" for k in sorted(b) if ok(k)))
        if sub == "situacao":
            pe = self._pendente()
            return (f"PENDENTE {pe['id']}\nATE {pe['ate']}\n" if pe else "NADA PENDENTE\n") + "GERADOR demonstração\n"
        if sub == "aplicar":
            if self._pendente():
                raise ErroAcao("há uma configuração esperando confirmação; confirme ou reverta antes")
            texto = conteudo_config(p.get("conteudo", ""))
            fd, novo = tempfile.mkstemp(suffix=".env")
            with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
                f.write(texto)
            try:
                saida = self._gerar(novo)
            finally:
                os.remove(novo)
            ident = time.strftime("%Y%m%d%H%M%S", hora.local())
            while os.path.exists(self._c(os.path.join("config-historico", f"painel-{ident}.env"))):
                time.sleep(1)
                ident = time.strftime("%Y%m%d%H%M%S", hora.local())
            os.makedirs(self._c("config-historico"), exist_ok=True)
            if os.path.isfile(self._c("painel.env")):
                with open(self._c("painel.env"), encoding="utf-8") as f:
                    anterior = f.read()
            else:
                anterior = ""
            with open(self._c(os.path.join("config-historico", f"painel-{ident}.env")), "w", encoding="utf-8", newline="\n") as f:
                f.write(anterior)
            with open(self._c("painel.env"), "w", encoding="utf-8", newline="\n") as f:
                f.write(f"# Configuração feita pelo painel administrativo (demonstração)\n# {time.strftime('%d/%m/%Y %H:%M:%S', hora.local())} por {quem}\n" + texto)
            if saida:
                self._instalar_demo(saida)
            self._log(quem, "config-aplicada", ident)
            r = ""
            if "--confirmar-em" in a:
                ate = int(hora.agora()) + int(a[a.index("--confirmar-em") + 1])
                with open(self._c("config-pendente.json"), "w", encoding="utf-8") as f:
                    json.dump({"id": ident, "ate": ate}, f)
                r = f"PENDENTE {ident} {ate}\n"
            return r + f"OK: configuração aplicada ({ident}). (demonstração)"
        if sub == "confirmar":
            pe = self._pendente()
            if not pe:
                raise ErroAcao("nenhuma configuração esperando confirmação")
            if pe["id"] != a[2]:
                raise ErroAcao(f"a configuração esperando confirmação é a {pe['id']}")
            os.remove(self._c("config-pendente.json"))
            self._log(quem, "config-confirmada", a[2])
            return f"OK: configuração {a[2]} mantida."
        if sub == "reverter":
            self._restaurar(a[2], quem)
            return f"OK: configuração anterior à {a[2]} restaurada."
        raise ErroAcao("subcomando desconhecido")

    def _saude(self, a, quem, _adm):
        """Como a ferramenta: uma linha [OK|AVISO|ERRO] por verificação. PAINEL_DEMO_SAUDE=aviso|erro
        simula problemas (para ver a faixa amarela/vermelha)."""
        modo = os.environ.get("PAINEL_DEMO_SAUDE", "")
        linhas = ["[OK] Sentinela Lite 1.2.1 (demonstração)", "[OK] configuração do nginx válida", "[OK] nginx em execução",
                  "[OK] diagnóstico diário em dia", "[OK] nginx sem vulnerabilidades conhecidas (diagnóstico diário)"]
        for d in ("esus.itabuna.exemplo", "esus.ilheus.exemplo"):
            linhas.append(f"[OK] certificado de {d} válido por 63 dias")
            linhas.append(f"[OK] sistema de {d} responde (http://127.0.0.1:8080, HTTP 200)")
        if modo in ("aviso", "erro"):
            linhas.append("[AVISO] certificado de relatorios.itabuna.exemplo vence em 21 dias")
        if modo == "erro":
            linhas.append("[ERRO] sistema de esus.ilheus.exemplo NÃO responde em http://192.168.20.10:8080 (serviço parado?)")
        pe = self._pendente()
        if pe:
            linhas.append(f"[AVISO] alteração da configuração esperando confirmação até "
                          f"{time.strftime('%H:%M', hora.local(pe['ate']))}: sem confirmar, volta sozinha")
        linhas += ["[OK] relógio sincronizado (NTP)", "[OK] espaço livre em /var: 18240 MB"]
        return "\n".join(linhas)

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


ENV_DEMONSTRACAO = """# .env da demonstração (o básico da instalação; o painel grava o painel.env por cima)
IPS_LIBERADOS=192.168.10.0/24
LETSENCRYPT_EMAIL=ti@servidor.exemplo
TITULO=Segurança
SUBTITULO=Acesso restrito aos sistemas internos
ORG_NOME=Consórcio de Saúde (demonstração)
ORG_SETOR=Tecnologia da Informação
RESPONSAVEL=
OUVINTE=1
CLIENTES=ITABUNA,ILHEUS
ITABUNA_NOME=Prefeitura Municipal de Itabuna
ITABUNA_IPS_LIBERADOS=198.51.100.128/28
ILHEUS_NOME=Prefeitura Municipal de Ilhéus
ILHEUS_IPS_LIBERADOS=203.0.113.40
SISTEMAS=ESUSITA,ESUSILH,RELATORIOS,SITE
ESUSITA_ATIVO=1
ESUSITA_NOME=e-SUS PEC Itabuna
ESUSITA_DOMINIO=esus.itabuna.exemplo
ESUSITA_UPSTREAM=http://192.168.10.20:8080
ESUSITA_ROTAS_RESTRITAS=/reset
ESUSITA_PROTEGER_GRAPHQL_RESET=1
ESUSITA_ZONAS=TODAS
ESUSITA_CLIENTE=ITABUNA
ESUSILH_ATIVO=1
ESUSILH_NOME=e-SUS PEC Ilhéus
ESUSILH_DOMINIO=esus.ilheus.exemplo
ESUSILH_UPSTREAM=http://192.168.10.30:8080
ESUSILH_ROTAS_RESTRITAS=/reset
ESUSILH_ZONAS=TODAS
ESUSILH_CLIENTE=ILHEUS
ESUSILH_PORTA=9443
RELATORIOS_ATIVO=1
RELATORIOS_NOME=Relatórios regionais
RELATORIOS_DOMINIO=relatorios.exemplo
RELATORIOS_UPSTREAM=http://192.168.10.21:80
RELATORIOS_ZONAS=SECRETARIA
SITE_ATIVO=1
SITE_NOME=Portal
SITE_DOMINIO=portal.exemplo
SITE_UPSTREAM=http://192.168.10.22:80
SITE_ZONAS=
"""


def garantir_env_demonstracao(conf_dir):
    arq = os.path.join(conf_dir, "sentinela.env")
    if not os.path.isfile(arq):
        with open(arq, "w", encoding="utf-8", newline="\n") as f:
            f.write(ENV_DEMONSTRACAO)


def criar_demonstracao(conf_dir, agora=None):
    """Pasta de teste parecida com um servidor que atende dois municípios (IPs de documentação)."""
    agora = int(hora.agora() if agora is None else agora)
    l = os.path.join(conf_dir, "listas")
    for p in (l, os.path.join(conf_dir, "sistemas"), os.path.join(conf_dir, "clientes")):
        os.makedirs(p, exist_ok=True)
    d = lambda s: time.strftime("%d/%m/%Y %H:%M", hora.local(agora - s))   # noqa: E731
    dd = lambda s: time.strftime("%d/%m/%Y", hora.local(agora - s))         # noqa: E731
    fim = lambda s: f"[expira {time.strftime('%d/%m/%Y %H:%M', hora.local(agora + s))} exp={agora + s}]"   # noqa: E731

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
        f"{time.strftime('%d/%m/%Y %H:%M:%S', hora.local(agora - s))}\t{q}\t{a}\t{ip}\t{m}\n" for s, q, a, ip, m in log)
    for arq, t in arqs.items():
        with open(arq, "w", encoding="utf-8", newline="\n") as f:
            f.write(t)
    garantir_env_demonstracao(conf_dir)
