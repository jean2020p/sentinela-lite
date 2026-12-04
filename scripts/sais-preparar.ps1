# sais-preparar (Windows) - deixa o SAIS pronto para ficar atras da proxy, COM BACKUP
# e REVERSAO. So roda quando alguem pede (painel: "Ajustar para mim"); o instalador
# da proxy so DETECTA e guarda o backup, nunca muda o SAIS.
#
# O que pode mudar no SAIS (so o que for preciso), no .env da pasta dele:
#   - desliga o HTTPS proprio (SSL_DESATIVADO=true, HTTPS_ENABLED=false): a proxy
#     passa a cuidar do HTTPS e do certificado;
#   - se ele estiver nas portas 80/443 (que passam a ser da proxy), APP_PORT=3000.
# Antes de mudar, guarda o .env e a pasta ssl\ em
# C:\ProgramData\nginx-acesso-restrito-ip\sais (so SYSTEM e Administradores). O backup
# da PRIMEIRA vez e o "original" e nunca e apagado.
#
# Uso (PowerShell como Administrador):
#   .\sais-preparar.ps1 detectar [-GuardarBackup]   so le (CHAVE=valor para o painel)
#   .\sais-preparar.ps1 aplicar                       backup, ajusta, reinicia e espera responder
#                                                     (se nao responder, volta sozinho)
#   .\sais-preparar.ps1 reverter [original|<backup>]
#   .\sais-preparar.ps1 listar
# Saida: 0 = ok; 1 = falhou (e foi revertido); 3 = SAIS nao encontrado neste servidor.
param([string]$Acao = 'detectar', [string]$Backup = 'original', [string]$SaisDir = '', [int]$Espera = 180, [switch]$GuardarBackup)
$ErrorActionPreference = 'Stop'
$B = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\sais'

# ---- onde esta o SAIS: o servico (nssm) cujo programa e o sais.exe; senao C:\sais --------
$Servico = ''
if (-not $SaisDir) {
    foreach ($k in @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction SilentlyContinue)) {
        $app = (Get-ItemProperty (Join-Path $k.PSPath 'Parameters') -Name Application -ErrorAction SilentlyContinue).Application
        if ($app -and ((Split-Path $app -Leaf) -ieq 'sais.exe') -and (Test-Path $app)) { $SaisDir = Split-Path $app -Parent; $Servico = $k.PSChildName; break }
    }
    if (-not $SaisDir -and (Test-Path 'C:\sais\sais.exe')) { $SaisDir = 'C:\sais' }
}
$W = $SaisDir
$EnvArq = $(if ($W) { Join-Path $W '.env' } else { '' })
$SslDir = $(if ($W) { Join-Path $W 'ssl' } else { '' })

