# Biblioteca de backup e reversao (Windows), usada por instalar.ps1 e reverter.ps1.
# Conhece TODOS os itens que a proxy altera na pasta do nginx. Cada backup guarda
# esses itens como estavam; a reversao devolve exatamente aquele estado (o que
# nao existia e removido). Certificados atuais sao mantidos, exceto em -Remover.
# O nginx.conf ORIGINAL (antes da primeira instalacao) fica guardado em
# backup-acesso-restrito\nginx.conf.original e volta no -Remover.

$ArItens = @('conf\nginx.conf', 'conf\acesso-restrito', 'html\acme', 'html\__erro', 'ssl', 'recarregar-nginx.bat')
$ArManter = 15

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
    $base = Join-Path $raiz ((Get-Date -Format 'yyyyMMdd-HHmmss') + "-$Motivo"); $d = $base; $n = 0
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
    [IO.File]::WriteAllText((Join-Path $d 'info.txt'), "data=$(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')`nmotivo=$Motivo`ndominios=$($dom -join ' ')")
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
