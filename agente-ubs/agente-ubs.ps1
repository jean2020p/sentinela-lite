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
#   -Testar: botao "Testar" (instalador e menu Iniciar): confere endereco, porta, certificado,
#           relogio e o token (rota /__ar/teste, que NAO altera nada no servidor). Nao envia sinal.
#           -ConfArquivo: testa outra configuracao (a do instalador, antes de instalar);
#           -Saida: grava o resultado tambem num arquivo (o instalador mostra na tela).
param([switch]$Diagnostico, [switch]$Agora, [switch]$CriarIdentidade, [switch]$Testar, [string]$ConfArquivo = '', [string]$Saida = '')
$ErrorActionPreference = 'Stop'
$Dir = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente'
$CONF = Join-Path $Dir 'agente.conf'; $LOG = Join-Path $Dir 'agente.log'; $EST = Join-Path $Dir 'estado.json'
if ($ConfArquivo) { $CONF = $ConfArquivo }
$VERSAO_AG = ''
try { $m = Select-String -Path (Join-Path $Dir 'versao.env') -Pattern '^VERSAO=(\d{1,3}\.\d{1,3}\.\d{1,3})$' -ErrorAction Stop | Select-Object -First 1; if ($m) { $VERSAO_AG = $m.Matches[0].Groups[1].Value } } catch { }
$ORIGEM = 'nginx-acesso-restrito-agente'
$utf8 = New-Object Text.UTF8Encoding($false)

