# esus-preparar (Windows) - deixa o e-SUS PEC pronto para ficar atras da proxy,
# COM BACKUP e REVERSAO ("como se nada tivesse acontecido").
#
# O que pode mudar no e-SUS (so o que for preciso):
#   - desliga o SSL proprio (certmgr): apaga ssl.properties e container.p12, como o
#     "certmgr.jar --disable" oficial; a proxy passa a cuidar do HTTPS;
#   - se o e-SUS estiver nas portas 80/443 (que passam a ser da proxy), muda para 8080;
#   - opcional (-EscutarLocal): e-SUS escuta so em 127.0.0.1.
# Antes de mudar, guarda application.properties e a pasta certmgr\config inteira
# (certificado e chaves) em C:\ProgramData\nginx-acesso-restrito-ip\esus. O backup da
# PRIMEIRA vez e o "original" e nunca e apagado (sobrevive a desinstalacao da proxy).
#
# Uso (PowerShell como Administrador):
#   .\esus-preparar.ps1 verificar              estado e o que mudaria (nao muda nada)
#   .\esus-preparar.ps1 aplicar                backup, ajusta, reinicia e espera o PEC subir
#                                              (se nao subir, volta sozinho)
#   .\esus-preparar.ps1 reverter [original|<backup>]   devolve os arquivos e reinicia
#   .\esus-preparar.ps1 listar
#   .\esus-preparar.ps1 detectar [-GuardarBackup]   so le (CHAVE=valor para o painel); com -GuardarBackup
#                                              guarda a configuracao. NUNCA muda o e-SUS
# Saida: 0 = ok; 1 = falhou (e foi revertido); 3 = e-SUS nao encontrado neste servidor.
param([string]$Acao = 'verificar', [string]$Backup = 'original', [string]$EsusDir = '',
      [string]$Servico = 'e-SUS-PEC', [switch]$EscutarLocal, [int]$Espera = 600, [switch]$GuardarBackup)
$ErrorActionPreference = 'Stop'
$B = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\esus'

# ---- onde esta o e-SUS -----------------------------------------------------------
if (-not $EsusDir) {
    $svc = Get-CimInstance Win32_Service | Where-Object { $_.Name -eq $Servico } | Select-Object -First 1
    if ($svc -and $svc.PathName) {
        $d = Split-Path ($svc.PathName.Trim('"').Split('"')[0]) -Parent
        if (Test-Path (Join-Path $d 'standalone.bat')) { $EsusDir = $d }
    }
    if (-not $EsusDir) { $EsusDir = Join-Path $env:ProgramFiles 'e-SUS\webserver' }
}
$W = $EsusDir
$AP = Join-Path $W 'config\application.properties'; $CM = Join-Path $W 'certmgr\config'; $SSLP = Join-Path $CM 'ssl.properties'

