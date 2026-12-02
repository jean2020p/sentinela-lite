# Paridade dos geradores: gerar.sh (Linux) e gerar.ps1 (Windows) tem que produzir a
# MESMA configuracao, byte a byte, para cada cenario de testes\ci\fixtures\validos;
# e os dois tem que RECUSAR cada cenario de testes\ci\fixtures\invalidos.
# Roda no Windows com o Git Bash (GitHub Actions: windows-2022).
#   powershell -ExecutionPolicy Bypass -File testes\ci\paridade.ps1
# Cada cenario = .env.example + as linhas da fixture (a ultima definicao vale).
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$bash = (Get-Command bash -ErrorAction SilentlyContinue).Source
foreach ($c in "$env:ProgramFiles\Git\bin\bash.exe", "${env:ProgramFiles(x86)}\Git\bin\bash.exe") { if (-not $bash -and (Test-Path $c)) { $bash = $c } }
if (-not $bash) { Write-Host 'bash (Git for Windows) nao encontrado'; exit 1 }
$Trab = Join-Path $env:TEMP ('sentinela-paridade-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$utf8 = New-Object Text.UTF8Encoding($false)
$ok = 0; $falhou = 0

function New-Copia([string]$destino) {
    New-Item -ItemType Directory -Force $destino | Out-Null
    foreach ($i in 'gerar.sh', 'gerar.ps1', 'templates', 'scripts', 'VERSION', 'versoes-seguras.conf') { Copy-Item (Join-Path $Raiz $i) $destino -Recurse }
}
function New-Env([string]$fixture, [string]$destino) {
    $base = [IO.File]::ReadAllText((Join-Path $Raiz '.env.example'), $utf8)
    $extra = [IO.File]::ReadAllText($fixture, $utf8)
    [IO.File]::WriteAllText($destino, ($base.TrimEnd() + "`n`n# ---- cenario de teste ----`n" + $extra), $utf8)
}
function Invoke-Geradores([string]$nome, [string]$fixture) {
    $sh = Join-Path $Trab "$nome-sh"; $ps = Join-Path $Trab "$nome-ps"
    New-Copia $sh; New-Copia $ps
    New-Env $fixture (Join-Path $sh '.env'); New-Env $fixture (Join-Path $ps '.env')
    $pnl = [IO.Path]::ChangeExtension($fixture, '.painel')   # configuracao feita pelo painel (vale por cima do .env)
    if (Test-Path $pnl) { foreach ($d in $sh, $ps) { Copy-Item $pnl (Join-Path $d 'painel.env') } }
    Push-Location $sh; & $bash -c './gerar.sh .env' *> (Join-Path $sh 'log.txt'); $rsh = $LASTEXITCODE; Pop-Location
    Push-Location $ps; & powershell -NoProfile -ExecutionPolicy Bypass -File gerar.ps1 .env *> (Join-Path $ps 'log.txt'); $rps = $LASTEXITCODE; Pop-Location
    return @($rsh, $rps, $sh, $ps)
}
function Get-Arvore([string]$pasta) {   # caminho relativo -> sha256 (sem certificados, que sao aleatorios)
    $h = @{}
    if (-not (Test-Path $pasta)) { return $h }
    foreach ($f in Get-ChildItem $pasta -Recurse -File | Where-Object { $_.Extension -notin '.pem', '.key', '.crt' }) {
        $h[$f.FullName.Substring($pasta.Length).Replace('\', '/')] = (Get-FileHash $f.FullName).Hash
    }
    return $h
}

Write-Host '== cenarios VALIDOS: os dois geram, e geram igual'
foreach ($fx in Get-ChildItem (Join-Path $PSScriptRoot 'fixtures\validos\*.env')) {
    $r = Invoke-Geradores $fx.BaseName $fx.FullName
    if ($r[0] -ne 0 -or $r[1] -ne 0) {
        $falhou++; Write-Host ("  [FALHOU] {0}: gerar.sh={1} gerar.ps1={2}" -f $fx.BaseName, $r[0], $r[1])
        if ($env:GITHUB_ACTIONS) { Write-Host ("::error title=Paridade - $($fx.BaseName)::gerar.sh=$($r[0]) gerar.ps1=$($r[1])%0A" + ((Get-Content (Join-Path $r[3] 'log.txt') -Tail 6) -join '%0A')) }
        Get-Content (Join-Path $r[2] 'log.txt') -Tail 3; Get-Content (Join-Path $r[3] 'log.txt') -Tail 3; continue
    }
    $a = Get-Arvore (Join-Path $r[2] 'saida'); $b = Get-Arvore (Join-Path $r[3] 'saida')
    $dif = @(@($a.Keys) + @($b.Keys) | Sort-Object -Unique | Where-Object { $a[$_] -ne $b[$_] })
    if ($dif.Count -eq 0 -and $a.Count -gt 0) { $ok++; Write-Host ("  [OK    ] {0}: {1} arquivos identicos" -f $fx.BaseName, $a.Count) }
    else { $falhou++; Write-Host ("  [FALHOU] {0}: {1} arquivo(s) diferente(s): {2}" -f $fx.BaseName, $dif.Count, (($dif | Select-Object -First 5) -join ', ')) }
}

Write-Host '== cenarios INVALIDOS: os dois recusam, PELO MOTIVO CERTO'
# cada fixture diz o motivo numa linha "# espera: <regex>"; recusar por outro erro
# (ex.: faltou um campo obrigatorio) nao conta como teste do caso
foreach ($fx in Get-ChildItem (Join-Path $PSScriptRoot 'fixtures\invalidos\*.env')) {
    $r = Invoke-Geradores $fx.BaseName $fx.FullName
    $espera = ([regex]::Match([IO.File]::ReadAllText($fx.FullName, $utf8), '(?m)^#\s*espera:\s*(.+?)\s*$')).Groups[1].Value
    # sem espacos nem quebras: o PowerShell quebra a mensagem no meio das palavras
    $msgSh = ((Get-Content (Join-Path $r[2] 'log.txt') -Encoding UTF8 -ErrorAction SilentlyContinue) -join '') -replace '\s', ''
    $msgPs = ((Get-Content (Join-Path $r[3] 'log.txt') -Encoding UTF8 -ErrorAction SilentlyContinue) -join '') -replace '\s', ''
    if ($r[0] -eq 0 -or $r[1] -eq 0) { $falhou++; Write-Host ("  [FALHOU] {0}: gerar.sh={1} gerar.ps1={2} (os dois deveriam recusar)" -f $fx.BaseName, $r[0], $r[1]) }
    elseif (-not $espera) { $falhou++; Write-Host ("  [FALHOU] {0}: falta a linha '# espera: <motivo>' na fixture" -f $fx.BaseName) }
    elseif ($msgSh -notmatch $espera -or $msgPs -notmatch $espera) {
        $falhou++; Write-Host ("  [FALHOU] {0}: recusado por outro motivo (esperado /{1}/)" -f $fx.BaseName, $espera)
        Write-Host "           gerar.sh:  $($msgSh.Substring([Math]::Max(0, $msgSh.Length - 160)))"; Write-Host "           gerar.ps1: $($msgPs.Substring([Math]::Max(0, $msgPs.Length - 160)))"
    }
    else { $ok++; Write-Host ("  [OK    ] {0}: recusado pelos dois (/{1}/)" -f $fx.BaseName, $espera) }
}

Remove-Item $Trab -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''; Write-Host "== paridade: $ok OK, $falhou falha(s)"
if ($env:GITHUB_ACTIONS) { Write-Host "::notice title=Paridade::$ok OK, $falhou falha(s)" }
exit $(if ($falhou) { 1 } else { 0 })
