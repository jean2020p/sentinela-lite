# Sentinela Lite - verificacao previa (Windows). Confere TUDO o que a proxy (ou o agente,
# com -Agente) precisa ANTES de mudar qualquer coisa; nao altera nada (so le).
# Os instaladores rodam esta verificacao antes de copiar qualquer arquivo; se houver
# impedimento, param sem ter mexido na maquina. A parte, para conferir uma maquina:
#   powershell -ExecutionPolicy Bypass -File verificar-requisitos.ps1 [-Agente]
# Saida: 0 = pode instalar (pode haver avisos); 1 = ha impedimento.
#   [FALTA] impedimento   [AVISO] segue, mas confira
# Escrito para rodar ate em PowerShell antigo (2.0): precisa conseguir DIZER que e antigo.
param([switch]$Agente, [string]$Saida = '', [string]$Pasta = '')
$ErrorActionPreference = 'Continue'
$script:linhas = @(); $script:falta = 0; $script:aviso = 0
function Ok([string]$m) { $script:linhas += "[OK]      $m" }
function Aviso([string]$m) { $script:linhas += "[AVISO]   $m"; $script:aviso++ }
function Falta([string]$m) { $script:linhas += "[FALTA]   $m"; $script:falta++ }
function Test-Comando([string]$c) { return [bool](Get-Command $c -ErrorAction SilentlyContinue) }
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
$quem = $(if ($Agente) { 'agente da UBS' } else { 'proxy' })
$script:linhas += "== Sentinela Lite ($quem): verificacao previa ($(Get-HoraBr) horario de Brasilia)"

# ---- quem executa ---------------------------------------------------------------------
$adm = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($adm) { Ok 'executando como Administrador' } else { Falta 'execute como Administrador' }

# ---- Windows ----------------------------------------------------------------------------
$v = [Environment]::OSVersion.Version
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
$nome = "$($cv.ProductName) (build $($cv.CurrentBuild))"
if ($v.Major -ge 10) { Ok "Windows: $nome" }
elseif ($v.Major -eq 6 -and $v.Minor -ge 2) { Aviso "Windows: $nome. Funciona, mas nao e testado: o recomendado e Windows 10/11 ou Windows Server 2016 ou mais novo" }
else { Falta "Windows: $nome. Precisa de Windows 8 / Server 2012 ou mais novo (recomendado: Windows 10/11 ou Server 2016+)" }
if ([Environment]::Is64BitOperatingSystem) { Ok 'Windows de 64 bits' } else { Falta 'Windows de 32 bits: o Sentinela Lite precisa de Windows de 64 bits' }

# ---- PowerShell e .NET ----------------------------------------------------------------------
$psv = $PSVersionTable.PSVersion
if ($psv.Major -gt 5 -or ($psv.Major -eq 5 -and $psv.Minor -ge 1)) { Ok "PowerShell $psv" }
else { Falta "PowerShell $($psv): precisa do 5.1 (instale o Windows Management Framework 5.1 da Microsoft)" }
$rel = 0; $nd = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue
if ($nd -and $nd.Release) { $rel = [int]$nd.Release }
if ($rel -ge 394802) { Ok ".NET Framework 4.6.2 ou mais novo (release $rel)" }
else { Falta ".NET Framework 4.6.2 ou mais novo nao encontrado (instale o .NET Framework 4.8 da Microsoft)" }
$modo = $ExecutionContext.SessionState.LanguageMode
if ("$modo" -eq 'FullLanguage') { Ok 'PowerShell sem restricao de linguagem' }
else { Falta "PowerShell em modo restrito ($modo, por AppLocker/WDAC/politica): os scripts da protecao nao rodam" }
foreach ($esc in 'MachinePolicy', 'UserPolicy') {
    $p = "$(Get-ExecutionPolicy -Scope $esc)"
    if ($p -eq 'AllSigned' -or $p -eq 'Restricted') { Falta "politica de grupo ($esc) exige scripts assinados ou bloqueia scripts ($p): libere os scripts do Sentinela Lite na GPO ou use RemoteSigned" }
}

