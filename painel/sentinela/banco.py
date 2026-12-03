"""Banco do painel (SQLite): administrador, sessões, esperas de login, auditoria e
versões da configuração. Modo WAL, chaves estrangeiras ligadas e migrações versionadas
(PRAGMA user_version): cada migração roda uma vez, em ordem, dentro de uma transação.

Os dados das listas (zonas, bloqueios, agentes) NÃO ficam aqui: continuam nos arquivos
de sempre, para não haver duas fontes de verdade."""
import os
import sqlite3
import threading

MIGRACOES = [
    # 1: esquema inicial
    """
    CREATE TABLE usuarios (
      id INTEGER PRIMARY KEY,
      login TEXT NOT NULL COLLATE NOCASE,
      login_tipo TEXT NOT NULL CHECK (login_tipo IN ('nome','cpf','email')),
      senha_hash TEXT NOT NULL,
      papel TEXT NOT NULL DEFAULT 'master' CHECK (papel IN ('master')),
      totp_segredo_cifrado BLOB,
      totp_ultimo_passo INTEGER,
      ativo INTEGER NOT NULL DEFAULT 1,
      senha_trocada_em INTEGER,
      criado_em INTEGER NOT NULL,
      ultimo_login INTEGER,
      ultimo_ip TEXT
    );
    CREATE UNIQUE INDEX usuarios_login_unico ON usuarios(login);
    CREATE UNIQUE INDEX usuarios_um_master ON usuarios(papel) WHERE papel = 'master';
    CREATE TABLE esperas_login (
      login TEXT NOT NULL, ip TEXT NOT NULL, falhas INTEGER NOT NULL DEFAULT 0, ate INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (login, ip)
    );
    CREATE TABLE codigos_recuperacao (
      usuario_id INTEGER NOT NULL REFERENCES usuarios(id) ON DELETE CASCADE,
      hash TEXT NOT NULL, usado_em INTEGER
    );
    CREATE TABLE sessoes (
      token_hash TEXT PRIMARY KEY,
      usuario_id INTEGER NOT NULL REFERENCES usuarios(id) ON DELETE CASCADE,
      csrf TEXT NOT NULL,
      ip TEXT, navegador TEXT,
      criada_em INTEGER NOT NULL, ultima_atividade INTEGER NOT NULL,
      etapa TEXT NOT NULL DEFAULT 'ok' CHECK (etapa IN ('ok','2fa','cadastro2fa')),
      elevada_ate INTEGER NOT NULL DEFAULT 0,
      totp_pendente BLOB                        -- segredo do 2FA em cadastro (cifrado), só nesta sessão
    );
    CREATE TABLE tentativas_login (ip TEXT, login TEXT, quando INTEGER NOT NULL, ok INTEGER NOT NULL, motivo TEXT);
    CREATE INDEX tentativas_quando ON tentativas_login(quando);
    CREATE TABLE ajustes (chave TEXT PRIMARY KEY, valor TEXT NOT NULL);
    CREATE TABLE config_versoes (
      id INTEGER PRIMARY KEY, criada_em INTEGER NOT NULL, autor TEXT NOT NULL,
      origem TEXT NOT NULL CHECK (origem IN ('importada','painel','servidor','reversao')),
      conteudo TEXT NOT NULL, hash TEXT NOT NULL,
      situacao TEXT NOT NULL CHECK (situacao IN ('rascunho','aplicada','recusada','revertida','substituida')),
      aplicada_em INTEGER, confirmar_ate INTEGER, resultado TEXT, nota TEXT
    );
    CREATE TABLE auditoria (
      id INTEGER PRIMARY KEY, quando INTEGER NOT NULL, usuario TEXT, ip TEXT,
      acao TEXT NOT NULL, alvo TEXT, detalhes TEXT, resultado TEXT NOT NULL,
      id_requisicao TEXT, hash_anterior TEXT NOT NULL, hash TEXT NOT NULL
    );
    CREATE TRIGGER auditoria_sem_update BEFORE UPDATE ON auditoria
      BEGIN SELECT RAISE(ABORT, 'auditoria só recebe inserções'); END;
    CREATE TRIGGER auditoria_sem_delete BEFORE DELETE ON auditoria WHEN old.quando > strftime('%s','now') - 31536000
      BEGIN SELECT RAISE(ABORT, 'auditoria dentro da retenção (1 ano)'); END;
    """,
    # 2: senha provisória (gerada pelo instalador): troca obrigatória no primeiro acesso
    """
    ALTER TABLE usuarios ADD COLUMN trocar_senha INTEGER NOT NULL DEFAULT 0;
    """,
]


class Banco:
    """Uma conexão por thread (o servidor HTTP atende em várias threads)."""

    def __init__(self, caminho):
        self.caminho = caminho
        self._local = threading.local()
        self.trava_escrita = threading.RLock()   # escritas em sequência (auditoria encadeada); reentrante
        novo = not os.path.exists(caminho)
        if novo:
            d = os.path.dirname(os.path.abspath(caminho))
            os.makedirs(d, exist_ok=True)
            fd = os.open(caminho, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            os.close(fd)
        self.migrar()

    def con(self):
        c = getattr(self._local, "c", None)
        if c is None:
            c = sqlite3.connect(self.caminho, timeout=30, isolation_level=None)
            c.row_factory = sqlite3.Row
            c.execute("PRAGMA foreign_keys = ON")
            c.execute("PRAGMA busy_timeout = 30000")
            self._local.c = c
        return c

    def migrar(self):
        c = self.con()
        c.execute("PRAGMA journal_mode = WAL")
        atual = c.execute("PRAGMA user_version").fetchone()[0]
        if atual > len(MIGRACOES):
            raise RuntimeError(f"o banco do painel é de uma versão mais nova (esquema {atual}); atualize o Sentinela Lite")
        for n in range(atual, len(MIGRACOES)):
            c.execute("BEGIN IMMEDIATE")
            try:
                for comando in _comandos(MIGRACOES[n]):
                    c.execute(comando)
                c.execute(f"PRAGMA user_version = {n + 1}")
                c.execute("COMMIT")
            except Exception:
                c.execute("ROLLBACK")
                raise

    def um(self, sql, *a):
        return self.con().execute(sql, a).fetchone()

    def todos(self, sql, *a):
        return self.con().execute(sql, a).fetchall()

    def exec(self, sql, *a):
        return self.con().execute(sql, a)

    def ajuste(self, chave, padrao=None):
        r = self.um("SELECT valor FROM ajustes WHERE chave = ?", chave)
        return r["valor"] if r else padrao

    def definir_ajuste(self, chave, valor):
        self.exec("INSERT INTO ajustes(chave, valor) VALUES (?, ?) ON CONFLICT(chave) DO UPDATE SET valor = excluded.valor",
                  chave, str(valor))


def _comandos(script):
    """Separa um script em comandos completos (triggers têm ";" por dentro)."""
    atual, saida = "", []
    for linha in script.splitlines(keepends=True):
        atual += linha
        if sqlite3.complete_statement(atual):
            if atual.strip():
                saida.append(atual.strip())
            atual = ""
    if atual.strip():
        saida.append(atual.strip())
    return saida