function Get-Prop([string]$arq, [string]$chave) {
    if (-not (Test-Path $arq)) { return '' }
    $v = ''
    foreach ($l in Get-Content $arq) { if ($l -match "^\s*$([regex]::Escape($chave))\s*[=:]\s*([^\s#]+)") { $v = $Matches[1] } }
    return $v
}
function Set-Prop([string]$arq, [string]$chave, [string]$valor) {
    $l = @(Get-Content $arq); $achou = $false
    for ($i = 0; $i -lt $l.Count; $i++) { if ($l[$i] -match "^\s*$([regex]::Escape($chave))\s*[=:]") { $l[$i] = "$chave=$valor"; $achou = $true } }
    if (-not $achou) { $l += "$chave=$valor" }
    Set-Content -Path $arq -Value $l -Encoding ASCII
}
function Get-Estado {
    $ssl = Test-Path $SSLP
    $pApp = Get-Prop $AP 'server.port'
    if ($ssl) { $p = Get-Prop $SSLP 'server.port'; if (-not $p) { $p = $(if ($pApp) { $pApp } else { '8080' }) } }
    else { $p = $(if ($pApp) { $pApp } else { '8080' }) }
    $e = Get-Prop $AP 'server.address'; if (-not $e) { $e = '0.0.0.0' }
    return [pscustomobject]@{ Ssl = $ssl; Porta = $p; PortaApp = $pApp; Endereco = $e }
}
function Get-Info([string]$arq, [string]$k) { foreach ($l in (Get-Content $arq -ErrorAction SilentlyContinue)) { if ($l -match "^$k=(.*)$") { return $Matches[1] } }; return '' }
function Wait-Esus([bool]$ssl, [string]$porta) {
    $proto = $(if ($ssl) { 'https' } else { 'http' })
    Write-Host "Aguardando o e-SUS responder em ${proto}://127.0.0.1:$porta (ate ${Espera}s; o PEC demora a subir)..."
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    # o certificado do e-SUS (certmgr/autoassinado) nao e conferido nesta checagem local.
    # Callback compilado: um scriptblock nao funciona no PowerShell 5.1 (roda em outra
    # thread, sem runspace) e toda checagem HTTPS falharia ate estourar o tempo.
    if (-not ('ArAceitaCert' -as [type])) {
        Add-Type -TypeDefinition 'public static class ArAceitaCert { public static bool Sim(object a, System.Security.Cryptography.X509Certificates.X509Certificate b, System.Security.Cryptography.X509Certificates.X509Chain c, System.Net.Security.SslPolicyErrors d) { return true; } }'
    }
    [Net.ServicePointManager]::ServerCertificateValidationCallback = [Delegate]::CreateDelegate([Net.Security.RemoteCertificateValidationCallback], [ArAceitaCert].GetMethod('Sim'))
    for ($t = 0; $t -lt $Espera; $t += 5) {
        try { $r = Invoke-WebRequest -UseBasicParsing "${proto}://127.0.0.1:$porta/" -TimeoutSec 5; Write-Host "e-SUS respondendo (HTTP $($r.StatusCode)) apos ${t}s."; return $true }
        catch { if ($_.Exception.Response) { Write-Host "e-SUS respondendo (HTTP $([int]$_.Exception.Response.StatusCode)) apos ${t}s."; return $true } }
        Start-Sleep 5
    }
    Write-Host "ERRO: o e-SUS nao respondeu em ${Espera}s."; return $false
}
function New-EsusBackup([string]$motivo) {
    $raiz = Split-Path $B -Parent
    if (-not (Test-Path $raiz)) {   # so SYSTEM e Administradores: o backup tem o certificado e as chaves do e-SUS
        New-Item -ItemType Directory -Force $raiz | Out-Null
        & icacls $raiz /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    }
    New-Item -ItemType Directory -Force $B | Out-Null
    $d = Join-Path $B ((Get-Date -Format 'yyyyMMdd-HHmmss') + "-$motivo"); New-Item -ItemType Directory $d | Out-Null
    if (Test-Path $AP) { Copy-Item $AP (Join-Path $d 'application.properties') }
    if (Test-Path $CM) { Copy-Item $CM (Join-Path $d 'certmgr-config') -Recurse }
    $e = Get-Estado
    Set-Content (Join-Path $d 'info.txt') @("data=$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')", "motivo=$motivo", "ssl=$(if ($e.Ssl) { 'sim' } else { 'nao' })",
        "porta=$($e.Porta)", "endereco=$($e.Endereco)", "esus_dir=$W") -Encoding ASCII
    $o = Join-Path $B 'original'; if (-not (Test-Path $o)) { Copy-Item $d $o -Recurse }
    return $d
}
function Restore-EsusBackup([string]$d) {
    if (Test-Path (Join-Path $d 'application.properties')) { Copy-Item (Join-Path $d 'application.properties') $AP -Force }
    if (Test-Path $CM) { Remove-Item $CM -Recurse -Force }
    if (Test-Path (Join-Path $d 'certmgr-config')) { Copy-Item (Join-Path $d 'certmgr-config') $CM -Recurse }
    Restart-Service $Servico -Force
    return (Wait-Esus ((Get-Info (Join-Path $d 'info.txt') 'ssl') -eq 'sim') (Get-Info (Join-Path $d 'info.txt') 'porta'))
}
function Get-NovaPorta($e) { $n = $(if ($e.PortaApp) { $e.PortaApp } else { '8080' }); if ($n -in '80', '443') { $n = '8080' }; return $n }

