#!/bin/sh
# Chamado pelo apt depois de instalar pacotes (DPkg::Post-Invoke).
# Se o binário do nginx foi trocado por uma atualização e o processo em
# execução ainda é o antigo, valida a configuração e reinicia o nginx.
# Se "nginx -t" falhar, mantém o processo antigo rodando e registra o erro.
pid="$(systemctl show -p MainPID --value nginx 2>/dev/null)"
[ -n "$pid" ] && [ "$pid" != 0 ] || exit 0
exe="$(readlink "/proc/$pid/exe" 2>/dev/null)" || exit 0
case "$exe" in *"(deleted)"*) ;; *) exit 0 ;; esac   # binário não mudou

nova="$(nginx -v 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')"
if erro="$(nginx -t 2>&1)"; then
  systemctl restart nginx \
    && logger -t nginx-acesso-restrito "nginx atualizado para $nova e reiniciado." \
    || logger -p user.err -t nginx-acesso-restrito "nginx atualizado para $nova, mas o reinício falhou."
else
  logger -p user.err -t nginx-acesso-restrito "nginx atualizado para $nova, mas 'nginx -t' falhou; o processo antigo continua: $erro"
fi
exit 0
