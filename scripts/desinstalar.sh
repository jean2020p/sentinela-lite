#!/usr/bin/env bash
# Sentinela Lite - desinstalar no Linux (o mesmo que o desinstalador do Windows).
#
# Uso (como root):
#   sudo acesso-restrito desinstalar [--sim] [--manter-esus] [--original]
#   sudo /var/backups/acesso-restrito/desinstalar.sh [--sim] [--manter-esus] [--original]
#
#   1) guarda a configuração do Sentinela (.env, configuração e contas do painel, zonas,
#      bloqueios, páginas próprias) num backup do Sentinela "desinstalacao";
#   2) remove a proxy (reverter.sh --remover): configuração do nginx, serviços, firewall,
#      confinamento e atualização automática. O e-SUS e o SAIS voltam ao estado original
#      (--manter-esus deixa os dois como estão). Com --original (usado pelo restaurador, linha
#      "estado original"), o /etc/nginx inteiro volta ao de antes da primeira instalação;
#   3) remove o painel (programa, serviço e conta de sistema) e tira a configuração do lugar.
#
# Instalando de novo, tudo começa do zero (configuração inicial e chave de instalação novas).
# Para voltar à configuração de antes: instale e rode  sudo acesso-restrito restaurar
# Os backups (/var/backups/acesso-restrito) NÃO são apagados.
set -uo pipefail
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
. "$DIR/acesso-restrito-backup.sh"
[ "$(id -u)" = 0 ] || { echo "Execute como root:  sudo $0"; exit 1; }

sim=0; extra=(); modo=(--remover)
for a in "$@"; do
  case "$a" in
    --sim) sim=1 ;;
    --manter-esus) extra+=(--manter-esus) ;;
    --original) modo=(--original --confirmar) ;;
    *) echo "Uso: sudo $0 [--sim] [--manter-esus] [--original]"; exit 1 ;;
  esac
done

# --original sem /etc/nginx registrado de antes (o nginx foi instalado pelo próprio Sentinela):
# remove a proxy; o nginx continua instalado (sem nenhum site da proxy)
nota_nginx=""
if [ "${modo[0]}" = --original ] && [ ! -f "$AR_BACKUPS/estado-original/etc-nginx.tgz" ]; then
  modo=(--remover)
  nota_nginx="O nginx não existia antes do Sentinela (foi instalado por ele): continua instalado, sem a proxy. Para tirá-lo: apt remove nginx (ou dnf remove nginx)."
fi
ca="$(ar_caminhos_atuais | head -1)"   # CONF_DIR da instalação
if [ ! -x /usr/local/sbin/acesso-restrito ] && [ ! -f /etc/sentinela-lite/sentinela.env ] && [ ! -d "$ca" ]; then
  echo "O Sentinela Lite não está instalado neste servidor."; exit 1
fi

echo "=============================================================="
echo " Desinstalar o Sentinela Lite"
echo "=============================================================="
echo "Vai REMOVER a proxy deste servidor: configuração do nginx, serviços, firewall,"
echo "tarefas automáticas e o painel administrativo."
if [[ " ${extra[*]:-} " == *" --manter-esus "* ]]; then echo "O e-SUS e o SAIS ficam como estão (--manter-esus)."
else echo "Se a proxy ajustou o e-SUS ou o SAIS, eles voltam exatamente ao estado original."; fi
echo "Antes, a configuração do Sentinela é guardada em $AR_BACKUPS (não é apagado)."
echo
echo "Atenção: sem a proxy, a rota /reset do e-SUS volta a ficar exposta."
if [ "$sim" != 1 ]; then
  [ -t 0 ] || { echo "Para confirmar sem perguntar: $0 --sim"; exit 1; }
  read -r -p "Digite SIM para desinstalar: " r
  [ "$r" = SIM ] || { echo "Cancelado. Nada foi alterado."; exit 1; }
fi

