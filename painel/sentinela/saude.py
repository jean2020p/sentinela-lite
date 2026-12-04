"""Saúde do sistema: "está operando normalmente?".

Junta duas fontes:
- a ferramenta (acesso-restrito saude, com privilégio): nginx, certificados, sistemas
  respondendo, firewall, ouvinte, relógio, disco, lista de países, configuração pendente e o
  resultado do diagnóstico diário (o que precisa de internet);
- o próprio painel: agentes, configuração que voltou sozinha, rascunho não aplicado.

A verificação da ferramenta roda em segundo plano (no máximo a cada INTERVALO segundos) e
fica guardada: nenhuma página espera por ela.
"""
import re
import threading
import time

from . import hora

OK, AVISO, ERRO = 0, 1, 2
NIVEIS = {"OK": OK, "AVISO": AVISO, "ERRO": ERRO}
INTERVALO = 60          # segundos entre verificações da ferramenta
RX_LINHA = re.compile(r"^\s*\[(OK|AVISO|ERRO)\]\s+(.+?)\s*$")

# assunto de cada linha (para agrupar na tela) e o que fazer quando não está OK
AREAS = [
    ("Proxy (nginx)", r"nginx|Sentinela Lite|confinad|recarga graciosa|vers[ãa]o instalada"),
    ("Certificados (HTTPS)", r"certificado"),
    ("Sistemas", r"sistema de "),
    ("Firewall e portas", r"firewall|porta interna|portas internas|IPS_GESTAO"),
    ("Agentes das UBS", r"ouvinte|tokens dos agentes|[Aa]gente"),
    ("Bloqueio por país", r"pa[íi]s"),
    ("Configuração", r"configura[çc][ãa]o (esperando|voltou)"),
    ("Servidor", r"rel[óo]gio|espa[çc]o|python|antiv[íi]rus|pol[íi]tica de execu|diagn[óo]stico di[áa]rio|atualiza[çc][ãa]o autom"),
]


def area(texto):
    for nome, rx in AREAS:
        if re.search(rx, texto, re.I):
            return nome
    return "Outros"


def ler(saida):
    """Saída da ferramenta -> [(nivel, texto)]."""
    itens = []
    for linha in (saida or "").splitlines():
        m = RX_LINHA.match(linha)
        if m:
            itens.append((NIVEIS[m.group(1)], m.group(2)))
    return itens


class Saude:
    def __init__(self, executor):
        self.executor = executor
        self.trava = threading.Lock()
        self.itens = None        # None = ainda não verificou
        self.quando = 0
        self.falha = ""          # a ferramenta não respondeu (sudo, não instalada...)
        self.rodando = False

    def verificar(self):
        """Roda a ferramenta agora (bloqueia). Usado pela thread e pelo "Verificar agora"."""
        try:
            r = self.executor.executar("saude", {}, quem="painel/saude")
            itens, falha = ler(r.saida), ""
            if not itens:
                falha = r.mensagem() if not r.ok else "a ferramenta não respondeu à verificação (versão antiga?)"
        except Exception as x:   # nunca derruba a página por causa da verificação
            itens, falha = [], f"falha ao verificar: {x}"
        with self.trava:
            self.itens, self.falha, self.quando, self.rodando = itens, falha, hora.agora(), False

    def obter(self):
        """(itens, quando, falha) do cache; dispara nova verificação em segundo plano se venceu."""
        with self.trava:
            vencida = hora.agora() - self.quando > INTERVALO
            if vencida and not self.rodando:
                self.rodando = True
                threading.Thread(target=self.verificar, daemon=True).start()
            return self.itens, self.quando, self.falha


def itens_painel(srv, agora=None):
    """Verificações que o próprio painel faz (sem privilégio)."""
    agora = agora or hora.agora()
    itens = []
    for a in srv.agentes():
        if a["situacao"] == "Problema":
            itens.append((ERRO, f'agente {a["unidade"]} com problema: {a["problema"]}'))
        elif a["situacao"] in ("Atrasado", "Sem sinal"):
            itens.append((AVISO, f'agente {a["unidade"]} {a["situacao"].lower()} (último sinal {a["ha"]})'))
    for alt in srv.alteracoes(200):
        if alt["acao"] == "config-revertida":
            try:
                t = hora.de_local(time.strptime(alt["quando"][:19], "%d/%m/%Y %H:%M:%S"))
            except ValueError:
                continue
            if agora - t < 86400:
                itens.append((AVISO, f'a configuração voltou sozinha às {alt["quando"][11:16]} de {alt["quando"][:5]} '
                                     f'(não foi confirmada a tempo): refaça a alteração e confirme'))
            break
        if alt["acao"] in ("config-aplicada", "config-confirmada"):
            break
    return itens


def estado(itens, falha=""):
    """(nivel, erros, avisos) do conjunto."""
    erros = sum(1 for n, _ in itens if n == ERRO)
    avisos = sum(1 for n, _ in itens if n == AVISO) + (1 if falha else 0)
    return (ERRO if erros else AVISO if avisos else OK), erros, avisos


def ha_quanto(quando, agora=None):
    s = int((agora or hora.agora()) - quando)
    if s < 60:
        return "agora há pouco"
    if s < 3600:
        return f"há {s // 60} min"
    return f"há {s // 3600} h"