function Write-Log([string]$m) { try { [IO.File]::AppendAllText($LOG, (Get-HoraBr) + "  $m`r`n", $utf8) } catch { }; if ($Diagnostico) { Write-Host $m } }
function Write-Evento([string]$m, [string]$tipo = 'Warning') {
    try { if (-not [Diagnostics.EventLog]::SourceExists($ORIGEM)) { New-EventLog -LogName Application -Source $ORIGEM }; Write-EventLog -LogName Application -Source $ORIGEM -EventId 2001 -EntryType $tipo -Message $m } catch { }
}
function Get-Hex([byte[]]$b) { -join ($b | ForEach-Object { $_.ToString('x2') }) }
function Get-HexBytes([string]$h) { [byte[]]($(for ($i = 0; $i -lt $h.Length; $i += 2) { [Convert]::ToByte($h.Substring($i, 2), 16) })) }
# --- hora oficial (igual em acesso-restrito-backup.ps1, verificar-requisitos.ps1 e agente-ubs.ps1) ---
# O relogio da maquina pode estar errado; o Sentinela usa a hora oficial da internet (Google,
# Microsoft, Cloudflare e NTP.br, a hora legal do Brasil): mediana das fontes que concordam
# (ate 10 s entre si; precisa de 2). Nao altera o relogio do Windows. Exibicao: Brasilia (UTC-3).
function Get-HoraOficial {   # @{ desvio = segundos (oficial - este relogio) ou $null; fontes = concordam; total }
    param([int]$Limite = 4)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $fontes = @('https://www.google.com', 'https://www.microsoft.com', 'https://www.cloudflare.com', 'https://ntp.br')
    $v = @()
    foreach ($u in $fontes) {
        try {
            $q = [Net.HttpWebRequest]::Create($u); $q.Method = 'HEAD'; $q.Timeout = $Limite * 1000; $q.ReadWriteTimeout = $Limite * 1000
            $q.AllowAutoRedirect = $false; $q.UserAgent = 'Sentinela-Lite'
            $t0 = [DateTime]::UtcNow
            try { $r = $q.GetResponse() } catch [Net.WebException] { $r = $_.Exception.Response }
            $t1 = [DateTime]::UtcNow
            if (-not $r) { continue }
            $d = $r.Headers['Date']; $r.Close()
            $f = [DateTime]::ParseExact($d, 'r', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal')
            $v += ($f.AddMilliseconds(500) - $t0.AddTicks([long](($t1 - $t0).Ticks / 2))).TotalSeconds
        } catch { }
    }
    $v = @($v | Sort-Object)
    if ($v.Count -eq 0) { return @{ desvio = $null; fontes = 0; total = $fontes.Count } }
    $med = $v[[int][Math]::Floor(($v.Count - 1) / 2)]
    $bons = @($v | Where-Object { [Math]::Abs($_ - $med) -le 10 })
    if ($bons.Count -lt 2) { return @{ desvio = $null; fontes = $bons.Count; total = $fontes.Count } }
    return @{ desvio = [int][Math]::Round(($bons | Measure-Object -Average).Average); fontes = $bons.Count; total = $fontes.Count }
}
function Get-HoraSituacao($h) {   # @(nivel, texto) para diagnosticos
    if ($null -eq $h.desvio) { return @('AVISO', "nao foi possivel confirmar a hora oficial pela internet (Google, Microsoft, Cloudflare, NTP.br): sem internet? Enquanto isso vale o relogio desta maquina") }
    $a = [Math]::Abs([int]$h.desvio); $lado = $(if ($h.desvio -gt 0) { 'atrasado' } else { 'adiantado' })
    $qto = $(if ($a -ge 3600) { "$([int][Math]::Floor($a / 3600)) h $([int][Math]::Floor(($a % 3600) / 60)) min" } elseif ($a -ge 120) { "$([int][Math]::Floor($a / 60)) min" } else { "$a s" })
    if ($a -le 120) { return @('OK', "relogio certo: hora oficial de Brasilia confirmada por $($h.fontes) de $($h.total) fontes (diferenca de $qto)") }
    return @('AVISO', "relogio desta maquina $qto $lado em relacao a hora oficial de Brasilia ($($h.fontes) de $($h.total) fontes): o Sentinela compensa sozinho, mas acerte a hora do Windows (Configuracoes > Hora e idioma > Sincronizar agora)")
}
function Get-HoraBr([string]$Formato = 'dd/MM/yyyy HH:mm:ss') {   # agora, no horario de Brasilia
    $d = 0; if ($script:HoraDesvio) { $d = [int]$script:HoraDesvio }
    return [DateTime]::UtcNow.AddSeconds($d).AddHours(-3).ToString($Formato, [Globalization.CultureInfo]::InvariantCulture)
}
# --- fim da hora oficial ---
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
function Get-Maquina([switch]$Criar, [switch]$SemGravar) {   # @{id; nome; placa}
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
    $m = @{ id = (Get-Sha "nginx-acesso-restrito:$base").Substring(0, 32); guid = (Get-Sha "guid:$guid"); placa = $placa; criado = (Get-HoraBr 'dd/MM/yyyy HH:mm') }
    if ($SemGravar) { return @{ id = $m.id; nome = $env:COMPUTERNAME; placa = $placa } }   # teste antes de instalar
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
function Send-Assinado($c, [string]$ip, [string]$rota = '/__ar/sinal', $mq = $null) {   # devolve o corpo da resposta
    $ts = [string]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + [int]$script:HoraDesvio)   # hora oficial
    $rng =New-Object Security.Cryptography.RNGCryptoServiceProvider; $nb = New-Object byte[] 16; $rng.GetBytes($nb); $nonce = Get-Hex $nb
    if (-not $mq) { $mq = Get-Maquina }
    $nome = ($mq.nome -replace '[^A-Za-z0-9_.-]', '')
    $corpo = '{"unidade":"' + $c.UNIDADE + '","ip":"' + $ip + '","nonce":"' + $nonce + '","maquina":"' + $mq.id + '","nome":"' + $nome + '","placa":"' + ($mq.placa -replace '[^A-Za-z0-9 *]', '') + '"'
    if ($VERSAO_AG) { $corpo += ',"versao":"' + $VERSAO_AG + '"' }
    $corpo += '}'
    $cb = $utf8.GetBytes($corpo)
    $sha = Get-Hex ([Security.Cryptography.SHA256]::Create().ComputeHash($cb))
    $h = New-Object Security.Cryptography.HMACSHA256 (, (Get-HexBytes $c.TOKEN))
    $sig = Get-Hex ($h.ComputeHash($utf8.GetBytes("POST`n$rota`n$sha`n$ts`n$($c.UNIDADE)")))
    $r = Invoke-WebRequest -UseBasicParsing "$($c.SERVIDOR)$rota" -Method Post -Body $cb -ContentType 'application/json' -TimeoutSec 15 `
        -Headers @{ 'X-AR-Unidade' = $c.UNIDADE; 'X-AR-Ts' = $ts; 'X-AR-Assinatura' = $sig }
    if ($r.Content -is [byte[]]) { return $utf8.GetString($r.Content) }
    return [string]$r.Content
}
# Hora do agente: a oficial (internet), guardada por 6 h em hora.json; se as fontes estiverem
# bloqueadas na rede da UBS, a do servidor Sentinela (cabecalho Date). O relogio do Windows nao muda.
$script:HoraDesvio = 0; $script:HoraFontes = 0; $HORA = Join-Path $Dir 'hora.json'
function Get-DesvioServidor([string]$d) {
    try { return [int][Math]::Round(([DateTime]::ParseExact($d, 'r', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal').AddMilliseconds(500) - [DateTime]::UtcNow).TotalSeconds) } catch { return $null }
}
function Set-HoraAgente([string]$dataServidor, [switch]$Renovar) {   # define $script:HoraDesvio; devolve a origem
    $g = $null; try { if (Test-Path $HORA) { $g = [IO.File]::ReadAllText($HORA, $utf8) | ConvertFrom-Json } } catch { }
    $agora = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    # guardada vale 6 h; com -Renovar (diagnostico, falha no ultimo envio), 10 min
    if ($g -and [Math]::Abs($agora - [int64]$g.medido) -lt $(if ($Renovar) { 600 } else { 21600 })) { $script:HoraDesvio = [int]$g.desvio; $script:HoraFontes = [int]$g.fontes; return 'oficial' }
    $h = Get-HoraOficial 4
    if ($null -ne $h.desvio) {
        $script:HoraDesvio = [int]$h.desvio; $script:HoraFontes = $h.fontes
        try { [IO.File]::WriteAllText($HORA, (ConvertTo-Json @{ desvio = $h.desvio; fontes = $h.fontes; total = $h.total; medido = $agora } -Compress), $utf8) } catch { }
        return 'oficial'
    }
    $ds = $(if ($dataServidor) { Get-DesvioServidor $dataServidor } else { $null })
    if ($null -ne $ds) { $script:HoraDesvio = $ds; return 'servidor' }
    if ($g) { $script:HoraDesvio = [int]$g.desvio; $script:HoraFontes = [int]$g.fontes; return 'oficial' }
    $script:HoraDesvio = 0; return 'relogio'
}
function Send-Sinal($c, [string]$ip) {
    if ((Send-Assinado $c $ip '/__ar/sinal') -notmatch '"ok":\s*true') { throw 'resposta inesperada do servidor' }
}
# Teste de conexao (botao "Testar"): cada passo diz o que falhou, em linguagem simples.
function Invoke-Teste {
    $L = New-Object System.Collections.Generic.List[string]; $ok = $true
    function Add-L([string]$n, [string]$m) { $L.Add(('[{0}]' -f $n).PadRight(9) + $m); Write-Host (('[{0}]' -f $n).PadRight(9) + $m) }
    try { $c = Get-Conf } catch { Add-L 'FALHA' "configuracao nao encontrada ($CONF)"; return @($false, $L) }
    if ($c.SERVIDOR -notmatch '^https://[A-Za-z0-9.:-]+$') { Add-L 'FALHA' 'endereco do servidor invalido: precisa comecar com https://'; return @($false, $L) }
    if ($c.UNIDADE -cnotmatch '^[A-Z][A-Z0-9_]{1,30}$') { Add-L 'FALHA' "unidade invalida: '$($c.UNIDADE)' (ex.: UBS_CENTRO)"; return @($false, $L) }
    if ($c.TOKEN -cnotmatch '^[0-9a-f]{64}$') { Add-L 'FALHA' 'token invalido (64 caracteres de 0-9 e a-f, gerado na maquina principal)'; return @($false, $L) }
    Write-Host "Testando a conexao com $($c.SERVIDOR) (unidade $($c.UNIDADE))"
    $hp = $c.SERVIDOR.Substring(8); $h = ($hp -split ':')[0]; $porta = 443; if ($hp -match ':(\d+)$') { $porta = [int]$Matches[1] }
    try { $ips = @([Net.Dns]::GetHostAddresses($h) | ForEach-Object { $_.IPAddressToString } | Select-Object -First 3); Add-L 'OK' "endereco encontrado (DNS: $($ips -join ', '))" }
    catch { Add-L 'FALHA' "endereco nao encontrado (DNS): confira o que foi digitado ($h)"; return @($false, $L) }
    $tcp = New-Object Net.Sockets.TcpClient
    try {
        $ar = $tcp.BeginConnect($h, $porta, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(10000)) { Add-L 'FALHA' "sem resposta em 10 s: algum firewall esta bloqueando o caminho ate ${h}:$porta"; return @($false, $L) }
        $tcp.EndConnect($ar)
    } catch { Add-L 'FALHA' "conexao recusada: a porta $porta de $h nao esta aberta (firewall da UBS ou do servidor)"; return @($false, $L) }
    finally { $tcp.Close() }
    Initialize-Tls ($c.INSEGURO -eq '1')
    try { $r = Invoke-WebRequest -UseBasicParsing "$($c.SERVIDOR)/__ar/ip" -TimeoutSec 15 }
    catch [Net.WebException] {
        $st = $_.Exception.Status
        if ($st -eq 'TrustFailure') { Add-L 'FALHA' "certificado invalido ou de outro site: confira o endereco (o servidor precisa de certificado valido para $h)" }
        elseif ($st -eq 'SecureChannelFailure') { Add-L 'FALHA' "falha ao estabelecer a conexao segura (TLS) com ${h}:$porta" }
        elseif ($_.Exception.Response) { Add-L 'FALHA' "o endereco respondeu (HTTP $([int]$_.Exception.Response.StatusCode)), mas nao como o servidor dos agentes: confira o endereco e a porta, e se o ouvinte esta ligado no servidor (OUVINTE=1)" }
        else { Add-L 'FALHA' "erro de comunicacao com ${h}:$porta ($($_.Exception.Message))" }
        return @($false, $L)
    }
    if ($c.INSEGURO -eq '1') { Add-L 'AVISO' 'certificado NAO conferido (INSEGURO=1, so para teste)' } else { Add-L 'OK' "conexao segura (certificado valido para $h)" }
    $ip = $(if ($r.Content -is [byte[]]) { $utf8.GetString($r.Content) } else { [string]$r.Content }).Trim(); $o = $null
    if (-not [Net.IPAddress]::TryParse($ip, [ref]$o)) { Add-L 'FALHA' 'o endereco respondeu, mas nao como o servidor dos agentes: confira o endereco e a porta'; return @($false, $L) }
    Add-L 'OK' "servidor Sentinela respondeu; IP desta rede visto pelo servidor: $ip"
    $hOf = Get-HoraOficial 4
    if ($null -ne $hOf.desvio) { $script:HoraDesvio = [int]$hOf.desvio; $sit = Get-HoraSituacao $hOf; Add-L $(if ($sit[0] -eq 'OK') { 'OK' } else { 'AVISO' }) $sit[1] }
    else {
        $ds = Get-DesvioServidor ([string]$r.Headers['Date'])
        if ($null -ne $ds) { $script:HoraDesvio = $ds; Add-L 'AVISO' "hora oficial indisponivel nesta rede (Google, Microsoft, Cloudflare e NTP.br bloqueados?): o agente usa a hora do servidor Sentinela (diferenca de $([Math]::Abs($ds)) s)" }
        else { Add-L 'AVISO' 'nao foi possivel confirmar a hora (nem oficial, nem do servidor): vale o relogio deste computador' }
    }
    if ($ok) {
        if ([string]$r.Headers['X-AR-Recursos'] -match 'teste') {
            try { $mq = Get-Maquina -Criar -SemGravar } catch { Add-L 'FALHA' $_.Exception.Message; return @($false, $L) }
            try {
                $resp = Send-Assinado $c $ip '/__ar/teste' $mq
                $vinc = ''; if ($resp -match '"vinculo":\s*"([a-z]+)"') { $vinc = $Matches[1] }
                switch ($vinc) {
                    'livre' { Add-L 'OK' "token aceito para $($c.UNIDADE); maquina: livre (sera vinculada a este computador no primeiro sinal)" }
                    'este' { Add-L 'OK' "token aceito para $($c.UNIDADE); esta maquina e a vinculada a unidade" }
                    'outro' { Add-L 'FALHA' "token certo, mas a unidade $($c.UNIDADE) esta vinculada a OUTRO computador: peca ao administrador para desvincular (acesso-restrito agente desvincular $($c.UNIDADE))"; $ok = $false }
                    default { Add-L 'OK' "token aceito para $($c.UNIDADE)" }
                }
            } catch { Add-L 'FALHA' 'o servidor recusou o token: confira a unidade e o token (ou o token foi revogado)'; $ok = $false }
        } else { Add-L 'AVISO' 'conexao OK, mas o servidor e de uma versao anterior e nao permite testar o token (atualize o servidor para o teste completo)' }
    }
    return @($ok, $L)
}
function Get-Estado { if (Test-Path $EST) { try { return ([IO.File]::ReadAllText($EST, $utf8) | ConvertFrom-Json) } catch { } }; return [pscustomobject]@{ ip = ''; envio = 0; falhando = $false } }
function Save-Estado([string]$ip, [int64]$envio, [bool]$falhando) { [IO.File]::WriteAllText($EST, (ConvertTo-Json @{ ip = $ip; envio = $envio; falhando = $falhando } -Compress), $utf8) }

if ($CriarIdentidade) { $m = Get-Maquina -Criar; Write-Host "Identidade da maquina: $($m.id.Substring(0,12)) ($($m.nome), placa $($m.placa))"; exit 0 }

# ---------------------------------------------------------------- teste de conexao
if ($Testar) {
    $res = Invoke-Teste; $ok = [bool]$res[0]; $linhas = $res[1]
    $fim = $(if ($ok) { 'Resultado: CONECTADO COM SUCESSO' } else { 'Resultado: FALHOU (veja acima)' })
    Write-Host $fim
    if ($Saida) { try { [IO.File]::WriteAllText($Saida, (($linhas -join "`r`n") + "`r`n" + $fim + "`r`n"), $utf8) } catch { } }
    exit $(if ($ok) { 0 } else { 1 })
}

# ---------------------------------------------------------------- verificacao de emergencia
if ($Agora) {
    $pub = Join-Path $env:ProgramData 'nginx-acesso-restrito-agente-publico'
    New-Item -ItemType Directory -Force $pub | Out-Null
    $linhas = New-Object System.Collections.Generic.List[string]; $ok = $true
    $linhas.Add("Verificacao feita em $(Get-HoraBr) (horario de Brasilia)")
    try {
        $c = Get-Conf; Initialize-Tls ($c.INSEGURO -eq '1'); $e = Get-Estado
        $linhas.Add("Unidade: $($c.UNIDADE)   Servidor: $($c.SERVIDOR)")
        $ipr = Get-IpPublico $c.SERVIDOR; $ip = $ipr[0]
        $linhas.Add('Comunicacao com o servidor: OK')
        $orig = Set-HoraAgente ([string]$ipr[1]) -Renovar
        $linhas.Add("Hora: $(if ($orig -eq 'servidor') { 'a do servidor Sentinela (hora oficial bloqueada nesta rede)' } elseif ($orig -eq 'relogio') { 'a deste computador (hora oficial indisponivel)' } else { 'oficial de Brasilia (internet)' })")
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
    Write-Host "== Diagnostico do agente da UBS ($(Get-HoraBr), horario de Brasilia) =="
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
            $orig = Set-HoraAgente ([string]$ipr[1]) -Renovar
            if ($orig -eq 'oficial') { $sit = Get-HoraSituacao @{ desvio = $script:HoraDesvio; fontes = $script:HoraFontes; total = 4 }; Add-Res $sit[0] $sit[1] }
            elseif ($orig -eq 'servidor') { Add-Res 'AVISO' "hora oficial indisponivel nesta rede (Google, Microsoft, Cloudflare e NTP.br bloqueados?): o agente usa a hora do servidor Sentinela (diferenca de $([Math]::Abs($script:HoraDesvio)) s)" }
            else { Add-Res 'AVISO' 'nao foi possivel confirmar a hora (nem oficial, nem do servidor): vale o relogio deste computador' }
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
    $ipr = Get-IpPublico $c.SERVIDOR; $ip = $ipr[0]
    if ($ip -eq $e.ip -and ($tsAgora - [int64]$e.envio) -lt [int]$c.INTERVALO -and -not $e.falhando) { exit 0 }   # nada a fazer
    [void](Set-HoraAgente ([string]$ipr[1]) -Renovar:([bool]$e.falhando))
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
