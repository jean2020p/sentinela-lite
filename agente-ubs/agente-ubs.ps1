# Agente da UBS (Windows) - informa o IP PUBLICO da unidade a maquina principal (proxy).
# Roda a cada minuto (tarefa agendada como SYSTEM, tambem na inicializacao):
#   1) pergunta a proxy qual e o IP publico desta rede (/__ar/ip; sem sites de terceiros);
#   2) se o IP MUDOU, envia o sinal NA HORA; se nao mudou, so a cada INTERVALO (5 min)
#      para manter a unidade ativa (sem sinal por 30 min, o servidor tira o IP da lista).
# Sinal assinado (HMAC-SHA256) com o token da unidade e o ID desta maquina.
# Configuracao: C:\ProgramData\nginx-acesso-restrito-agente\agente.conf (so SYSTEM/Administradores leem)
# Uso manual: powershell -ExecutionPolicy Bypass -File agente-ubs.ps1 [-Diagnostico]
#   -Agora: verificacao de EMERGENCIA (atalho na area de trabalho): confere a comunicacao,
#           ve se o IP mudou e envia na hora; resultado legivel pelo usuario comum.
param([switch]$Diagnostico, [switch]$Agora, [switch]$CriarIdentidade)
$ErrorActionPreference = 'Stop'
$Dir = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente'
$CONF = Join-Path $Dir 'agente.conf'; $LOG = Join-Path $Dir 'agente.log'; $EST = Join-Path $Dir 'estado.json'
$ORIGEM = 'nginx-acesso-restrito-agente'
$utf8 = New-Object Text.UTF8Encoding($false)

