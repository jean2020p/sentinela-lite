"""Painel administrativo do Sentinela Lite (só biblioteca padrão do Python 3.8+).

Módulos:
  banco       SQLite com migrações versionadas (PRAGMA user_version)
  senhas      hash scrypt, senhas comuns recusadas, comparação em tempo constante
  totp        códigos do aplicativo autenticador (RFC 6238) e códigos de recuperação
  cifra       cifra autenticada do segredo do 2FA (chave em arquivo próprio)
  identidade  login: nome livre, CPF (dígitos verificadores) ou e-mail; máscaras (LGPD)
  auditoria   registro só de inserção, encadeado por hash
  contas      administrador único (master), login, esperas por login + IP, sessões
  web         servidor HTTP (atrás do nginx), páginas, CSRF, CSP
  telas       telas administrativas: visão geral, consultar IP, exceções, bloqueios, agentes,
              registros, sistemas, diagnóstico
  servidor    leitura das listas da proxy (zonas, bloqueios, agentes, eventos)
  executor    ações pela ferramenta acesso-restrito (lista fechada); PAINEL_EXECUTOR=simulado
              para demonstração/desenvolvimento, sem nginx
  listas      importar/exportar listas (JSON, CSV, texto)
  cli         comandos do servidor: criar-admin, redefinir-senha, redefinir-2fa...
"""
VERSAO_ESQUEMA = 1
