# Atualiza o nginx para Windows sozinho, a partir do nginx.org.
#  - Pega a ultima versao do mesmo ramo (stable ou mainline) em nginx.org/en/download.html
#  - Baixa o .zip e confere a assinatura PGP (.asc) pelo proprio .NET (assinatura-pgp.ps1)
#  - Para o nginx, troca so o nginx.exe (conf\, html\, ssl\ ficam), testa (nginx -t)
#    e sobe de novo. Se o teste ou a subida falhar, volta o nginx.exe anterior.
# Uso (Administrador, na pasta do nginx):
#   powershell -ExecutionPolicy Bypass -File .\atualizar-nginx.ps1            # atualiza agora
#   ... .\atualizar-nginx.ps1 -Simular                                         # so baixa e confere
#   ... .\atualizar-nginx.ps1 -Agendar                                         # todo dia, 04:00 (SYSTEM)
#   ... -Servico nginx   se o nginx roda como servico do Windows (NSSM/WinSW)
param([string]$Pasta = $PSScriptRoot, [string]$Servico = '', [switch]$Simular, [switch]$Agendar, [switch]$SemAssinatura,
      [string]$VersaoAtual = '')   # VersaoAtual: so para teste (nao executa o nginx.exe para ler a versao)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$exe = Join-Path $Pasta 'nginx.exe'

function Write-Registro([string]$m, [string]$tipo = 'Information') {
    Write-Host $m
    try {
        if (-not [Diagnostics.EventLog]::SourceExists('nginx-acesso-restrito')) { New-EventLog -LogName Application -Source 'nginx-acesso-restrito' }
        Write-EventLog -LogName Application -Source 'nginx-acesso-restrito' -EventId 1002 -EntryType $tipo -Message $m
    } catch { }
}
function Invoke-Nginx([string[]]$argumentos) {   # devolve @(codigo, saida) sem o PS 5.1 tratar stderr como erro
    $psi = New-Object Diagnostics.ProcessStartInfo $exe, ($argumentos -join ' ')
    $psi.WorkingDirectory = $Pasta; $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true; $psi.UseShellExecute = $false
    $p = [Diagnostics.Process]::Start($psi); $s = $p.StandardError.ReadToEnd() + $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
    return @($p.ExitCode, $s)
}
function Get-Num([string]$x) { $p = ($x.Split('.') + @('0', '0', '0'))[0..2]; return [int64]$p[0] * 100000000 + [int64]$p[1] * 10000 + [int64]$p[2] }
function Get-NginxRodando { @(Get-Process nginx -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe }) }