# ---- comandos e servicos do Windows ----------------------------------------------------------
$cmds = @('Register-ScheduledTask', 'New-ScheduledTaskAction', 'Get-ScheduledTask')
if (-not $Agente) { $cmds += @('Get-NetFirewallRule', 'New-NetFirewallRule', 'Get-NetTCPConnection', 'Get-NetFirewallProfile') }
$sem = @($cmds | Where-Object { -not (Test-Comando $_) })
if ($sem.Count -eq 0) { Ok ('comandos de tarefas agendadas' + $(if (-not $Agente) { ', firewall e conexoes' } else { '' })) }
else { Falta "comandos do Windows ausentes: $($sem -join ', ') (Windows antigo ou PowerShell sem os modulos ScheduledTasks/NetSecurity)" }
$svc = Get-WmiObject Win32_Service -ErrorAction SilentlyContinue
function Get-Svc([string]$n) { $svc | Where-Object { $_.Name -eq $n } | Select-Object -First 1 }
$s = Get-Svc 'Schedule'
if ($s -and $s.State -eq 'Running') { Ok 'Agendador de Tarefas em execucao' } else { Falta 'servico Agendador de Tarefas (Schedule) parado ou ausente' }
if (-not $Agente) {
    $s = Get-Svc 'MpsSvc'
    if ($s -and $s.StartMode -ne 'Disabled') { Ok 'servico do Firewall do Windows disponivel' }
    else { Falta 'servico do Firewall do Windows (MpsSvc) desativado: a protecao das portas internas depende dele' }
}

# ---- portas (so a proxy) ----------------------------------------------------------------------
if (-not $Agente -and (Test-Comando 'Get-NetTCPConnection')) {
    $nossoExe = $(if ($Pasta) { (Join-Path $Pasta 'nginx.exe') } else { '' })
    function Get-Donos([int]$porta) {
        $r = @()
        foreach ($c in @(Get-NetTCPConnection -State Listen -LocalPort $porta -ErrorAction SilentlyContinue)) {
            $pr = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue
            $caminho = ''; try { $caminho = $pr.Path } catch { }
            $r += New-Object PSObject -Property @{ Pid = $c.OwningProcess; Nome = $(if ($pr) { $pr.ProcessName } else { '?' }); Caminho = "$caminho" }
        }
        return $r
    }
    $saisAqui = (Test-Path 'C:\sais\.env') -or [bool](Get-Service 'SAISRelatorios' -ErrorAction SilentlyContinue)
    foreach ($porta in 80, 443) {
        $donos = @(Get-Donos $porta)
        if ($donos.Count -eq 0) { Ok "porta $porta livre"; continue }
        $outros = @($donos | Where-Object {
            -not ($_.Nome -eq 'nginx' -and ((-not $nossoExe) -or $_.Caminho -eq $nossoExe -or $_.Caminho -like '*nginx-acesso-restrito*')) -and
            -not ($_.Caminho -like '*\e-SUS\*') -and
            -not ($_.Nome -eq 'node' -and $saisAqui)
        })
        # e-SUS ou SAIS nelas: a instalacao nao mexe; o painel oferece ajustar depois, com backup
        if ($outros.Count -eq 0) { Ok "porta $porta livre para a proxy (ou com o e-SUS/SAIS: nada muda agora; o painel oferece ajustar depois, com backup)"; continue }
        $desc = @(foreach ($o in $outros) {
            if ($o.Pid -eq 4) {
                $iis = Get-Svc 'W3SVC'
                if ($iis -and $iis.State -eq 'Running') { 'IIS (servico W3SVC)' } else { 'servico do Windows pelo http.sys (veja: netsh http show servicestate)' }
            } else { "$($o.Nome) (PID $($o.Pid))" }
        }) | Select-Object -Unique
        Falta "porta $porta ocupada por: $($desc -join ', '). Libere a porta (ex.: no IIS, pare o site padrao ou mude a porta dele) e rode de novo"
    }
    # portas internas (127.0.0.1): livres ou ja da propria proxy
    $ev = @{}; if ($Pasta) { foreach ($ea in @((Join-Path $Pasta 'proxy\.env'), (Join-Path $Pasta 'proxy\painel.env'))) { if (Test-Path $ea) { foreach ($l in [IO.File]::ReadAllLines($ea)) { if ($l -match '^\s*([A-Z_]+)=(.*)$') { $ev[$Matches[1]] = $Matches[2].Trim().Trim('"') } } } } }
    $internas = @(@{ P = $(if ($ev['INSPECAO_PORTA']) { $ev['INSPECAO_PORTA'] } else { '18089' }); D = 'inspecao do GraphQL'; E = 'nginx' })
    if ($ev['OUVINTE'] -eq '1') { $internas += @{ P = $(if ($ev['OUVINTE_PORTA']) { $ev['OUVINTE_PORTA'] } else { '18090' }); D = 'ouvinte dos agentes'; E = 'powershell' } }
    if ($ev['PAINEL'] -ne '0') {   # o painel e a tela de configuracao: sem essas portas, nao abre
        $internas += @{ P = $(if ($ev['PAINEL_PORTA']) { $ev['PAINEL_PORTA'] } else { '18091' }); D = 'painel administrativo'; E = 'python' }
        $internas += @{ P = $(if ($ev['PAINEL_PORTA_REDE']) { $ev['PAINEL_PORTA_REDE'] } else { '8090' }); D = 'painel pela rede interna'; E = 'nginx' }
    }
    foreach ($i in $internas) {
        # nginx e python: so os da propria proxy (outro Python ou nginx na porta do painel impede)
        $donos = @(Get-Donos ([int]$i.P) | Where-Object { $_.Nome -ne $i.E -or ($i.E -in 'nginx', 'python' -and $_.Caminho -and $_.Caminho -notlike '*nginx-acesso-restrito*') })
        if ($donos.Count -eq 0) { Ok "porta $($i.P) livre ou da propria proxy ($($i.D))" }
        else { Falta "porta $($i.P) ($($i.D)) ocupada por: $(@($donos | ForEach-Object { $_.Nome }) -join ', ')" }
    }
}

