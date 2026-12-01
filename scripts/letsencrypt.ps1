# Emite o certificado Let's Encrypt (sistemas com <SISTEMA>_SSL=letsencrypt) com o
# win-acme que VEM EMBUTIDO na instalacao (pasta win-acme\). O win-acme cria sozinho a
# tarefa agendada de renovacao e chama recarregar-nginx.bat a cada emissao.
# Requisitos: o dominio aponta para este servidor e a porta 80 esta aberta para a internet.
# Uso:
#   - menu Iniciar > Sentinela Lite > Emitir certificado HTTPS   (mostra o resultado)
#   - a instalacao chama com -Automatico (sem janela; resultado em logs\letsencrypt.log)
param([switch]$Automatico, [string]$Wacs = '')
$ErrorActionPreference = 'Stop'
$nginx = $PSScriptRoot
$log = Join-Path $nginx 'logs\letsencrypt.log'
$pendente = Join-Path $nginx 'logs\certificado-pendente.txt'
function Write-Linha([string]$m) { Add-Content -Path $log -Encoding UTF8 -Value ("$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')  $m"); if (-not $Automatico) { Write-Host $m } }
function Exit-Fim([int]$c) { if (-not $Automatico) { Write-Host ''; Read-Host 'Pressione Enter para fechar' | Out-Null }; exit $c }

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) { Start-Process powershell.exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`""); exit 0 }

$cfg = @{}
foreach ($l in Get-Content (Join-Path $nginx 'conf\acesso-restrito\letsencrypt.conf')) { if ($l -match '^(\w+)=(.*)$') { $cfg[$Matches[1]] = $Matches[2].Trim() } }
if (-not $cfg['DOMINIOS']) { Write-Linha 'Nenhum sistema usa Let''s Encrypt.'; Remove-Item $pendente -Force -ErrorAction SilentlyContinue; Exit-Fim 0 }
if (-not $cfg['EMAIL']) { Write-Linha 'ERRO: falta o e-mail do Let''s Encrypt (LETSENCRYPT_EMAIL no proxy\.env).'; Exit-Fim 1 }

if (-not $Wacs) { $Wacs = Join-Path $nginx 'win-acme\wacs.exe' }   # embutido no instalador
if (-not (Test-Path $Wacs)) { Write-Linha "ERRO: win-acme nao encontrado em $Wacs. Reinstale o Sentinela Lite."; Exit-Fim 1 }

if (-not $Automatico) {
    Write-Host '== Emitir o certificado HTTPS (Let''s Encrypt)'
    Write-Host 'Isso leva ate 2 minutos. Requisitos: o dominio aponta para este servidor e a porta 80 esta aberta para a internet.'
    Write-Host ''
}
$webroot = Join-Path $nginx ($cfg['ACME_ROOT'] -replace '/', '\')
$falhas = New-Object System.Collections.Generic.List[string]
foreach ($d in ($cfg['DOMINIOS'] -split ',' | Where-Object { $_ })) {
    Write-Linha "Emitindo o certificado de $d ..."
    $dest = Join-Path $nginx "ssl\$d"
    New-Item -ItemType Directory -Force $dest | Out-Null
    $saidaArq = Join-Path $env:TEMP ("wacs-" + [Guid]::NewGuid().ToString('N') + '.txt')
    $argumentos = @('--source', 'manual', '--host', $d, '--validation', 'filesystem', '--webroot', "`"$webroot`"",
                    '--store', 'pemfiles', '--pemfilespath', "`"$dest`"",
                    '--installation', 'script', '--script', "`"$(Join-Path $nginx 'recarregar-nginx.bat')`"",
                    '--accepttos', '--emailaddress', $cfg['EMAIL'], '--closeonfinish')
    $p = Start-Process -FilePath $Wacs -ArgumentList $argumentos -WorkingDirectory (Split-Path $Wacs) -NoNewWindow -PassThru -RedirectStandardOutput $saidaArq
    if (-not $p.WaitForExit(300000)) { $p | Stop-Process -Force; $falhas.Add("$d (tempo esgotado: 5 minutos)"); continue }
    $saida = Get-Content $saidaArq -Raw -ErrorAction SilentlyContinue; Remove-Item $saidaArq -Force -ErrorAction SilentlyContinue
    Add-Content -Path $log -Encoding UTF8 -Value $saida
    if ($p.ExitCode -ne 0 -or -not (Test-Path (Join-Path $dest "$d-chain.pem"))) {
        $motivo = (($saida -split "`n") | Where-Object { $_ -match 'error|erro|fail|unauthorized|timeout|connection|dns' } | Select-Object -Last 2) -join ' / '
        $falhas.Add("$d$(if ($motivo) { ': ' + $motivo.Trim() })")
    } else { Write-Linha "OK: certificado de $d emitido. A renovacao e automatica." }
}
if ($falhas.Count) {
    $texto = "O certificado HTTPS ainda NAO foi emitido para: $($falhas -join '; ')`r`n`r`n" +
             "Enquanto isso, a protecao funciona com um certificado provisorio e o navegador mostra 'nao seguro'.`r`n" +
             "Confira:`r`n  1) o dominio aponta para o IP publico deste servidor (registro DNS);`r`n" +
             "  2) a porta 80 esta aberta para a internet (roteador/firewall da rede).`r`n" +
             "Depois, use: menu Iniciar > Sentinela Lite > Emitir certificado HTTPS.`r`nDetalhes: $log"
    [IO.File]::WriteAllText($pendente, $texto, (New-Object Text.UTF8Encoding($false)))
    Write-Linha "PENDENTE: $($falhas -join '; ')"
    if (-not $Automatico) { Write-Host ''; Write-Host $texto }
    Exit-Fim 1
}
Remove-Item $pendente -Force -ErrorAction SilentlyContinue
if (-not $Automatico) { Write-Host ''; Write-Host 'Pronto: certificado emitido. Abra o endereco do sistema: o cadeado aparece sem aviso.' }
Exit-Fim 0
