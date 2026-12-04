"""Comandos do servidor para o painel (rodados como root/Administrador, ou pela conta do
painel). A senha nunca vai na linha de comando: é perguntada (sem eco) ou lida da entrada
padrão (--senha-stdin, para instalador e automação).

  servir                         inicia o painel (o serviço chama isto)
  setup [--arquivo F]            chave de instalação (uso único, 24 h) para criar o administrador
                                 pelo navegador, na tela /setup; só sem administrador. Gerar de novo
                                 invalida a anterior. --arquivo F grava CHAVE=... em F (instalador)
  criar-admin [--login L]        cria o administrador único (recusa se já existir)
  criar-admin --gerar            o mesmo, com uma senha PROVISÓRIA gerada (mostrada uma vez;
                                 troca obrigatória no primeiro acesso). --arquivo F grava em F
  redefinir-senha [--gerar]      senha nova (ou provisória gerada); encerra todas as sessões
  redefinir-2fa                  apaga o 2FA (perdeu o celular / desligar)
  desbloquear                    zera as esperas de login
  mostrar                        login (mascarado), 2FA, último acesso
  conferir-auditoria             confere a cadeia da auditoria (código 1 se quebrada)"""
import getpass
import os
import sys

from . import auditoria, contas, hora, identidade, setup
from .banco import Banco
from .web import Config, servir


def _quem():
    u = os.environ.get("SUDO_USER") or os.environ.get("USERNAME") or ""
    if not u:
        try:
            u = getpass.getuser()
        except Exception:
            u = "?"
    return "servidor:" + u


def _senha(args, confirmar=True):
    if "--senha-stdin" in args:
        s = sys.stdin.readline().rstrip("\r\n")
        return s
    s = getpass.getpass("Senha (mínimo 12 caracteres): ")
    if confirmar and getpass.getpass("Repita a senha: ") != s:
        raise contas.ErroConta("as duas senhas não são iguais")
    return s


def _mostrar_provisoria(login, senha, args):
    """A senha provisória aparece UMA vez (ou vai para o arquivo pedido pelo instalador gráfico)."""
    if "--arquivo" in args:
        arq = args[args.index("--arquivo") + 1]
        fd = os.open(arq, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(f"LOGIN={login}\nSENHA={senha}\n")
        return
    print(f"LOGIN: {login}")
    print(f"SENHA PROVISÓRIA: {senha}")
    print("ANOTE AGORA: ela não será mostrada de novo. No primeiro acesso, o painel pede uma senha nova.")


def principal(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if not argv or argv[0] in ("-h", "--help", "ajuda"):
        print(__doc__)
        return 0
    cmd, args = argv[0], argv[1:]
    cfg = Config()
    if cmd == "servir":
        servir(cfg)
        return 0
    b = Banco(os.path.join(cfg.dados, "painel.db"))
    try:
        if cmd == "setup":
            contas.recusar_se_ja_existe(b)
            chave = setup.gerar(cfg.dados)
            if "--arquivo" in args:
                arq = args[args.index("--arquivo") + 1]
                fd = os.open(arq, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                with os.fdopen(fd, "w", encoding="utf-8") as f:
                    f.write(f"CHAVE={chave}\n")
            else:
                ate = hora.texto(hora.agora() + setup.VALIDADE, "%d/%m/%Y %H:%M")
                print(f"CHAVE DE INSTALAÇÃO: {chave}")
                print(f"Vale até {ate} (24 horas, horário de Brasília) e uma única vez. Abra o painel no endereço")
                print(f"  http://<IP deste servidor>:<porta do painel>/setup#chave={chave}")
                print("(ou abra /setup e digite a chave) e crie o administrador. Gerar outra invalida esta.")
                print("Venceu? Gere outra com este mesmo comando.")
        elif cmd == "criar-admin":
            login = args[args.index("--login") + 1] if "--login" in args else ""
            contas.recusar_se_ja_existe(b)   # antes de perguntar qualquer coisa
            if not login:
                login = ("" if "--senha-stdin" in args else input("Login do administrador do painel [admin]: ").strip()) or "admin"
            tipo, norm, prob = identidade.normalizar(login)
            if prob:
                raise contas.ErroConta(prob)
            gerar = "--gerar" in args
            senha = contas.gerar_senha() if gerar else _senha(args)
            contas.criar_admin(b, login, senha, _quem(), provisoria=gerar)
            rotulo = identidade.mascarar(tipo, norm) if tipo != "nome" else norm
            print(f"OK: administrador criado (login: {rotulo}).")
            if gerar:
                _mostrar_provisoria(rotulo, senha, args)
        elif cmd == "redefinir-senha":
            gerar = "--gerar" in args
            senha = contas.gerar_senha() if gerar else _senha(args)
            contas.redefinir_senha(b, senha, _quem(), provisoria=gerar)
            print("OK: senha redefinida; todas as sessões foram encerradas.")
            if gerar:
                a = contas.admin(b)
                _mostrar_provisoria(a["login"] if a["login_tipo"] == "nome" else identidade.mascarar(a["login_tipo"], a["login"]), senha, args)
        elif cmd == "redefinir-2fa":
            contas.redefinir_2fa(b, _quem())
            print("OK: verificação em duas etapas apagada. Para ligar de novo: Minha conta, no painel (só pela rede interna).")
        elif cmd == "desbloquear":
            n = contas.desbloquear(b, _quem())
            print(f"OK: {n} espera(s) de login zerada(s).")
        elif cmd == "mostrar":
            a = contas.admin(b)
            if not a:
                print("Painel sem administrador. Crie com: acesso-restrito painel criar-admin")
                return 1
            ok, msg = auditoria.conferir(b)
            print(f"Login:        {identidade.mascarar(a['login_tipo'], a['login']) if a['login_tipo'] != 'nome' else a['login']} ({a['login_tipo']})")
            print(f"2FA:          {'cadastrado' if a['totp_segredo_cifrado'] else 'desligado'}")
            from .paginas import data
            print(f"Último acesso: {data(a['ultimo_login'])} de {a['ultimo_ip'] or '-'}")
            print(f"Auditoria:    {msg}")
        elif cmd == "conferir-auditoria":
            ok, msg = auditoria.conferir(b)
            print(msg)
            return 0 if ok else 1
        else:
            print(f"Comando desconhecido: {cmd}\n{__doc__}")
            return 2
    except contas.ErroConta as x:
        print(f"ERRO: {x}", file=sys.stderr)
        return 1
    return 0