# ---- disco, firewall ligado, internet ---------------------------------------------------------------
$disco = Get-WmiObject Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'" -ErrorAction SilentlyContinue
if ($disco) {
    $mb = [int]($disco.FreeSpace / 1MB)
    if ($mb -lt 300) { Falta "pouco espaco no disco $($env:SystemDrive) - $mb MB (minimo 300 MB)" }
    elseif ($mb -lt 1024) { Aviso "pouco espaco no disco $($env:SystemDrive) - $mb MB (recomendado 1 GB)" }
    else { Ok "espaco no disco $($env:SystemDrive) - $mb MB" }
} else { Aviso "nao deu para conferir o espaco em $($env:SystemDrive)" }
try { $t = Join-Path $env:ProgramData ('.sentinela-teste-' + [Guid]::NewGuid().ToString('N')); [IO.File]::WriteAllText($t, 'x'); Remove-Item $t -Force; Ok 'gravacao em ProgramData' }
catch { Falta "nao da para gravar em $($env:ProgramData) (permissao, disco ou antivirus)" }
if (-not $Agente -and (Test-Comando 'Get-NetFirewallProfile')) {
    $desl = @(Get-NetFirewallProfile -ErrorAction SilentlyContinue | Where-Object { -not $_.Enabled } | ForEach-Object { $_.Name })
    if ($desl.Count) { Aviso "Firewall do Windows desligado em: $($desl -join ', ') (o instalador oferece ligar; desligado, a porta interna do e-SUS fica exposta)" }
}
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $wr = [Net.WebRequest]::Create('https://nginx.org/'); $wr.Timeout = 8000; $wr.Method = 'HEAD'; $resp = $wr.GetResponse(); $resp.Close()
    Ok 'acesso a internet (nginx.org)'
} catch { Aviso 'sem acesso a https://nginx.org: a atualizacao automatica do nginx e o certificado Let''s Encrypt precisam da internet' }
# relogio: conferido contra a hora oficial na internet (nao pelo servico W32Time, que pode estar
# parado ou desativado com a hora certa); o Sentinela usa a hora oficial de qualquer forma
$sit = Get-HoraSituacao (Get-HoraOficial)
if ($sit[0] -eq 'OK') { Ok $sit[1] } else { Aviso $sit[1] }

$script:linhas += "== Verificacao previa: $($script:falta) impedimento(s), $($script:aviso) aviso(s)."
if ($script:falta) { $script:linhas += 'Corrija os itens [FALTA] e rode de novo. NADA foi alterado nesta maquina.' }
$script:linhas | ForEach-Object { Write-Host $_ }
if ($Saida) { try { [IO.File]::WriteAllText($Saida, (($script:linhas -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false))) } catch { } }
exit $(if ($script:falta) { 1 } else { 0 })
