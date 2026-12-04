# Biblioteca de backup e reversao (Windows), usada por instalar.ps1 e reverter.ps1.
# Conhece TODOS os itens que a proxy altera na pasta do nginx. Cada backup guarda
# esses itens como estavam; a reversao devolve exatamente aquele estado (o que
# nao existia e removido). Certificados atuais sao mantidos, exceto em -Remover.
# O nginx.conf ORIGINAL (antes da primeira instalacao) fica guardado em
# backup-acesso-restrito\nginx.conf.original e volta no -Remover.

$ArItens = @('conf\nginx.conf', 'conf\acesso-restrito', 'html\acme', 'html\__erro', 'ssl', 'recarregar-nginx.bat')
$ArManter = 15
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

function Get-ArPastaBackups([string]$Pasta) { Join-Path $Pasta 'backup-acesso-restrito' }

function Invoke-ArNginx([string]$Pasta, [string[]]$Argumentos) {   # @(codigo, saida)
    $psi = New-Object Diagnostics.ProcessStartInfo (Join-Path $Pasta 'nginx.exe'), ($Argumentos -join ' ')
    $psi.WorkingDirectory = $Pasta; $psi.RedirectStandardError = $true; $psi.RedirectStandardOutput = $true; $psi.UseShellExecute = $false
    $p = [Diagnostics.Process]::Start($psi); $s = $p.StandardError.ReadToEnd() + $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
    return @($p.ExitCode, $s)
}
function Test-ArNginxRodando([string]$Pasta) {
    $exe = Join-Path $Pasta 'nginx.exe'
    return (@(Get-Process nginx -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe }).Count -gt 0)
}
function Update-ArNginx([string]$Pasta, [string]$Servico = 'nginx-acesso-restrito') {   # valida e aplica
    $t = Invoke-ArNginx $Pasta @('-t')
    if ($t[0] -ne 0) { Write-Host $t[1]; return $false }
    # Como servico (conta LocalService), o "nginx -s reload" de outra conta e NEGADO
    # (nem administrador abre o sinal de recarga). A tarefa agendada
    # "nginx-acesso-restrito-recarregar" roda como a PROPRIA LocalService e recarrega
    # de forma graciosa: sem reiniciar, sem derrubar conexoes. Sem a tarefa, reinicia.
    $svc = Get-Service $Servico -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') {
        $tarefa = Get-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar' -ErrorAction SilentlyContinue
        if ($tarefa) {
            Start-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar'
            for ($i = 0; $i -lt 60; $i++) {
                Start-Sleep -Milliseconds 500
                if ((Get-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar').State -ne 'Running') { break }
            }
            if ((Get-ScheduledTaskInfo -TaskName 'nginx-acesso-restrito-recarregar').LastTaskResult -eq 0) { Start-Sleep 1; return $true }
            Write-Host 'AVISO: a recarga graciosa falhou; reiniciando o servico.'
        }
        Restart-Service $Servico -Force; Start-Sleep 2
        return ((Get-Service $Servico).Status -eq 'Running')
    }
    if (Test-ArNginxRodando $Pasta) {
        $r = Invoke-ArNginx $Pasta @('-s', 'reload')
        if ($r[0] -ne 0) { Write-Host $r[1]; return $false }
    }
    return $true
}

function New-ArBackup([string]$Pasta, [string]$Motivo) {
    $raiz = Get-ArPastaBackups $Pasta
    New-Item -ItemType Directory -Force $raiz | Out-Null
    # nginx.conf original do pacote do nginx: guardado uma unica vez
    $conf = Join-Path $Pasta 'conf\nginx.conf'; $orig = Join-Path $raiz 'nginx.conf.original'
    if ((Test-Path $conf) -and -not (Test-Path $orig) -and -not (Select-String -Path $conf -Pattern 'GERADO por gerar' -Quiet)) {
        Copy-Item $conf $orig
    }
    $base = Join-Path $raiz ((Get-HoraBr 'yyyyMMdd-HHmmss') + "-$Motivo"); $d = $base; $n = 0
    while (Test-Path $d) { $n++; $d = "$base-$n" }
    New-Item -ItemType Directory $d | Out-Null
    $existiam = @()
    foreach ($i in $ArItens) {
        $src = Join-Path $Pasta $i
        if (Test-Path $src) {
            $dst = Join-Path $d "itens\$i"
            New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
            Copy-Item $src $dst -Recurse -Force
            $existiam += $i
        }
    }
    [IO.File]::WriteAllText((Join-Path $d 'existiam.txt'), ($existiam -join "`n"))
    $dom = @(Get-ChildItem (Join-Path $Pasta 'conf\acesso-restrito\sistemas\*.conf') -ErrorAction SilentlyContinue |
             Select-String -Pattern 'server_name ([^_;][^;]*);' | ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique)
    [IO.File]::WriteAllText((Join-Path $d 'info.txt'), "data=$(Get-HoraBr 'dd/MM/yyyy HH:mm:ss')`nmotivo=$Motivo`ndominios=$($dom -join ' ')")
    # mantem so os $ArManter mais recentes
    @(Get-ChildItem $raiz -Directory | Where-Object { $_.Name -match '^\d{8}-' } | Sort-Object Name -Descending) |
        Select-Object -Skip $ArManter | Remove-Item -Recurse -Force
    return $d
}

# Restore-ArBackup <pasta> <backup | $null>   ($null = remover a proxy)
function Restore-ArBackup([string]$Pasta, [string]$Backup) {
    $remover = [string]::IsNullOrEmpty($Backup)
    $tmp = Join-Path $env:TEMP ('ar-ssl-' + [Guid]::NewGuid().ToString('N'))
    $ssl = Join-Path $Pasta 'ssl'
    if (-not $remover -and (Test-Path $ssl)) { Copy-Item $ssl $tmp -Recurse }   # certificados atuais ficam
    foreach ($i in $ArItens) { $p = Join-Path $Pasta $i; if (Test-Path $p) { Remove-Item $p -Recurse -Force } }
    if (-not $remover) {
        $existiam = @(Get-Content (Join-Path $Backup 'existiam.txt') -ErrorAction SilentlyContinue | Where-Object { $_ })
        foreach ($i in $existiam) {
            $dst = Join-Path $Pasta $i
            New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
            Copy-Item (Join-Path $Backup "itens\$i") $dst -Recurse -Force
        }
        if (Test-Path $tmp) { New-Item -ItemType Directory -Force $ssl | Out-Null; Copy-Item "$tmp\*" $ssl -Recurse -Force; Remove-Item $tmp -Recurse -Force }
    } else {
        $orig = Join-Path (Get-ArPastaBackups $Pasta) 'nginx.conf.original'
        if (Test-Path $orig) { Copy-Item $orig (Join-Path $Pasta 'conf\nginx.conf') -Force }
    }
    return (Update-ArNginx $Pasta)
}

function Show-ArBackups([string]$Pasta) {
    $raiz = Get-ArPastaBackups $Pasta
    if (-not (Test-Path $raiz)) { Write-Host '  (nenhum backup)'; return }
    foreach ($d in @(Get-ChildItem $raiz -Directory | Where-Object { $_.Name -match '^\d{8}-' } | Sort-Object Name -Descending)) {
        $info = @{}; foreach ($l in (Get-Content (Join-Path $d.FullName 'info.txt') -ErrorAction SilentlyContinue)) { if ($l -match '^(\w+)=(.*)$') { $info[$Matches[1]] = $Matches[2] } }
        $dom = $(if ($info['dominios']) { $info['dominios'] } else { '(sem proxy instalada)' })
        Write-Host ("  {0,-36} {1}  {2}" -f $d.Name, $info['data'], $dom)
    }
}