function Write-Log([string]$m) { try { [IO.File]::AppendAllText($LOG, (Get-Date -Format 'dd/MM/yyyy HH:mm:ss') + "  $m`r`n", $utf8) } catch { }; if ($Diagnostico) { Write-Host $m } }
function Write-Evento([string]$m, [string]$tipo = 'Warning') {
    try { if (-not [Diagnostics.EventLog]::SourceExists($ORIGEM)) { New-EventLog -LogName Application -Source $ORIGEM }; Write-EventLog -LogName Application -Source $ORIGEM -EventId 2001 -EntryType $tipo -Message $m } catch { }
}
function Get-Hex([byte[]]$b) { -join ($b | ForEach-Object { $_.ToString('x2') }) }
function Get-HexBytes([string]$h) { [byte[]]($(for ($i = 0; $i -lt $h.Length; $i += 2) { [Convert]::ToByte($h.Substring($i, 2), 16) })) }
function Get-Conf {
    $c = @{ INTERVALO = '300'; INSEGURO = '0' }
    foreach ($l in [IO.File]::ReadAllLines($CONF, $utf8)) { if ($l -match '^\s*([A-Z_]+)\s*=\s*(.*?)\s*$') { $c[$Matches[1]] = $Matches[2].Trim('"') } }
    # so https: o sinal (assinado) nao pode trafegar sem criptografia
    if ($c.SERVIDOR -notmatch '^https://[A-Za-z0-9.:-]+$') { $c.SERVIDOR = "invalido:$($c.SERVIDOR -replace '[^A-Za-z0-9.:/-]', '')" }
    return $c
}
# ---- identidade da maquina (mesmo criterio do relatorios-node) -------------------------
# ID = hash(serial da placa-mae SMBIOS, quando confiavel + MachineGuid). Calculado UMA vez
# na instalacao e guardado (maquina.json): uma falha de leitura do serial depois nao muda a
# identidade. A cada execucao, o MachineGuid atual e conferido com o guardado: pasta do
# agente copiada para outro computador e detectada e NAO envia. Sem MAC (muda com wi-fi/VPN).
function Get-Sha([string]$t) { Get-Hex ([Security.Cryptography.SHA256]::Create().ComputeHash($utf8.GetBytes($t))) }
function Get-MachineGuid {   # visao de 64 bits: num PowerShell de 32 bits o MachineGuid "nao existe"
    $vista = $(if ([Environment]::Is64BitOperatingSystem) { [Microsoft.Win32.RegistryView]::Registry64 } else { [Microsoft.Win32.RegistryView]::Default })
    $g = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $vista).OpenSubKey('SOFTWARE\Microsoft\Cryptography').GetValue('MachineGuid')
    if (-not $g) { throw 'MachineGuid nao encontrado no registro' }
    return [string]$g
}
function Test-SerialConfiavel([string]$s) {   # recusa seriais genericos de fabrica (VMs, placas OEM)
    if (-not $s) { return $false }; $v = $s.Trim()
    if ($v.Length -lt 4 -or $v -match '^(.)\1+$' -or $v -match '^[.\s_\-/\\0]+$') { return $false }
    return ($v -notmatch '^(none|default string|n/a|na|to be filled( by o\.?e\.?m\.?)?|not specified|not applicable|unknown|invalid|x+|(system|base ?board|chassis|board|product|mother ?board)( serial( number)?)?( number)?|serial ?number|s/?n|0123456789|123456789|1234567890|12345678|oem|o\.e\.m\.?|default|not available|unavailable|empty|null)$')
}
function Get-SerialPlaca { try { return [string](Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop | Select-Object -First 1).SerialNumber } catch { return '' } }
function Get-Maquina([switch]$Criar) {   # @{id; nome; placa}
    $arq = Join-Path $Dir 'maquina.json'; $guid = Get-MachineGuid
    if (Test-Path $arq) {
        $m = [IO.File]::ReadAllText($arq, $utf8) | ConvertFrom-Json
        if ($m.guid -ne (Get-Sha "guid:$guid")) { throw 'IDENTIDADE NAO CONFERE: o agente foi copiado de outro computador (MachineGuid diferente). Reinstale o agente nesta maquina.' }
        return @{ id = [string]$m.id; nome = $env:COMPUTERNAME; placa = [string]$m.placa }
    }
    if (-not $Criar) { throw 'identidade da maquina ausente (maquina.json): reinstale o agente' }
    $serial = Get-SerialPlaca
    $base = $(if (Test-SerialConfiavel $serial) { "placa:$($serial.Trim())|guid:$guid" } else { "guid:$guid" })
    $placa = $(if (Test-SerialConfiavel $serial) { '***' + $serial.Trim().Substring($serial.Trim().Length - 3) } else { 'sem serial confiavel' })
    $m = @{ id = (Get-Sha "nginx-acesso-restrito:$base").Substring(0, 32); guid = (Get-Sha "guid:$guid"); placa = $placa; criado = (Get-Date -Format 'dd/MM/yyyy HH:mm') }
    [IO.File]::WriteAllText($arq, (ConvertTo-Json $m -Compress), $utf8)
    return @{ id = $m.id; nome = $env:COMPUTERNAME; placa = $placa }
}
function Initialize-Tls([bool]$inseguro) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    if ($inseguro) {   # SO para teste com certificado autoassinado (callback compilado: scriptblock falha no PS 5.1)
        if (-not ('ArAgenteCert' -as [type])) { Add-Type -TypeDefinition 'public static class ArAgenteCert { public static bool Sim(object a, System.Security.Cryptography.X509Certificates.X509Certificate b, System.Security.Cryptography.X509Certificates.X509Chain c, System.Net.Security.SslPolicyErrors d) { return true; } }' }
        [Net.ServicePointManager]::ServerCertificateValidationCallback = [Delegate]::CreateDelegate([Net.Security.RemoteCertificateValidationCallback], [ArAgenteCert].GetMethod('Sim'))
    }
}
function Get-IpPublico([string]$servidor) {
    $r = Invoke-WebRequest -UseBasicParsing "$servidor/__ar/ip" -TimeoutSec 15
    $ip = ([string]$r.Content).Trim(); $o = $null
    if (-not [Net.IPAddress]::TryParse($ip, [ref]$o)) { throw "resposta inesperada do servidor: '$ip'" }
    return @($ip, $r.Headers['Date'])
}
function Send-Sinal($c, [string]$ip) {
    $ts = [string][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $rng =New-Object Security.Cryptography.RNGCryptoServiceProvider; $nb = New-Object byte[] 16; $rng.GetBytes($nb); $nonce = Get-Hex $nb
    $mq = Get-Maquina
    $nome = ($mq.nome -replace '[^A-Za-z0-9_.-]', '')
    $corpo = '{"unidade":"' + $c.UNIDADE + '","ip":"' + $ip + '","nonce":"' + $nonce + '","maquina":"' + $mq.id + '","nome":"' + $nome + '","placa":"' + ($mq.placa -replace '[^A-Za-z0-9 *]', '') + '"}'
    $cb = $utf8.GetBytes($corpo)
    $sha = Get-Hex ([Security.Cryptography.SHA256]::Create().ComputeHash($cb))
    $h = New-Object Security.Cryptography.HMACSHA256 (, (Get-HexBytes $c.TOKEN))
    $sig = Get-Hex ($h.ComputeHash($utf8.GetBytes("POST`n/__ar/sinal`n$sha`n$ts`n$($c.UNIDADE)")))
    $r = Invoke-WebRequest -UseBasicParsing "$($c.SERVIDOR)/__ar/sinal" -Method Post -Body $cb -ContentType 'application/json' -TimeoutSec 15 `
        -Headers @{ 'X-AR-Unidade' = $c.UNIDADE; 'X-AR-Ts' = $ts; 'X-AR-Assinatura' = $sig }
    if ([string]$r.Content -notmatch '"ok":\s*true') { throw 'resposta inesperada do servidor' }
}
function Get-Estado { if (Test-Path $EST) { try { return ([IO.File]::ReadAllText($EST, $utf8) | ConvertFrom-Json) } catch { } }; return [pscustomobject]@{ ip = ''; envio = 0; falhando = $false } }
function Save-Estado([string]$ip, [int64]$envio, [bool]$falhando) { [IO.File]::WriteAllText($EST, (ConvertTo-Json @{ ip = $ip; envio = $envio; falhando = $falhando } -Compress), $utf8) }

if ($CriarIdentidade) { $m = Get-Maquina -Criar; Write-Host "Identidade da maquina: $($m.id.Substring(0,12)) ($($m.nome), placa $($m.placa))"; exit 0 }

# ---------------------------------------------------------------- verificacao de emergencia
if ($Agora) {
    $pub = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente-publico'
    New-Item -ItemType Directory -Force $pub | Out-Null
    $linhas = New-Object System.Collections.Generic.List[string]; $ok = $true
    $linhas.Add("Verificacao feita em $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')")
    try {
        $c = Get-Conf; Initialize-Tls ($c.INSEGURO -eq '1'); $e = Get-Estado
        $linhas.Add("Unidade: $($c.UNIDADE)   Servidor: $($c.SERVIDOR)")
        $ip = (Get-IpPublico $c.SERVIDOR)[0]
        $linhas.Add('Comunicacao com o servidor: OK')
        if ($e.ip -and $ip -ne $e.ip) { $linhas.Add("IP publico MUDOU: $($e.ip) -> $ip. Enviando agora...") }
        elseif (-not $e.ip) { $linhas.Add("IP publico: $ip (primeiro envio). Enviando agora...") }
        else { $linhas.Add("IP publico sem mudanca: $ip. Confirmando com o servidor...") }
        Send-Sinal $c $ip
        Save-Estado $ip ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) $false
        $linhas.Add('Servidor ATUALIZADO e confirmou: esta unidade esta liberada para acessar o sistema.')
        if ($e.ip -ne $ip) { Write-Log "verificacao manual: IP publico ${ip} enviado (antes: $($e.ip))" } else { Write-Log 'verificacao manual: comunicacao OK, sem mudanca de IP' }
    } catch {
        $ok = $false
        $linhas.Add("FALHA: $($_.Exception.Message)")
        $linhas.Add('Verifique a internet desta unidade e tente de novo. Persistindo, avise o suporte (Diagnostico do agente no menu Iniciar).')
        Write-Log "verificacao manual FALHOU: $($_.Exception.Message)"
    }
    $txt = ($linhas -join "`r`n") + "`r`n"
    [IO.File]::WriteAllText((Join-Path $pub 'resultado.txt'), $txt, $utf8)
    Write-Host $txt
    exit $(if ($ok) { 0 } else { 1 })
}

# ---------------------------------------------------------------- diagnostico
if ($Diagnostico) {
    $res = New-Object System.Collections.Generic.List[string]; $erros = 0
    function Add-Res([string]$nivel, [string]$m) { $script:res.Add("[$nivel] $m"); if ($nivel -eq 'ERRO') { $script:erros++ }; Write-Host "[$nivel] $m" }
    Write-Host "== Diagnostico do agente da UBS ($(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')) =="
    $vArq = Join-Path $Dir 'versao.env'
    if (Test-Path $vArq) {
        $vv = @{}; foreach ($l in Get-Content $vArq) { if ($l -match '^([A-Z_]+)=(.*)$') { $vv[$Matches[1]] = $Matches[2] } }
        Add-Res 'OK' "agente versao $($vv['VERSAO']) ($($vv['INSTALACAO'])$(if ($vv['VERSAO_ANTERIOR'] -and $vv['VERSAO_ANTERIOR'] -ne $vv['VERSAO']) { " da $($vv['VERSAO_ANTERIOR'])" }) em $($vv['INSTALADO_EM']))"
    }
    $c = $null
    if (-not (Test-Path $CONF)) { Add-Res 'ERRO' "configuracao nao encontrada: $CONF (reinstale o agente)" }
    else {
        $c = Get-Conf
        if ($c.SERVIDOR -notmatch '^https://[A-Za-z0-9.:-]+$') { Add-Res 'ERRO' "SERVIDOR invalido: '$($c.SERVIDOR)' (precisa ser https://dominio)"; $c = $null }
        elseif ($c.UNIDADE -cnotmatch '^[A-Z][A-Z0-9_]{1,30}$') { Add-Res 'ERRO' "UNIDADE invalida: '$($c.UNIDADE)'"; $c = $null }
        elseif ($c.TOKEN -cnotmatch '^[0-9a-f]{64}$') { Add-Res 'ERRO' 'TOKEN invalido (64 caracteres hexadecimais)'; $c = $null }
        else { Add-Res 'OK' "configuracao: unidade $($c.UNIDADE), servidor $($c.SERVIDOR)" }
    }
    try { $mq = Get-Maquina; Add-Res 'OK' "identidade da maquina: $($mq.id.Substring(0,12)) ($($mq.nome), placa $($mq.placa))" }
    catch { Add-Res 'ERRO' "identidade da maquina: $($_.Exception.Message)" }
    $pol = Get-ExecutionPolicy -List | Where-Object { $_.Scope -in 'MachinePolicy', 'UserPolicy' -and $_.ExecutionPolicy -in 'AllSigned', 'RemoteSigned', 'Restricted' }
    if ($pol) { Add-Res 'ERRO' "politica de execucao imposta por GPO ($($pol.Scope): $($pol.ExecutionPolicy)): o agente (script nao assinado) pode ser bloqueado. Libere na GPO para este script." }
    else { Add-Res 'OK' 'politica de execucao: nenhuma GPO impedindo o agente' }
    if ($c) {
        Initialize-Tls ($c.INSEGURO -eq '1')
        try {
            $ipr = Get-IpPublico $c.SERVIDOR; Add-Res 'OK' "servidor alcancavel em HTTPS; IP publico desta rede: $($ipr[0])"
            if ($ipr[1]) {
                $dif = [Math]::Abs(((Get-Date).ToUniversalTime() - ([DateTime]::Parse($ipr[1])).ToUniversalTime()).TotalSeconds)
                if ($dif -gt 120) { Add-Res 'ERRO' "relogio desta maquina difere do servidor em $([int]$dif) s (limite 300 s; ajuste a hora: w32tm /resync)" }
                else { Add-Res 'OK' "relogio sincronizado com o servidor (diferenca $([int]$dif) s)" }
            }
            try { Send-Sinal $c $ipr[0]; Save-Estado $ipr[0] ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) $false; Add-Res 'OK' 'sinal aceito pelo servidor (token, maquina e assinatura validos)' }
            catch { Add-Res 'ERRO' "sinal RECUSADO: token revogado/errado, outra maquina ja vinculada a unidade, ou relogio fora de hora ($($_.Exception.Message))" }
        } catch { Add-Res 'ERRO' "servidor inacessivel ($($c.SERVIDOR)): firewall de saida, proxy de rede, DNS ou internet ($($_.Exception.Message))" }
    }
    $t = Get-ScheduledTask -TaskName 'nginx-acesso-restrito-agente' -ErrorAction SilentlyContinue
    if (-not $t) { Add-Res 'ERRO' 'tarefa agendada nginx-acesso-restrito-agente nao existe (reinstale o agente)' }
    elseif ($t.State -eq 'Disabled') { Add-Res 'ERRO' 'tarefa agendada esta DESABILITADA' }
    else {
        $i = Get-ScheduledTaskInfo -TaskName 'nginx-acesso-restrito-agente'
        if ($i.LastTaskResult -eq 267011) { Add-Res 'OK' 'tarefa agendada ativa (ainda nao rodou: roda em ate 1 minuto e na inicializacao)' }
        elseif ($i.LastTaskResult -in 0, 267009) { Add-Res 'OK' "tarefa agendada ativa (ultima execucao: $($i.LastRunTime))" }
        else { Add-Res 'AVISO' "tarefa agendada ativa, mas a ultima execucao ($($i.LastRunTime)) terminou com codigo $($i.LastTaskResult): veja agente.log" }
    }
    try {
        $det = @(Get-MpThreatDetection -ErrorAction Stop | Where-Object { ($_.Resources -join ' ') -match 'nginx-acesso-restrito' })
        if ($det) { Add-Res 'ERRO' "o antivirus (Defender) detectou/bloqueou arquivos do agente ($($det.Count) ocorrencia(s)); veja Seguranca do Windows > Historico de protecao" }
        else { Add-Res 'OK' 'antivirus (Defender): nenhuma deteccao nos arquivos do agente' }
    } catch { Add-Res 'AVISO' 'antivirus: nao foi possivel consultar o Defender (outro antivirus?); confira se ele nao bloqueia o PowerShell do agente' }
    if (-not (Test-Path (Join-Path $PSScriptRoot 'agente-ubs.ps1'))) { Add-Res 'ERRO' 'arquivo do agente ausente (quarentena do antivirus?)' }
    $resumo = $(if ($erros) { "Diagnostico do agente: $erros problema(s)." } else { 'Diagnostico do agente: tudo OK.' })
    Write-Host "== $resumo"
    try { [IO.File]::WriteAllText((Join-Path $Dir 'diagnostico.txt'), (($res -join "`r`n") + "`r`n== $resumo`r`n"), $utf8) } catch { }
    Write-Log $resumo
    Write-Evento ($resumo + "`n" + ($res -join "`n")) $(if ($erros) { 'Error' } else { 'Information' })
    exit $(if ($erros) { 1 } else { 0 })
}

# ---------------------------------------------------------------- ciclo normal
try {
    $c = Get-Conf; Initialize-Tls ($c.INSEGURO -eq '1')
    $e = Get-Estado; $tsAgora = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $ip = (Get-IpPublico $c.SERVIDOR)[0]
    if ($ip -eq $e.ip -and ($tsAgora - [int64]$e.envio) -lt [int]$c.INTERVALO -and -not $e.falhando) { exit 0 }   # nada a fazer
    Send-Sinal $c $ip
    if ($ip -ne $e.ip) { Write-Log $(if ($e.ip) { "IP publico mudou de $($e.ip) para ${ip}: servidor atualizado" } else { "IP publico ${ip}: servidor atualizado" }) }
    if ($e.falhando) { Write-Log 'comunicacao com o servidor restabelecida'; Write-Evento "Agente: comunicacao com o servidor restabelecida (IP $ip)." 'Information' }
    Save-Estado $ip $tsAgora $false
} catch {
    $e = Get-Estado
    Write-Log "falha: $($_.Exception.Message)"
    if (-not $e.falhando) { Write-Evento "Agente da UBS: falha ao avisar o servidor ($($_.Exception.Message)). Rode o diagnostico: agente-ubs.ps1 -Diagnostico" }
    Save-Estado ([string]$e.ip) ([int64]$e.envio) $true
    exit 1
}