# 1) a configuração do Sentinela vira um backup "desinstalacao" (com o painel ainda no ar: a cópia
#    do banco usa a API de backup do SQLite, consistente). Sem ele gravado, nada é removido.
v="$(sed -n 's/^VERSAO=//p' "$ca/versao.env" 2>/dev/null | head -1)"
bk=""
if [ -f "$DIR/sentinela-backup.py" ]; then
  bk="$(ar_guardar_desinstalacao "$DIR/sentinela-backup.py" "$ca/listas" "$ca/extras" "$v")" || { echo "Nada foi removido."; exit 1; }
  [ -n "$bk" ] && echo "Configuração do Sentinela guardada em: $bk"
fi

# 2) a proxy (e o e-SUS/SAIS de volta ao original)
if ! "$DIR/reverter.sh" "${modo[@]}" "${extra[@]}"; then
  # --original: o /etc/nginx de antes não valida com o nginx atual (ex.: o do Ubuntu, com módulos, trocado
  # pelo oficial na instalação). O reverter já voltou ao estado anterior; aí remove só a proxy.
  if [ "${modo[0]}" = --original ]; then
    nota_nginx="O /etc/nginx de antes do Sentinela não funciona com o nginx atual (veja a mensagem do nginx acima; por exemplo, o nginx foi trocado pelo oficial na instalação): a proxy foi removida e o nginx segue funcionando, sem ela. O /etc/nginx de antes está guardado em $AR_BACKUPS/estado-original/etc-nginx.tgz."
    echo "AVISO: o /etc/nginx de antes não valida com o nginx atual; removendo só a proxy."
    "$DIR/reverter.sh" --remover "${extra[@]}" || { echo "ERRO na remoção da proxy (veja acima). O backup da configuração continua em ${bk:-$AR_BACKUPS}." >&2; exit 1; }
  else
    echo "ERRO na remoção da proxy (veja acima). O backup da configuração continua em ${bk:-$AR_BACKUPS}." >&2; exit 1
  fi
fi

# 3) o painel: programa, serviço (o reverter já o parou) e conta de sistema; o que sobrou de
#    configuração "viva" sai do lugar (a cópia está no backup do passo 1)
systemctl disable --now sentinela-painel.service >/dev/null 2>&1 || true
rm -f /etc/systemd/system/sentinela-painel.service /etc/sudoers.d/sentinela-painel; systemctl daemon-reload 2>/dev/null || true
[ -n "$bk" ] && ar_limpar_sentinela   # .env, painel.env, contas do painel e zonas/bloqueios guardados: saem do lugar
# o .env na pasta do pacote de onde foi instalado: renomeado (instalar dali de novo começa do zero)
po="$(head -1 /etc/sentinela-lite/pacote-origem 2>/dev/null)"
if [ -n "$bk" ] && [ -n "$po" ] && [ -f "$po/.env" ] && [ -f "$po/instalar-linux.sh" ]; then
  mv "$po/.env" "$po/.env.desinstalado-$(date +%Y%m%d-%H%M%S)" && echo "O .env de $po foi renomeado (.env.desinstalado-*): instalar dali começa do zero."
fi
rm -f /etc/sentinela-lite/pacote-origem
rm -rf /usr/local/lib/sentinela-lite /etc/sentinela-lite/painel-servico.env /etc/sentinela-lite/ultima-*.log
rmdir /var/lib/sentinela-painel 2>/dev/null
id sentinela-painel >/dev/null 2>&1 && userdel sentinela-painel >/dev/null 2>&1
getent group sentinela-painel >/dev/null && groupdel sentinela-painel >/dev/null 2>&1
ar_espelhar >/dev/null

echo
echo "=============================================================="
echo " Sentinela Lite desinstalado."
[ -n "$bk" ] && echo " A configuração ficou no backup $(basename "$bk")."
echo " Instalando de novo, tudo começa do zero (configuração inicial e chave de"
echo " instalação novas). Para voltar à configuração de antes, depois de instalar:"
echo "   sudo acesso-restrito restaurar"
echo " Restaurador sem a proxy (estado original): sudo $AR_BACKUPS/restaurar.sh --original"
echo " Os backups ficam em $AR_BACKUPS (segunda cópia em $AR_ESPELHO)."
[ -n "$nota_nginx" ] && echo " $nota_nginx"
echo "=============================================================="
exit 0
