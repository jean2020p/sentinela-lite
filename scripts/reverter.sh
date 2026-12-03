#!/usr/bin/env bash
# Reverte a proxy para um backup feito pelo instalar.sh, ou a remove por completo.
# Antes de qualquer reversão é feito um backup do estado atual: dá para
# desfazer a própria reversão.
#
# Uso (como root):
#   ./reverter.sh                 lista os backups
#   ./reverter.sh --ultimo        volta ao estado anterior à última instalação
#   ./reverter.sh <nome>          volta a um backup específico (nome da lista)
#   ./reverter.sh --remover       remove a proxy (configuração, serviços, firewall,
#                                 confinamento e atualização automática)
#   (--remover e --original também devolvem o e-SUS ao estado original, se ele foi
#    preparado pela proxy; para manter o e-SUS como está, acrescente --manter-esus)
#   ./reverter.sh --original --confirmar
#                                 remove a proxy E devolve o /etc/nginx INTEIRO ao estado
#                                 de antes da primeira instalação (desfaz também mudanças
#                                 feitas depois em outros sites; por isso pede --confirmar)
# Os backups ficam em /var/backups/acesso-restrito (AR_BACKUPS). Esta cópia do
# script e a biblioteca também ficam lá, para funcionar mesmo sem a pasta saida/.
set -uo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DIR/acesso-restrito-backup.sh"
[ "$(id -u)" = 0 ] || { echo "Execute como root."; exit 1; }

case "${1:-}" in
  "")
    echo "Backups em $AR_BACKUPS (mais recente primeiro):"
    ar_listar
    echo
    echo "Reverter:  sudo $0 --ultimo | <nome> | --remover | --original --confirmar"
    exit 0 ;;
  --ultimo) alvo="$(ls -1d "$AR_BACKUPS"/2*/ 2>/dev/null | sort | tail -1)"; alvo="${alvo%/}"
            [ -n "$alvo" ] || { echo "Nenhum backup encontrado em $AR_BACKUPS."; exit 1; } ;;
  --remover) alvo="" ;;
  --original)
    alvo="$AR_BACKUPS/estado-original"
    [ -f "$alvo/etc-nginx.tgz" ] || { echo "Estado original não encontrado em $alvo."; exit 1; }
    if [ "${2:-}" != --confirmar ]; then
      echo "Estado original de $(ar_info "$alvo/info.txt" data) (nginx $(ar_info "$alvo/info.txt" nginx))."
      echo "ATENÇÃO: o /etc/nginx INTEIRO volta a esse estado; mudanças feitas depois em"
      echo "outros sites também serão desfeitas (ficam no backup de segurança)."
      echo "Para confirmar: sudo $0 --original --confirmar"
      exit 1
    fi ;;
  *) alvo="$AR_BACKUPS/${1%/}"; [ -f "$alvo/caminhos.txt" ] || { echo "Backup não encontrado: $1"; ar_listar; exit 1; } ;;
esac

seg="$(ar_backup antes-de-reverter)"
# Remoção: guarda os dados do administrador (rotas extras e listas de zonas e
# bloqueios); uma reinstalação futura os traz de volta (instalar.sh)
if [ "${1:-}" = --remover ] || [ "${1:-}" = --original ]; then
  ca="$(ar_caminhos_atuais | head -1)"
  if [ -d "$ca" ]; then
    rm -rf "$AR_BACKUPS/dados-anteriores"; mkdir -p "$AR_BACKUPS/dados-anteriores"
    for x in extras listas; do [ -d "$ca/$x" ] && cp -a "$ca/$x" "$AR_BACKUPS/dados-anteriores/"; done
  fi
fi
# antes de --original, guarda também o /etc/nginx completo (permite desfazer)
[ "${1:-}" = --original ] && [ -d /etc/nginx ] && tar -czPf "$seg/etc-nginx.tgz" /etc/nginx
echo "Estado atual guardado em: $seg"
if [ -z "$alvo" ]; then echo "Removendo a proxy..."; else echo "Voltando para: $(basename "$alvo")"; fi
[ "${1:-}" = --original ] && grep -q '^proxy_ja_instalada=sim' "$alvo/info.txt" &&   echo "AVISO: quando esse estado foi registrado a proxy já existia; ela volta junto com o /etc/nginx."


v_antes="$(ar_versao_instalada)"
if ar_restaurar "$alvo"; then
  v_depois="$(ar_versao_instalada)"
  if [ -z "$alvo" ]; then echo "OK: proxy removida. Para desfazer: sudo $0 $(basename "$seg")"; ar_historico remocao "$v_antes" -
  else
    echo "OK: configuração revertida. Para desfazer: sudo $0 $(basename "$seg")"
    [ "$v_antes" != "$v_depois" ] && echo "Versão instalada agora: $v_depois (antes: $v_antes)."
    ar_historico rollback "$v_antes" "$v_depois" "reverter.sh para $(basename "$alvo")"
  fi
  # Remoção completa: o e-SUS volta ao estado original também (a proxy já
  # liberou as portas). Para manter o e-SUS como está: --manter-esus
  if { [ "${1:-}" = --remover ] || [ "${1:-}" = --original ]; } && [ -f "$AR_BACKUPS/esus/estado.env" ] && [[ " $* " != *" --manter-esus "* ]]; then
    echo "Revertendo o e-SUS ao estado original (antes da proxy)..."
    "$DIR/esus-preparar.sh" reverter original || { echo "ATENÇÃO: veja o e-SUS: sudo $DIR/esus-preparar.sh listar" >&2; exit 1; }
  fi
  # o mesmo para o SAIS, se ele foi ajustado pelo painel ("Ajustar para mim")
  if { [ "${1:-}" = --remover ] || [ "${1:-}" = --original ]; } && [ -f "$AR_BACKUPS/sais/estado.env" ] && [[ " $* " != *" --manter-esus "* ]] && [ -x "$DIR/sais-preparar.sh" ]; then
    echo "Revertendo o SAIS ao estado original (antes da proxy)..."
    "$DIR/sais-preparar.sh" reverter original || { echo "ATENÇÃO: veja o SAIS: sudo $DIR/sais-preparar.sh listar" >&2; exit 1; }
  fi
  ar_espelhar
  exit 0
fi
echo "ERRO: o nginx não aceitou o estado revertido; voltando ao estado anterior..." >&2
ar_restaurar "$seg" && echo "Estado anterior restaurado." >&2
exit 1
