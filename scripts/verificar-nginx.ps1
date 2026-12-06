# Verifica se o nginx (Windows) tem vulnerabilidades conhecidas.
# 1) Consulta os avisos oficiais em https://nginx.org/en/security_advisories.html
# 2) Sem internet (ou -Offline), usa versoes-seguras.conf (lista local).
# Saida: 0 = ok, 1 = vulneravel.   -EventLog: registra aviso no Log de Eventos.
# Uso (na pasta do nginx):  powershell -ExecutionPolicy Bypass -File .\verificar-nginx.ps1
param([string]$Nginx = (Join-Path $PSScriptRoot 'nginx.exe'), [switch]$Offline, [switch]$EventLog)

function Write-Registro([string]$m, [string]$tipo = 'Warning') {
    Write-Host $m
    if (-not $EventLog) { return }
    try {
        if (-not [Diagnostics.EventLog]::SourceExists('nginx-acesso-restrito')) { New-EventLog -LogName Application -Source 'nginx-acesso-restrito' }
        Write-EventLog -LogName Application -Source 'nginx-acesso-restrito' -EventId 1001 -EntryType $tipo -Message $m
    } catch { }
}
function Get-Num([string]$x) { $p = ($x.Split('.') + @('0', '0', '0'))[0..2]; return [int64]$p[0] * 100000000 + [int64]$p[1] * 10000 + [int64]$p[2] }
function Get-Ramo([string]$x) { $p = $x.Split('.'); return "$($p[0]).$($p[1])" }

if (-not (Test-Path $Nginx)) { Write-Host "nginx.exe nao encontrado: $Nginx"; exit 1 }
$psi = New-Object Diagnostics.ProcessStartInfo $Nginx, '-v'
$psi.RedirectStandardError = $true; $psi.UseShellExecute = $false
$p = [Diagnostics.Process]::Start($psi); $texto = $p.StandardError.ReadToEnd(); $p.WaitForExit()
if ($texto -notmatch '(\d+\.\d+\.\d+)') { Write-Host "Versao nao identificada: $texto"; exit 1 }
$v = $Matches[1]

$afetam = @(); $html = $null; $respostaOnline = $false; $onlineOk = $false
if (-not $Offline) {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $html = (Invoke-WebRequest -UseBasicParsing -TimeoutSec 20 'https://nginx.org/en/security_advisories.html').Content
        $respostaOnline = $true
    } catch { $html = $null }
}
if ($respostaOnline) {
    $cvesLidas = 0
    if ($html) {
        foreach ($linha in ($html -split "`n" | Where-Object { $_ -match '^<li><p>.*Vulnerable:' })) {
            $campos = ($linha -replace '<br>', '|' -replace '<[^>]+>', '').Split('|')
            $cve = ''; $nv = ''; $vu = ''
            foreach ($c in $campos) {
                $c = $c.Trim()
                if ($c -match '^CVE-') { $cve = $c }
                elseif ($c -match '^Not vulnerable:\s*(.*)$') { $nv = $Matches[1].Trim() }
                elseif ($c -cmatch '^Vulnerable:\s*(.*)$') { $vu = $Matches[1].Trim() }
            }
            if (-not $cve -or -not $vu) { continue }
            $cvesLidas++
            if ($vu -eq 'all') { continue }
            $afetado = $false
            foreach ($f in ($vu -split ',\s*')) {
                $f = $f -replace '^nginx/Windows\s*', ''          # avisos so do Windows valem aqui
                $ab = $f.Split('-'); if ($ab.Count -eq 1) { $ab = @($ab[0], $ab[0]) }
                if ($ab[0] -notmatch '^[\d.]+$' -or $ab[1] -notmatch '^[\d.]+$') { continue }
                if ((Get-Num $v) -ge (Get-Num $ab[0]) -and (Get-Num $v) -le (Get-Num $ab[1])) { $afetado = $true }
            }
            if (-not $afetado) { continue }
            $oks = @($nv -split ',\s*' | Where-Object { $_ -match '^[\d.]+\+$' } | ForEach-Object { $_.TrimEnd('+') })
            $maior = 0; foreach ($x in $oks) { if ((Get-Num $x) -gt $maior) { $maior = Get-Num $x } }
            foreach ($x in $oks) {
                if (((Get-Ramo $x) -eq (Get-Ramo $v) -and (Get-Num $v) -ge (Get-Num $x)) -or ((Get-Num $x) -eq $maior -and (Get-Num $v) -ge (Get-Num $x))) { $afetado = $false }
            }
            if ($afetado) { $afetam += $cve }
        }
    }
    if ($cvesLidas -gt 0) {
        $onlineOk = $true
        Write-Host "nginx instalado: $v   (avisos: nginx.org online)"
    } else {
        $afetam = @()
        Write-Host 'AVISO: consulta a nginx.org retornou resposta sem avisos CVE reconheciveis (formato alterado ou portal cativo); usando lista local.'
    }
}
if (-not $onlineOk) {
    $cfg = @{}
    foreach ($f in (Join-Path $PSScriptRoot 'conf\acesso-restrito\versoes-seguras.conf'), (Join-Path $PSScriptRoot 'versoes-seguras.conf')) {
        if (Test-Path $f) { foreach ($l in Get-Content $f) { if ($l -match '^(\w+)=(.+)$') { $cfg[$Matches[1]] = $Matches[2].Trim() } }; break }
    }
    if (-not $cfg['NGINX_MINIMO_STABLE']) { Write-Host 'Sem acesso ao nginx.org e versoes-seguras.conf nao encontrado.'; exit 1 }
    $st = $cfg['NGINX_MINIMO_STABLE']; $ml = $cfg['NGINX_MINIMO_MAINLINE']
    Write-Host "nginx instalado: $v   (SEM acesso ao nginx.org: lista local - minimo stable $st / mainline $ml)"
    if (-not ((Get-Num $v) -ge (Get-Num $ml) -or ((Get-Ramo $v) -eq (Get-Ramo $st) -and (Get-Num $v) -ge (Get-Num $st)))) {
        $afetam += '(lista local: abaixo do minimo seguro)'
    }
}

if ($afetam.Count -eq 0) { Write-Host 'OK: versao sem vulnerabilidades conhecidas.'; exit 0 }
Write-Registro "nginx $v VULNERAVEL: afetado por: $($afetam -join ' '). Atualize: atualizar-nginx.ps1 (ou baixe em https://nginx.org/en/download.html)." 'Warning'
exit 1