switch ($Acao) {
    'verificar' {
        if (-not (Test-Path $W)) { Write-Host "e-SUS nao encontrado em $W (use -EsusDir)."; exit 3 }
        $e = Get-Estado; $n = Get-NovaPorta $e; $s = Get-Service $Servico -ErrorAction SilentlyContinue
        Write-Host "e-SUS em $W (servico ${Servico}: $(if ($s) { $s.Status } else { 'nao encontrado' }))"
        Write-Host "  SSL proprio (certmgr): $(if ($e.Ssl) { 'sim  (dominio ' + (Get-Prop $SSLP 'certmgr.domain') + ')' } else { 'nao' })"
        Write-Host "  porta: $($e.Porta)   endereco: $($e.Endereco)"
        Write-Host 'O que "aplicar" faria:'
        $nada = $true
        if ($e.Ssl) { Write-Host '  - desligar o SSL proprio (a proxy cuida do HTTPS); o certificado fica no backup'; $nada = $false }
        if ($e.Porta -ne $n) { Write-Host "  - porta $($e.Porta) -> $n"; $nada = $false }
        if ($EscutarLocal -and $e.Endereco -ne '127.0.0.1') { Write-Host '  - escutar so em 127.0.0.1'; $nada = $false }
        if ($nada) { Write-Host '  - nada: o e-SUS ja esta pronto' }
        Write-Host "Use na proxy: ESUS_UPSTREAM=http://127.0.0.1:$n"; exit 0
    }
    'aplicar' {
        if (-not (Test-Path $W)) { Write-Host "e-SUS nao encontrado em ${W}: nada a preparar."; exit 3 }
        $e = Get-Estado; $n = Get-NovaPorta $e
        $muda = $e.Ssl -or ($e.Porta -ne $n) -or ($EscutarLocal -and $e.Endereco -ne '127.0.0.1')
        if (-not $muda) { Write-Host "e-SUS ja esta pronto (HTTP na porta $($e.Porta)): nada alterado."; exit 0 }
        $d = New-EsusBackup 'antes-de-preparar'; Write-Host "Backup do e-SUS em $d"
        if ($e.Ssl) { Remove-Item $SSLP, (Join-Path $CM 'container.p12') -Force -ErrorAction SilentlyContinue; Write-Host 'SSL proprio desligado (certmgr).' }
        $pApp = $(if ($e.PortaApp) { $e.PortaApp } else { '8080' })
        if ($pApp -ne $n) { Set-Prop $AP 'server.port' $n; Write-Host "Porta do e-SUS: $n." }
        if ($EscutarLocal -and $e.Endereco -ne '127.0.0.1') { Set-Prop $AP 'server.address' '127.0.0.1'; Write-Host 'e-SUS escutando so em 127.0.0.1.' }
        Set-Content (Join-Path $B 'estado.env') @('ESUS_PREPARADO=sim', "ULTIMO_BACKUP=$d") -Encoding ASCII
        Restart-Service $Servico -Force
        if (Wait-Esus $false $n) { Write-Host "OK: e-SUS pronto para a proxy (ESUS_UPSTREAM=http://127.0.0.1:$n). Para voltar: esus-preparar.ps1 reverter"; exit 0 }
        Write-Host 'O e-SUS nao subiu com a mudanca: voltando ao estado anterior...'
        Restore-EsusBackup $d | Out-Null; Remove-Item (Join-Path $B 'estado.env') -Force -ErrorAction SilentlyContinue; exit 1
    }
    'reverter' {
        $d = Join-Path $B $Backup.TrimEnd('\')
        if (-not (Test-Path (Join-Path $d 'info.txt'))) { Write-Host "Backup do e-SUS nao encontrado: $Backup"; exit 1 }
        $seg = New-EsusBackup 'antes-de-reverter'; Write-Host "Estado atual do e-SUS guardado em $seg"
        Write-Host "Voltando o e-SUS para: $Backup ($(Get-Info (Join-Path $d 'info.txt') 'data'); SSL $(Get-Info (Join-Path $d 'info.txt') 'ssl'), porta $(Get-Info (Join-Path $d 'info.txt') 'porta'))"
        if (Restore-EsusBackup $d) {
            if ($Backup -eq 'original') { Remove-Item (Join-Path $B 'estado.env') -Force -ErrorAction SilentlyContinue }
            Write-Host "OK: e-SUS revertido. Para desfazer: esus-preparar.ps1 reverter $(Split-Path $seg -Leaf)"; exit 0
        }
        Write-Host "ATENCAO: os arquivos foram restaurados, mas o e-SUS nao respondeu no tempo. Verifique o servico $Servico."
        Write-Host '(se ele usa a porta 80/443 de novo, a proxy precisa ter sido parada/removida antes)'; exit 1
    }
    'detectar' {
        # o que o painel mostra: onde esta, como roda e o que falta para ficar atras da proxy (sem mudar nada)
        if (-not (Test-Path (Join-Path $W 'standalone.bat')) -and -not (Test-Path $AP)) { Write-Output 'ESUS_ENCONTRADO=0'; exit 0 }
        $e = Get-Estado; $n = Get-NovaPorta $e; $s = Get-Service $Servico -ErrorAction SilentlyContinue
        if ($GuardarBackup) { [void](New-EsusBackup 'deteccao') }
        $ult = @(Get-ChildItem $B -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'original' } | Sort-Object Name | Select-Object -Last 1)
        if (-not $ult -and (Test-Path (Join-Path $B 'original'))) { $ult = @(Get-Item (Join-Path $B 'original')) }
        $pronto = (-not $e.Ssl) -and ($e.Porta -notin '80', '443')
        @("ESUS_ENCONTRADO=1", "ESUS_PASTA=$W", "ESUS_SERVICO=$Servico",
          "ESUS_EXECUTANDO=$(if ($s -and $s.Status -eq 'Running') { 1 } else { 0 })",
          "ESUS_SSL=$(if ($e.Ssl) { 1 } else { 0 })", "ESUS_DOMINIO=$(if ($e.Ssl) { Get-Prop $SSLP 'certmgr.domain' } else { '' })",
          "ESUS_PORTA=$($e.Porta)", "ESUS_ENDERECO=$($e.Endereco)", "ESUS_PORTA_PROXY=$n", "ESUS_PRONTO=$(if ($pronto) { 1 } else { 0 })",
          "ESUS_AJUSTADO=$(if (Test-Path (Join-Path $B 'estado.env')) { 1 } else { 0 })",
          "ESUS_BACKUP=$(if ($ult) { $ult[0].FullName } else { '' })") | Write-Output
        exit 0
    }
    'guardar' {   # backup da configuracao atual, a pedido (tela Backups do painel); nao muda o e-SUS
        if (-not (Test-Path (Join-Path $W 'standalone.bat')) -and -not (Test-Path $AP)) { Write-Host 'e-SUS nao encontrado neste servidor.'; exit 3 }
        $d = New-EsusBackup $(if ($Backup -eq 'migracao') { 'migracao' } else { 'manual' })
        Write-Host "OK: configuracao do e-SUS guardada em $d"; exit 0
    }
    'listar' {
        Write-Host "Backups do e-SUS em ${B}:"
        foreach ($d in @(Get-ChildItem $B -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $i = Join-Path $d.FullName 'info.txt'
            Write-Host ('  {0,-34} {1}  SSL {2,-3} porta {3}' -f $d.Name, (Get-Info $i 'data'), (Get-Info $i 'ssl'), (Get-Info $i 'porta'))
        }
    }
    default { Write-Host 'Uso: esus-preparar.ps1 verificar | aplicar | reverter [original|<backup>] | listar | detectar [-GuardarBackup] | guardar [migracao]'; exit 1 }
}