function Get-EnvSais([string]$k, [string]$p = '') {
    if (-not $EnvArq -or -not (Test-Path $EnvArq)) { return $p }
    $v = $p
    foreach ($l in [IO.File]::ReadAllLines($EnvArq)) { if ($l -match "^\s*$k\s*=\s*(.*)$") { $v = $Matches[1].Trim().Trim('"').Trim("'") } }
    return $v
}
function Set-EnvSais([string]$k, [string]$v) {
    $l = [Collections.Generic.List[string]]([IO.File]::ReadAllLines($EnvArq))
    $i = $l.FindIndex([Predicate[string]] { param($x) $x -match "^\s*$k\s*=" })
    if ($i -ge 0) { $l[$i] = "$k=$v" } else { $l.Add("$k=$v") }
    [IO.File]::WriteAllText($EnvArq, (($l -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false)))
}
function Get-PortasEscutando {   # portas em que o processo do SAIS escuta de verdade
    $ids = @(Get-CimInstance Win32_Process -Filter "Name='sais.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ExecutablePath -and (Split-Path $_.ExecutablePath -Parent) -ieq $W } | ForEach-Object ProcessId)
    if (-not $ids) { return @() }
    return @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $ids -contains $_.OwningProcess } |
        ForEach-Object { [string]$_.LocalPort } | Sort-Object -Unique)
}
function Get-Estado {
    $porta = Get-EnvSais 'APP_PORT' '3000'
    $desat = (Get-EnvSais 'SSL_DESATIVADO' '') -eq 'true'
    $cert = Test-Path (Join-Path $SslDir 'certificate.pem')
    $escuta = @(Get-PortasEscutando)
    # HTTPS proprio: ligado no .env, ou certificado + porta 443/80 em uso pelo SAIS (ligado pela tela dele)
    $ssl = (-not $desat) -and (((Get-EnvSais 'HTTPS_ENABLED' '') -eq 'true') -or ($cert -and (($escuta -contains '443') -or ($escuta -contains '80'))))
    $dom = Get-EnvSais 'SSL_DOMAIN' ''
    if (-not $dom -and $cert) {
        try { $c = New-Object Security.Cryptography.X509Certificates.X509Certificate2((Join-Path $SslDir 'certificate.pem')); if ($c.Subject -match 'CN=([^,]+)') { $dom = $Matches[1].Trim() } } catch { }
    }
    $ocupa = @($escuta | Where-Object { $_ -in '80', '443' })
    return [pscustomobject]@{ Ssl = $ssl; Porta = $porta; Dominio = $dom; Escuta = $escuta; Ocupa = $ocupa }
}
function Get-NovaPorta($e) { if ($e.Porta -in '80', '443') { '3000' } else { $e.Porta } }
function Get-Info([string]$arq, [string]$k) { foreach ($l in (Get-Content $arq -ErrorAction SilentlyContinue)) { if ($l -match "^$k=(.*)$") { return $Matches[1] } }; return '' }
function Wait-Sais([string]$porta) {
    Write-Host "Aguardando o SAIS responder em http://127.0.0.1:$porta (ate ${Espera}s)..."
    for ($t = 0; $t -lt $Espera; $t += 5) {
        try { $r = Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$porta/" -TimeoutSec 5 -MaximumRedirection 0; Write-Host "SAIS respondendo (HTTP $($r.StatusCode)) apos ${t}s."; return $true }
        catch { if ($_.Exception.Response) { Write-Host "SAIS respondendo (HTTP $([int]$_.Exception.Response.StatusCode)) apos ${t}s."; return $true } }
        Start-Sleep 5
    }
    Write-Host "ERRO: o SAIS nao respondeu em ${Espera}s."; return $false
}
function Restart-Sais { if ($Servico) { Restart-Service $Servico -Force } else { throw 'servico do SAIS nao encontrado (reinicie o SAIS a mao)' } }
function New-SaisBackup([string]$motivo) {
    $raiz = Split-Path $B -Parent
    if (-not (Test-Path $raiz)) {   # so SYSTEM e Administradores: o .env do SAIS tem a senha do banco
        New-Item -ItemType Directory -Force $raiz | Out-Null
        & icacls $raiz /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    }
    New-Item -ItemType Directory -Force $B | Out-Null
    $d = Join-Path $B ((Get-Date -Format 'yyyyMMdd-HHmmss') + "-$motivo"); New-Item -ItemType Directory $d | Out-Null
    if (Test-Path $EnvArq) { Copy-Item $EnvArq (Join-Path $d 'sais.env') }
    if (Test-Path $SslDir) { Copy-Item $SslDir (Join-Path $d 'ssl') -Recurse }
    $e = Get-Estado
    Set-Content (Join-Path $d 'info.txt') @("data=$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')", "motivo=$motivo", "ssl=$(if ($e.Ssl) { 'sim' } else { 'nao' })",
        "porta=$($e.Porta)", "sais_dir=$W", "servico=$Servico") -Encoding ASCII
    $o = Join-Path $B 'original'; if (-not (Test-Path $o)) { Copy-Item $d $o -Recurse }
    return $d
}
function Restore-SaisBackup([string]$d) {
    if (Test-Path (Join-Path $d 'sais.env')) { Copy-Item (Join-Path $d 'sais.env') $EnvArq -Force }
    Restart-Sais
    return (Wait-Sais (Get-Info (Join-Path $d 'info.txt') 'porta'))
}

switch ($Acao) {
    'detectar' {
        if (-not $W -or -not (Test-Path $EnvArq)) { Write-Output 'SAIS_ENCONTRADO=0'; exit 0 }
        $e = Get-Estado; $n = Get-NovaPorta $e
        if ($GuardarBackup) { [void](New-SaisBackup 'deteccao') }
        $ult = @(Get-ChildItem $B -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'original' } | Sort-Object Name | Select-Object -Last 1)
        if (-not $ult -and (Test-Path (Join-Path $B 'original'))) { $ult = @(Get-Item (Join-Path $B 'original')) }
        $s = $(if ($Servico) { Get-Service $Servico -ErrorAction SilentlyContinue } else { $null })
        $pronto = (-not $e.Ssl) -and ($e.Porta -notin '80', '443') -and (-not $e.Ocupa)
        @("SAIS_ENCONTRADO=1", "SAIS_PASTA=$W", "SAIS_SERVICO=$Servico",
          "SAIS_EXECUTANDO=$(if ($s -and $s.Status -eq 'Running') { 1 } else { 0 })",
          "SAIS_SSL=$(if ($e.Ssl) { 1 } else { 0 })", "SAIS_DOMINIO=$($e.Dominio)", "SAIS_PORTA=$($e.Porta)",
          "SAIS_ESCUTA=$($e.Escuta -join ',')", "SAIS_PORTA_PROXY=$n", "SAIS_PRONTO=$(if ($pronto) { 1 } else { 0 })",
          "SAIS_AJUSTADO=$(if (Test-Path (Join-Path $B 'estado.env')) { 1 } else { 0 })",
          "SAIS_BACKUP=$(if ($ult) { $ult[0].FullName } else { '' })") | Write-Output
        exit 0
    }
    'aplicar' {
        if (-not $W -or -not (Test-Path $EnvArq)) { Write-Host 'SAIS nao encontrado neste servidor: nada a preparar.'; exit 3 }
        $e = Get-Estado; $n = Get-NovaPorta $e
        if (-not $e.Ssl -and $e.Porta -eq $n -and -not $e.Ocupa) { Write-Host "SAIS ja esta pronto (HTTP na porta $($e.Porta)): nada alterado."; exit 0 }
        $d = New-SaisBackup 'antes-de-preparar'; Write-Host "Backup do SAIS em $d"
        Set-EnvSais 'SSL_DESATIVADO' 'true'; Set-EnvSais 'HTTPS_ENABLED' 'false'; Write-Host 'HTTPS proprio do SAIS desligado (a proxy cuida do HTTPS).'
        if ($e.Porta -ne $n) { Set-EnvSais 'APP_PORT' $n; Write-Host "Porta do SAIS: $n." }
        Set-Content (Join-Path $B 'estado.env') @('SAIS_PREPARADO=sim', "ULTIMO_BACKUP=$d") -Encoding ASCII
        try { Restart-Sais } catch { Write-Host "ERRO: $($_.Exception.Message)"; Restore-SaisBackup $d | Out-Null; Remove-Item (Join-Path $B 'estado.env') -Force -ErrorAction SilentlyContinue; exit 1 }
        if (Wait-Sais $n) { Write-Host "OK: SAIS pronto para a proxy (endereco interno http://127.0.0.1:$n). Para voltar: sais-preparar.ps1 reverter"; exit 0 }
        Write-Host 'O SAIS nao respondeu com a mudanca: voltando ao estado anterior...'
        Restore-SaisBackup $d | Out-Null; Remove-Item (Join-Path $B 'estado.env') -Force -ErrorAction SilentlyContinue; exit 1
    }
    'reverter' {
        $d = Join-Path $B $Backup.TrimEnd('\')
        if (-not (Test-Path (Join-Path $d 'info.txt'))) { Write-Host "Backup do SAIS nao encontrado: $Backup"; exit 1 }
        $seg = New-SaisBackup 'antes-de-reverter'; Write-Host "Estado atual do SAIS guardado em $seg"
        if (Restore-SaisBackup $d) {
            if ($Backup -eq 'original') { Remove-Item (Join-Path $B 'estado.env') -Force -ErrorAction SilentlyContinue }
            Write-Host "OK: SAIS revertido. Para desfazer: sais-preparar.ps1 reverter $(Split-Path $seg -Leaf)"; exit 0
        }
        Write-Host 'ATENCAO: o .env foi restaurado, mas o SAIS nao respondeu no tempo. Se ele usa a porta 80/443 de novo, a proxy precisa ter sido removida antes.'; exit 1
    }
    'guardar' {   # backup da configuracao atual, a pedido (tela Backups do painel); nao muda o SAIS
        if (-not $W -or -not (Test-Path $EnvArq)) { Write-Host 'SAIS nao encontrado neste servidor.'; exit 3 }
        $d = New-SaisBackup $(if ($Backup -eq 'migracao') { 'migracao' } else { 'manual' })
        Write-Host "OK: configuracao do SAIS guardada em $d"; exit 0
    }
    'listar' {
        Write-Host "Backups do SAIS em ${B}:"
        foreach ($d in @(Get-ChildItem $B -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $i = Join-Path $d.FullName 'info.txt'
            Write-Host ('  {0,-34} {1}  HTTPS {2,-3} porta {3}' -f $d.Name, (Get-Info $i 'data'), (Get-Info $i 'ssl'), (Get-Info $i 'porta'))
        }
    }
    default { Write-Host 'Uso: sais-preparar.ps1 detectar [-GuardarBackup] | aplicar | reverter [original|<backup>] | listar | guardar [migracao]'; exit 1 }
}
