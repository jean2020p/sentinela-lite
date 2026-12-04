#!/usr/bin/env bash
# Sentinela Lite - restaurador no Linux (o mesmo que o restaurador do Windows).
# Duas linhas de restauração:
#   1) estado original: tudo como estava antes do Sentinela. Funciona com ou sem a proxy
#      instalada; instalada, ela é removida antes (o desinstalador guarda a configuração num
#      backup). O /etc/nginx inteiro, o e-SUS e o SAIS voltam ao estado de antes da primeira
#      instalação (o estado atual fica guardado, para desfazer).
#   2) backup do Sentinela: a configuração da proxy (IPs, sistemas, painel com as contas, zonas,
#      bloqueios, páginas próprias). Só com a proxy instalada; sem ela, avisa para instalar antes.
#      Guarda o estado atual antes, restaura, reaplica e volta sozinho se a configuração não subir.
#
# Uso (como root):
#   sudo acesso-restrito restaurar                      menu (as duas linhas)
#   sudo acesso-restrito restaurar --original [--sim]   linha 1
#   sudo acesso-restrito restaurar --ultimo | <nome>    linha 2 (a última desinstalação, ou um backup)
# Sem a proxy instalada:  sudo /var/backups/acesso-restrito/restaurar.sh ...
#                     (ou a segunda cópia: sudo /etc/sentinela-lite-backup/restaurar.sh ...)
set -uo pipefail
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
. "$DIR/acesso-restrito-backup.sh"
[ "$(id -u)" = 0 ] || { echo "Execute como root:  sudo $0"; exit 1; }
# rodando da segunda cópia (o /var/backups foi apagado): os backups estão aqui mesmo
[ -d "$AR_BACKUPS" ] || AR_BACKUPS="$DIR"
B="$AR_BACKUPS/sentinela"; ESP="$AR_ESPELHO/sentinela"
FER=/usr/local/sbin/acesso-restrito

instalado() { [ -x "$FER" ] && [ -f /etc/sentinela-lite/sentinela.env ]; }
nao_instalado() {
  echo "O Sentinela Lite não está instalado neste servidor."
  echo "Restaurar um backup do Sentinela só funciona com a proxy instalada: instale primeiro"
  echo "(sudo ./instalar-linux.sh, na pasta do pacote; a instalação começa do zero) e depois rode"
  echo "  sudo acesso-restrito restaurar"
  echo "Para deixar tudo como estava antes do Sentinela, use a linha 1:  sudo $0 --original"
  exit 1
}
rotulo() { # nome -> "DD/MM/AAAA HH:MM  motivo"
  local n="$1" m="${1:16}"
  case "$m" in
    manual*) m="guardado a pedido" ;;
    antes-de-restaurar*) m="estado de antes de uma restauração" ;;
    desinstalacao*) m="desinstalação" ;;
    migracao*) m="feito para o pacote de migração" ;;
    importado*) m="importado de outro servidor" ;;
    "") m="sem motivo" ;;
    *) m="${m//-/ }" ;;
  esac
  printf '%s/%s/%s %s:%s  %s' "${n:6:2}" "${n:4:2}" "${n:0:4}" "${n:9:2}" "${n:11:2}" "$m"
}
# backups do Sentinela: os de $B e, da segunda cópia, os que não estão em $B ("nome<TAB>origem")
listar() {
  local d n
  for d in "$B" "$ESP"; do
    [ -d "$d" ] || continue
    ls -1 "$d" 2>/dev/null | grep -E '^[0-9]{8}-[0-9]{6}' | while IFS= read -r n; do
      [ -f "$d/$n/sentinela.env" ] && [ -f "$d/$n/info.txt" ] || continue
      if [ "$d" = "$B" ]; then printf '%s\t%s\n' "$n" principal
      elif [ ! -d "$B/$n" ]; then printf '%s\t%s\n' "$n" copia; fi
    done
  done | sort -r
}

