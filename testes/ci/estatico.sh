#!/usr/bin/env bash
# Verificação estática (sem instalar nada): sintaxe de todos os scripts, shellcheck,
# caracteres de controle e codificação dos .ps1. Roda no Linux com bash, pwsh,
# python3 e shellcheck (todos já vêm no runner ubuntu do GitHub Actions).
#   testes/ci/estatico.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
falhou=0
erro() { echo "  [FALHOU] $*"; falhou=$((falhou+1)); [ -n "${GITHUB_ACTIONS:-}" ] && echo "::error title=Estático::$*"; return 0; }

echo "== bash -n (sintaxe de todos os .sh)"
while IFS= read -r f; do bash -n "$f" 2>/tmp/e || erro "$f: $(head -1 /tmp/e)"; done < <(git ls-files '*.sh')

echo "== shellcheck (só erros)"
if command -v shellcheck >/dev/null; then
  git ls-files '*.sh' | xargs shellcheck -S error -x || erro "shellcheck encontrou erros"
else echo "  (shellcheck não instalado: pulado)"; fi

echo "== PowerShell: sintaxe de todos os .ps1"
if command -v pwsh >/dev/null; then
  pwsh -NoProfile -Command '
    $f = 0
    foreach ($a in (git ls-files "*.ps1")) {
      $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $a), [ref]$null, [ref]$e)
      if ($e.Count) { Write-Host "  [FALHOU] ${a}: $($e[0].Message) (linha $($e[0].Extent.StartLineNumber))"; $f++ }
    }
    exit $f' || falhou=$((falhou+1))
else echo "  (pwsh não instalado: pulado)"; fi

echo "== Python: sintaxe de todos os .py"
while IFS= read -r f; do python3 -c "import ast,sys; ast.parse(open(sys.argv[1],encoding='utf-8').read())" "$f" 2>/tmp/e || erro "$f: $(tail -1 /tmp/e)"; done < <(git ls-files '*.py')

echo "== Painel: testes de unidade e do servidor (login, 2FA, CSRF, XSS, auditoria...)"
python3 -W ignore::ResourceWarning -m unittest discover -s painel/testes 2>&1 | tail -15 | sed 's/^/  /'
[ "${PIPESTATUS[0]}" = 0 ] || erro "testes do painel falharam"

echo "== links internos da documentação"
python3 testes/ci/links_docs.py || falhou=$((falhou+1))

echo "== caracteres de controle e codificação"
python3 - <<'PY' || falhou=$((falhou+1))
import subprocess, sys
ruins = 0
for f in subprocess.run(['git', 'ls-files'], capture_output=True, text=True).stdout.split():
    if f.endswith(('.png', '.ico', '.exe', '.zip')):
        continue
    raw = open(f, 'rb').read()
    try:
        t = raw.decode('utf-8-sig')
    except UnicodeDecodeError:
        print(f'  [FALHOU] {f}: não é UTF-8'); ruins += 1; continue
    if any(ord(c) < 32 and c not in '\r\n\t' for c in t):
        print(f'  [FALHOU] {f}: caractere de controle (escape corrompido?)'); ruins += 1
    # PowerShell 5.1 lê .ps1 sem BOM como ANSI: acentos só com BOM UTF-8
    if f.endswith('.ps1') and not raw.startswith(b'\xef\xbb\xbf') and any(ord(c) > 127 for c in t):
        print(f'  [FALHOU] {f}: tem acentos e não tem BOM UTF-8 (o PowerShell 5.1 leria errado)'); ruins += 1
sys.exit(1 if ruins else 0)
PY

echo
if [ "$falhou" = 0 ]; then echo "== estático: tudo OK"; else echo "== estático: $falhou problema(s)"; fi
[ "$falhou" = 0 ]