if ($Agendar) {
    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Pasta `"$Pasta`""
    if ($Servico) { $arg += " -Servico `"$Servico`"" }
    $acao = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $quando = New-ScheduledTaskTrigger -Daily -At 4am
    Register-ScheduledTask -TaskName 'nginx-acesso-restrito-atualizar' -Action $acao -Trigger $quando -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    Write-Host 'Tarefa agendada: nginx-acesso-restrito-atualizar (todo dia, 04:00, SYSTEM).'
    exit 0
}

if (-not (Test-Path $exe)) { throw "nginx.exe nao encontrado em $Pasta" }
if ($VersaoAtual) { $atual = $VersaoAtual } else {
    $r = Invoke-Nginx @('-v'); if ($r[1] -notmatch '(\d+\.\d+\.\d+)') { throw "versao nao identificada: $($r[1])" }
    $atual = $Matches[1]
}
$secao = $(if ([int]$atual.Split('.')[1] % 2 -eq 1) { 'Mainline version' } else { 'Stable version' })
$pagina = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'https://nginx.org/en/download.html').Content
$i = $pagina.IndexOf($secao); if ($i -lt 0) { throw "secao '$secao' nao encontrada em nginx.org/en/download.html" }
if ($pagina.Substring($i) -notmatch 'nginx/Windows-(\d+\.\d+\.\d+)') { throw 'versao para Windows nao encontrada' }
$nova = $Matches[1]
if ((Get-Num $atual) -ge (Get-Num $nova)) { Write-Host "nginx $atual ja e a ultima versao ($($secao.Split(' ')[0].ToLower()))."; exit 0 }
Write-Host "Atualizacao disponivel: $atual -> $nova"

# Download em pasta nova e vazia
$tmp = Join-Path $env:TEMP ("nginx-atualizar-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
try {
    $zip = Join-Path $tmp "nginx-$nova.zip"
    Invoke-WebRequest -UseBasicParsing "https://nginx.org/download/nginx-$nova.zip" -OutFile $zip
    Invoke-WebRequest -UseBasicParsing "https://nginx.org/download/nginx-$nova.zip.asc" -OutFile "$zip.asc"

    # Assinatura PGP conferida pelo proprio .NET (assinatura-pgp.ps1): nada de gpg/Git.
    # Chaves: SO as embutidas no instalador (chaves-nginx\, fixadas na compilacao). Nada de
    # buscar chaves na internet: quem controlasse o download poderia mandar a chave junto.
    # Se o nginx passar a assinar com uma chave nova, a atualizacao automatica para e avisa:
    # instale a versao nova do Sentinela Lite (que traz a chave nova conferida).
    if (-not $SemAssinatura) {
        . (Join-Path $PSScriptRoot 'assinatura-pgp.ps1')
        $chaves = @(Get-ChildItem (Join-Path $Pasta 'chaves-nginx\*.key') -ErrorAction SilentlyContinue | ForEach-Object FullName)
        $r = $(if ($chaves) { Test-ArAssinatura $zip "$zip.asc" $chaves } else { @{ Ok = $false; Detalhe = 'sem chaves embutidas' } })
        if (-not $r.Ok) { Write-Registro "Assinatura do nginx-$nova.zip NAO conferiu com as chaves embutidas ($($r.Detalhe)); atualizacao cancelada. Se o nginx.org trocou de chave, instale a versao mais nova do Sentinela Lite." 'Error'; exit 1 }
        Write-Host "Assinatura PGP conferida: $($r.Detalhe)."
    }

    Expand-Archive $zip -DestinationPath $tmp
    $novoExe = Join-Path $tmp "nginx-$nova\nginx.exe"
    if (-not (Test-Path $novoExe)) { throw "nginx.exe nao encontrado no zip" }
    if ($Simular) { Write-Host "Simulacao: nginx-$nova baixado e conferido em $tmp. Nada foi trocado."; exit 0 }

    # Troca com volta automatica
    $backup = Join-Path $Pasta "nginx.exe.anterior-$atual"
    Copy-Item $exe $backup -Force
    function Stop-Nginx {
        if ($Servico) {
            try { Stop-Service $Servico -Force -ErrorAction Stop } catch { }
        } else {
            try { Invoke-Nginx @('-s', 'quit') | Out-Null } catch { }
        }
        for ($n = 0; $n -lt 30 -and (Get-NginxRodando).Count -gt 0; $n++) { Start-Sleep 1 }
        if ((Get-NginxRodando).Count -gt 0) {
            Get-NginxRodando | Stop-Process -Force -ErrorAction SilentlyContinue
            for ($n = 0; $n -lt 5 -and (Get-NginxRodando).Count -gt 0; $n++) { Start-Sleep 1 }
        }
    }
    function Start-Nginx {
        try {
            if ($Servico) {
                Start-Service $Servico -ErrorAction Stop
                Start-Sleep 2
                $svc = Get-Service $Servico -ErrorAction SilentlyContinue
                return (($null -ne $svc) -and ($svc.Status -eq 'Running') -and ((Get-NginxRodando).Count -gt 0))
            }
            Start-Process $exe -WorkingDirectory $Pasta -WindowStyle Hidden -ErrorAction Stop | Out-Null
            Start-Sleep 2
            return ((Get-NginxRodando).Count -gt 0)
        } catch {
            return $false
        }
    }
    $detalhe = ''
    try {
        Stop-Nginx
        Copy-Item $novoExe $exe -Force
        $teste = Invoke-Nginx @('-t')
        if ($teste[0] -ne 0) { $detalhe = $teste[1]; throw "nginx -t falhou" }
        if (-not (Start-Nginx)) { $detalhe = $teste[1]; throw "nginx nao subiu apos atualizar" }
    } catch {
        $erro = $_.Exception.Message
        Stop-Nginx
        Copy-Item $backup $exe -Force
        $voltou = Start-Nginx
        $estadoVolta = $(if ($voltou) { "voltou para $atual" } else { "rollback para $atual falhou" })
        Write-Registro "Falha ao subir o nginx $nova ($erro); $estadoVolta.`n$detalhe" 'Error'
        exit 1
    }
    Write-Registro "nginx atualizado: $atual -> $nova (anterior guardado em $backup)."
    exit 0
} finally {
    if (-not $Simular -and $tmp -and (Test-Path $tmp)) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