# ---- linha 1: estado original ------------------------------------------------------------
original() {
  local sim="$1" r
  echo "Voltar ao estado original deixa tudo como estava ANTES do Sentinela:"
  instalado && echo "  - a proxy é REMOVIDA (a configuração dela fica num backup, para restaurar depois, se quiser);"
  echo "  - o /etc/nginx inteiro volta ao de antes da primeira instalação (mudanças feitas depois em"
  echo "    outros sites também voltam; o estado atual fica guardado);"
  echo "  - o e-SUS e o SAIS voltam ao original, se ainda estiverem ajustados."
  echo "Sem a proxy, a rota /reset do e-SUS volta a ficar exposta."
  if [ "$sim" != 1 ]; then
    [ -t 0 ] || { echo "Para confirmar sem perguntar: $0 --original --sim"; exit 1; }
    read -r -p "Digite SIM para continuar: " r
    [ "$r" = SIM ] || { echo "Cancelado. Nada foi alterado."; exit 1; }
  fi
  if instalado || [ -f /etc/sentinela-lite/sentinela.env ] || [ -d /usr/local/lib/sentinela-lite ]; then
    "$DIR/desinstalar.sh" --sim --original || exit 1
  elif [ -f "$AR_BACKUPS/estado-original/etc-nginx.tgz" ] && "$DIR/reverter.sh" --original --confirmar; then
    :   # também devolve o e-SUS e o SAIS ajustados
  else
    [ -f "$AR_BACKUPS/estado-original/etc-nginx.tgz" ] && echo "AVISO: o /etc/nginx de antes do Sentinela não funciona com o nginx atual (veja a mensagem do nginx acima; por exemplo, o nginx foi trocado pelo oficial na instalação); o nginx fica como está, sem a proxy. O de antes está em $AR_BACKUPS/estado-original/etc-nginx.tgz."
    for s in esus sais; do
      [ -f "$AR_BACKUPS/$s/estado.env" ] && [ -x "$DIR/$s-preparar.sh" ] && { "$DIR/$s-preparar.sh" reverter original || exit 1; }
    done
    [ -f "$AR_BACKUPS/estado-original/etc-nginx.tgz" ] || echo "Sem registro do /etc/nginx de antes do Sentinela (o nginx foi instalado por ele, ou o Sentinela nunca foi instalado aqui): nada a voltar no nginx."
  fi
  ar_espelhar >/dev/null
  echo
  echo "OK: tudo de volta ao estado original (como antes do Sentinela). Os backups continuam em"
  echo "$AR_BACKUPS e em $AR_ESPELHO."
}

# ---- linha 2: backup do Sentinela ---------------------------------------------------------
sentinela() {
  local pedido="$1" n="" org="" esc r i itens=()
  instalado || nao_instalado
  mapfile -t itens < <(listar)
  [ ${#itens[@]} -gt 0 ] || { echo "ERRO: nenhum backup do Sentinela em $B nem em $ESP" >&2; exit 1; }
  case "$pedido" in
    --ultimo) for i in "${itens[@]}"; do [[ "${i%%$'\t'*}" == *-desinstalacao* ]] && { n="${i%%$'\t'*}"; org="${i#*$'\t'}"; break; }; done
              [ -n "$n" ] || { echo "ERRO: nenhum backup de desinstalação" >&2; exit 1; } ;;
    "") [ -t 0 ] || { echo "ERRO: use: $0 --ultimo | <nome>" >&2; exit 1; }
        echo "Backups do Sentinela (mais recente primeiro):"
        for i in "${!itens[@]}"; do
          n="${itens[$i]%%$'\t'*}"
          printf '  %2d) %s   (%s)%s\n' $((i + 1)) "$(rotulo "$n")" "$n" "$([ "${itens[$i]#*$'\t'}" = copia ] && echo " [segunda cópia, $AR_ESPELHO]")"
        done
        read -r -p "Número do backup a restaurar (Enter cancela): " esc
        [[ "$esc" =~ ^[0-9]+$ ]] && [ "$esc" -ge 1 ] && [ "$esc" -le ${#itens[@]} ] || { echo "Cancelado. Nada foi alterado."; exit 1; }
        n="${itens[$((esc - 1))]%%$'\t'*}"; org="${itens[$((esc - 1))]#*$'\t'}"
        echo; echo "Restaurar: $(rotulo "$n")"
        echo "O estado atual é guardado antes (dá para voltar a ele por aqui ou pela tela Backups do painel)."
        echo "O e-SUS e o SAIS não são alterados por aqui."
        read -r -p "Confirma? [s/N] " r
        [[ "$r" =~ ^[sS] ]] || { echo "Cancelado. Nada foi alterado."; exit 1; } ;;
    *) for i in "${itens[@]}"; do [ "${i%%$'\t'*}" = "$pedido" ] && { n="$pedido"; org="${i#*$'\t'}"; }; done
       [ -n "$n" ] || { echo "ERRO: backup não encontrado: $pedido" >&2; exit 1; } ;;
  esac
  if [ "$org" = copia ]; then install -d -m 700 "$B" && cp -a "$ESP/$n" "$B/"; fi
  echo "Restaurando $n (leva alguns minutos: a configuração é reaplicada)..."
  if "$FER" backups _restaurar sentinela "$n"; then
    echo "OK: $(sed -n 's/^mensagem=//p' "$B/restauracao.txt")"
  else
    echo "ERRO: restauração não concluída: $(sed -n 's/^mensagem=//p' "$B/restauracao.txt" 2>/dev/null)" >&2; exit 1
  fi
}

case "${1:-}" in
  --original) original "$([ "${2:-}" = --sim ] && echo 1 || echo 0)" ;;
  "")
    [ -t 0 ] || { echo "Uso: $0 --original [--sim] | --ultimo | <nome>"; exit 1; }
    echo "O que você quer restaurar?"
    echo "  1) Voltar ao estado original: tudo como estava antes do Sentinela (com ou sem a proxy instalada)"
    echo "  2) Restaurar um backup do Sentinela: a configuração da proxy (só com a proxy instalada)"
    read -r -p "Escolha 1 ou 2 (Enter cancela): " esc
    case "$esc" in 1) original 0 ;; 2) sentinela "" ;; *) echo "Cancelado. Nada foi alterado."; exit 1 ;; esac ;;
  -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) sentinela "$1" ;;
esac
