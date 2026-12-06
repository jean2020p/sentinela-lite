# acesso-restrito - zonas de seguranca e bloqueio de IPs da proxy (Windows).
# Uso (na pasta do nginx; pede elevacao sozinho):
#   .\acesso-restrito.ps1                                  menu interativo
#   .\acesso-restrito.ps1 consultar <IP>                   bloqueado? zona? acessa quais sistemas?
#   .\acesso-restrito.ps1 liberar  <IP|faixa> <ZONA> [comentario]
#   .\acesso-restrito.ps1 bloquear <IP|faixa> [motivo] [--expira 24h]   (validade: 30m, 24h, 7d)
#   .\acesso-restrito.ps1 remover  <IP|faixa>
#   .\acesso-restrito.ps1 bloqueios                        quem bloqueou, quando, validade (manuais e automaticos)
#   .\acesso-restrito.ps1 desbloquear <IP|faixa> [--falso-positivo]   com --falso-positivo o bloqueio
#                                                          automatico nao pega mais esse IP
#   .\acesso-restrito.ps1 falso-positivo listar|remover <IP>
#   .\acesso-restrito.ps1 listar
#   .\acesso-restrito.ps1 agente novo|listar|revogar|desvincular [UNIDADE]   (OUVINTE=1)
#   .\acesso-restrito.ps1 diagnostico      confere se tudo consegue rodar (tambem diario)
#   .\acesso-restrito.ps1 config mostrar|situacao|aplicar <arq>|confirmar <id>|reverter <id>   (usado pelo painel)
#   .\acesso-restrito.ps1 sistemas detectar [--backup] | ajustar esus|sais | reverter esus|sais
#                                          e-SUS e SAIS deste servidor (detectar so le; o resto a pedido)
#   .\acesso-restrito.ps1 backups listar | guardar esus|sais|sentinela | restaurar esus|sais|sentinela <nome>
#                                          backups dos sistemas (o "original" = antes do Sentinela) e do Sentinela
#   .\acesso-restrito.ps1 backups exportar <arq-senha> <saida> | importar <arq-senha> <pacote>
#                                          pacote de migracao (cifrado com senha) para outro servidor
#   .\acesso-restrito.ps1 restaurar        restaurador (assistente), com duas linhas de restauracao:
#   .\acesso-restrito.ps1 restaurar --original --sim   1) estado original: tudo como antes do Sentinela (remove a proxy)
#   .\acesso-restrito.ps1 restaurar --ultimo|<nome>    2) backup do Sentinela (o de uma desinstalacao ou outro)
#   .\acesso-restrito.ps1 desinstalar [--sim] [--manter-esus]   desinstalador (a proxima instalacao comeca do zero)
#   --cliente <C>  (com CLIENTES no .env): liberar, bloquear, desbloquear, remover e agente agem
#                  no cliente C: zona C__<ZONA>, lista de bloqueio do cliente, unidade C__<UNIDADE>
# Cada alteracao: guarda as listas anteriores em listas\historico\, roda
# "nginx -t" e recarrega; se falhar, volta as listas. Registro em listas\alteracoes.log.
# Bloqueio automatico (AUTOBLOQUEIO=1, com OUVINTE=1): o ouvinte bloqueia por AUTOBLOQUEIO_HORAS
# o IP que erra a rota dos agentes AUTOBLOQUEIO_LIMITE vezes em 10 min (robo varrendo), com a
# mesma protecao contra autobloqueio: nunca pega agente, zona, rede interna, o servidor nem um
# falso positivo ja revertido.
param([string]$Acao = '', [string]$Ip = '', [string]$Arg3 = '', [Parameter(ValueFromRemainingArguments = $true)][string[]]$Resto = @())
$ErrorActionPreference = 'Stop'
$Pasta = $PSScriptRoot
. (Join-Path $Pasta 'acesso-restrito-backup.ps1')
$cfg = Join-Path $Pasta 'conf\acesso-restrito'
$L = Join-Path $cfg 'listas'; $ZON = Join-Path $L 'zonas.conf'; $BLQ = Join-Path $L 'bloqueados.conf'; $LOG = Join-Path $L 'alteracoes.log'
$utf8 = New-Object Text.UTF8Encoding($false)
function Get-HoraDesvio {
    $arq = Join-Path $L 'hora-desvio'
    $d = 0
    if (Test-Path $arq) {
        try {
            $p = ([IO.File]::ReadAllText($arq, $utf8).Trim() -split '\s+')[0]
            if ($p -match '^-?\d{1,9}$') { $d = [int]$p }
        } catch { }
    }
    $script:HoraDesvio = $d
    return $d
}
function Get-AgoraUnix { [int64]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) + (Get-HoraDesvio) }

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    if ($env:AR_QUEM) {   # chamado pelo painel (sem tela): nada de UAC; erro claro em vez de "concluido" falso
        Write-Host 'ERRO: a ferramenta precisa rodar como Administrador ou SYSTEM (a conta do painel nao tem esse privilegio).'; exit 1
    }
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`"") + @($Acao, $Ip, $Arg3) + $Resto | Where-Object { $_ -ne '' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $a; exit 0
}
if (-not ((Test-Path $ZON) -and (Test-Path $BLQ))) { Write-Host "Listas nao encontradas em $L. A proxy esta instalada?"; exit 1 }
# Opcoes (em qualquer posicao): --confirmar (bloqueio de IP de agente/zona/rede interna sem
# perguntar), --expira <30m|24h|7d>, --falso-positivo, --automatico (uso do ouvinte)
$Confirmar = $false; $FalsoPositivo = $false; $Automatico = $false; $SoZona = $false; $Expira = ''; $Cliente = ''; $ConfirmarEm = 0; $rc = 0
$todos = @(@($Arg3) + @($Resto) | Where-Object { $_ -ne '' }); $sobra = @(); $prox = ''
foreach ($a in $todos) {
    if ($prox -eq 'expira') { $Expira = $a; $prox = ''; continue }
    if ($prox -eq 'cliente') { $Cliente = $a; $prox = ''; continue }
    if ($prox -eq 'confirmar_em') { if ($a -match '^\d{1,4}$') { $ConfirmarEm = [int]$a }; $prox = ''; continue }
    switch -regex ($a) {
        '^--confirmar$' { $Confirmar = $true; break }
        '^--falso-positivo$' { $FalsoPositivo = $true; break }
        '^--automatico$' { $Automatico = $true; break }
        '^--so-zona$' { $SoZona = $true; break }
        '^--expira$' { $prox = 'expira'; break }
        '^--expira=' { $Expira = $a.Substring(9); break }
        '^--cliente$' { $prox = 'cliente'; break }
        '^--confirmar-em$' { $prox = 'confirmar_em'; break }
        '^--cliente=' { $Cliente = $a.Substring(10); break }
        default { $sobra += $a }
    }
}
$Arg3 = $(if ($sobra.Count) { $sobra[0] } else { '' }); $Resto = @($sobra | Select-Object -Skip 1)
# --cliente C: zonas C__<ZONA>, lista de bloqueio do cliente, unidades C__<UNIDADE>
$Cliente = $Cliente.ToUpper()
if ($Cliente) {
    if ($Cliente -cnotmatch '^[A-Z][A-Z0-9]{1,11}$') { Write-Host "ERRO: cliente invalido: '$Cliente' (ex.: ITABUNA)"; exit 1 }
    if (-not (Test-Path (Join-Path $L "bloqueados-$Cliente.conf"))) { Write-Host "ERRO: o cliente $Cliente nao existe (inclua em CLIENTES no proxy\.env, gere e instale)."; exit 1 }
    if ($Automatico) { Write-Host 'ERRO: o bloqueio automatico usa so a lista geral (sem --cliente).'; exit 2 }
    $BLQ = Join-Path $L "bloqueados-$Cliente.conf"
}
function Get-ZonaDoCliente([string]$z) {   # com --cliente C: C__ZONA; zona C__X so se o cliente existe ($null = erro)
    if ($script:Cliente) {
        if ($z.Contains('__')) {
            $c = $z.Substring(0, $z.IndexOf('__'))
            if ($c -ne $script:Cliente) { Write-Host "ERRO: a zona $z e de outro cliente (use --cliente $c)"; return $null }
        } else { $z = "$($script:Cliente)__$z" }
    } elseif ($z.Contains('__')) {
        $c = $z.Substring(0, $z.IndexOf('__'))
        if (-not (Test-Path (Join-Path $L "bloqueados-$c.conf"))) { Write-Host "ERRO: a zona $z e do cliente $c, que nao existe (CLIENTES no proxy\.env)"; return $null }
    }
    return $z
}

# ---- IPs ---------------------------------------------------------------------------
function Get-Rede([string]$t) {   # @(IPAddress, prefixo) ou $null
    $p = $t.Split('/'); $a = $null
    if (-not [Net.IPAddress]::TryParse($p[0], [ref]$a)) { return $null }
    if ($p[0] -notmatch '[.:]') { return $null }
    $max = $(if ($a.AddressFamily -eq 'InterNetworkV6') { 128 } else { 32 })
    $n = $max
    if ($p.Count -eq 2) { if ($p[1] -notmatch '^\d{1,3}$' -or [int]$p[1] -gt $max) { return $null }; $n = [int]$p[1] }
    if ($p.Count -gt 2) { return $null }
    return @($a, $n)
}
function Test-Contem([string]$rede, [string]$ip) {
    $r = Get-Rede $rede; $i = Get-Rede $ip
    if (-not $r -or -not $i -or $r[0].AddressFamily -ne $i[0].AddressFamily) { return $false }
    $rb = $r[0].GetAddressBytes(); $ib = $i[0].GetAddressBytes(); $n = $r[1]
    for ($k = 0; $k -lt $rb.Length; $k++) {
        $bits = [Math]::Max(0, [Math]::Min(8, $n - 8 * $k))
        $m = [byte]((0xFF -shl (8 - $bits)) -band 0xFF)
        if (($rb[$k] -band $m) -ne ($ib[$k] -band $m)) { return $false }
    }
    return $true
}
function Test-IpValido([string]$t) {
    $r = Get-Rede $t
    if (-not $r) { Write-Host "ERRO: IP ou faixa invalida: '$t' (ex.: 200.10.20.30 ou 200.10.20.0/24)"; return $false }
    if ($r[1] -eq 0) { Write-Host 'ERRO: faixa /0 (a internet inteira) nao e permitida'; return $false }
    # a proxy usa 127.0.0.1 (e ::1) por dentro: entrada que os inclua quebraria a proxy.
    # Outros 127.x (ex.: 127.0.0.2) nao sao usados e podem ser cadastrados (os testes usam).
    if ((Test-Contem $t '127.0.0.1') -or (Test-Contem $t '::1')) { Write-Host "ERRO: $t inclui o proprio servidor (a proxy usa 127.0.0.1 internamente)"; return $false }
    return $true
}
function Get-Entradas([string]$arq) {   # objetos {Rede, Valor, Comentario}
    foreach ($l in [IO.File]::ReadAllLines($arq, $utf8)) {
        if ($l -match '^\s*([0-9A-Fa-f:./]{2,})\s+([A-Za-z0-9_]+)\s*;\s*(?:#\s*(.*))?$') {
            [pscustomobject]@{ Rede = $Matches[1]; Valor = $Matches[2]; Comentario = $Matches[3] }
        }
    }
}
function Get-SemIp([string]$arq, [string]$ip) {
    @([IO.File]::ReadAllLines($arq, $utf8) | Where-Object { -not ($_ -match '^\s*(\S+)\s' -and $Matches[1] -ieq $ip) })
}
function Get-Limpo([string]$t) { $t = ($t -replace '[\x00-\x1F;{}]', ''); if ($t.Length -gt 120) { $t = $t.Substring(0, 120) }; return $t }
$quem = $env:USERNAME
# pelo painel administrativo: quem entrou no painel
if ($env:AR_QUEM -cmatch '^painel/[A-Za-z0-9_.@-]{1,30}$') { $quem = $env:AR_QUEM }

function Invoke-Aplicar([string]$acao, [string]$ip, [string[]]$zonas, [string[]]$bloq, [string]$motivo) {
    if ($script:Cliente) { $motivo = "cliente $($script:Cliente): $motivo" }
    $h = Join-Path $L ('historico\' + (Get-HoraBr 'yyyyMMdd-HHmmss') + "-$acao")
    New-Item -ItemType Directory -Force $h | Out-Null; Copy-Item $ZON, $BLQ $h
    [IO.File]::WriteAllText($ZON, (($zonas -join "`n") + "`n"), $utf8)
    [IO.File]::WriteAllText($BLQ, (($bloq -join "`n") + "`n"), $utf8)
    if (-not (Update-ArNginx $Pasta)) {
        Copy-Item (Join-Path $h 'zonas.conf') $ZON -Force; Copy-Item (Join-Path $h (Split-Path $BLQ -Leaf)) $BLQ -Force
        Write-Host 'ERRO: o nginx recusou a alteracao; listas restauradas.'; $script:rc = 1; return
    }
    Start-Sleep 1   # o reload e assincrono: espera os processos novos assumirem
    Add-Content -Path $LOG -Encoding UTF8 -Value ("{0}`t{1}`t{2}`t{3}`t{4}" -f (Get-HoraBr 'dd/MM/yyyy HH:mm:ss'), $quem, $acao, $ip, $motivo)
    @(Get-ChildItem (Join-Path $L 'historico') -Directory | Sort-Object Name -Descending) | Select-Object -Skip 50 | Remove-Item -Recurse -Force
    $rc = Join-Path $Pasta 'redes-confiaveis.ps1'   # FIREWALL_RESTRITO=1: as zonas tambem sao redes confiaveis
    if (Test-Path $rc) { & powershell -NoProfile -ExecutionPolicy Bypass -File $rc aplicar -Automatico | Out-Null }
    Write-Host "OK: $acao $ip aplicado e nginx recarregado. (anterior em $h)"
}

function Invoke-Liberar([string]$ip, [string]$zona, [string]$com) {
    if (-not (Test-IpValido $ip)) { $script:rc = 1; return }
    $zona = Get-ZonaDoCliente $zona.ToUpper()
    if ($null -eq $zona) { $script:rc = 1; return }
    if ($zona -cnotmatch '^[A-Z][A-Z0-9_]{1,30}$') { Write-Host "ERRO: nome de zona invalido: '$zona' (ex.: UBS_CENTRO; ate 31 com o cliente)"; $script:rc = 1; return }
    $com = Get-Limpo $com; if (-not $com) { $com = 'sem comentario' }
    $z = Get-SemIp $ZON $ip
    $z += ('{0,-22} {1};   # {2} {3}: {4}' -f $ip, $zona, (Get-HoraBr 'dd/MM/yyyy'), $quem, $com)
    foreach ($b in Get-Entradas $BLQ) { if (Test-Contem $b.Rede $ip.Split('/')[0]) { Write-Host "AVISO: $ip tambem esta BLOQUEADO ($($b.Rede)); o bloqueio vence a zona." } }
    Invoke-Aplicar 'liberar' $ip $z ([IO.File]::ReadAllLines($BLQ, $utf8)) "$zona $com"
}
function Test-Sobrepoe([string]$a, [string]$b) { (Test-Contem $a $b.Split('/')[0]) -or (Test-Contem $b $a.Split('/')[0]) }
# Protecao contra autobloqueio (mesma regra do Linux): R = recusado; C = so com confirmacao
function Get-Protegidos {
    $s = New-Object System.Collections.Generic.List[object]
    function Add-P($t, $r, $d) { if ($r -and (Get-Rede $r)) { $s.Add([pscustomobject]@{ T = $t; Rede = $r; Desc = $d }) } }
    # quem esta administrando agora: sessao RDP/console nao tem IP de rede; pelo painel, AR_IP_ADMIN
    if ($env:AR_IP_ADMIN) { Add-P 'R' $env:AR_IP_ADMIN 'o IP de onde voce esta administrando agora (perderia o acesso)' }
    try { foreach ($c in (Get-NetTCPConnection -LocalPort 3389 -State Established -ErrorAction Stop)) { Add-P 'R' $c.RemoteAddress 'uma sessao de Area de Trabalho Remota aberta neste servidor (perderia o acesso)' } } catch { }
    try { foreach ($a in (Get-NetIPAddress -ErrorAction Stop | Where-Object { $_.IPAddress -notmatch '^(127\.|::1$|fe80:)' })) { Add-P 'R' ($a.IPAddress -replace '%.*$', '') 'um endereco do proprio servidor' } } catch { }
    foreach ($f in (Get-ChildItem (Join-Path $cfg 'sistemas\*.conf') -ErrorAction SilentlyContinue)) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($f.FullName, $utf8), 'proxy_pass https?://([0-9.]+)')) { if ($m.Groups[1].Value -notmatch '^127\.') { Add-P 'R' $m.Groups[1].Value 'o endereco de um sistema protegido (upstream)' } }
    }
    $comum = Join-Path $cfg 'comum.conf'
    if (Test-Path $comum) { foreach ($m in [regex]::Matches([IO.File]::ReadAllText($comum, $utf8), '(?m)^\s*set_real_ip_from\s+([0-9A-Fa-f:./]+);')) { Add-P 'R' $m.Groups[1].Value 'uma faixa da Cloudflare (bloquear nao tem efeito; bloqueie o IP real do visitante)' } }
    $din = Join-Path $L 'zonas-dinamicas.conf'
    if (Test-Path $din) { foreach ($e in Get-Entradas $din) { Add-P 'C' $e.Rede "o IP atual do agente $($e.Valor) (bloquear corta o acesso de toda a unidade)" } }
    foreach ($e in Get-Entradas $ZON) { Add-P 'C' $e.Rede "a zona $($e.Valor) (liberada para os sistemas dela)" }
    $il = Join-Path $cfg 'ips-liberados.conf'
    if (Test-Path $il) { foreach ($e in Get-Entradas $il) { Add-P 'C' $e.Rede 'a rede interna/gestao (IPS_LIBERADOS ou IPS_GESTAO)' } }
    foreach ($fc in (Get-ChildItem (Join-Path $cfg 'clientes\*-ips.conf') -ErrorAction SilentlyContinue)) {   # rede interna de cada cliente
        $cc = ($fc.BaseName -replace '-ips$', '').ToUpper()
        foreach ($e in Get-Entradas $fc.FullName) { Add-P 'C' $e.Rede "a rede interna do cliente $cc" }
    }
    return $s
}
function Get-Duracao([string]$t) {   # 30m|24h|7d|segundos -> segundos; $null se invalido
    if ($t -notmatch '^(\d{1,6})([smhd]?)$') { return $null }
    $n = [int64]$Matches[1]
    switch ($Matches[2]) { 'm' { $n *= 60 } 'h' { $n *= 3600 } 'd' { $n *= 86400 } }
    return $n
}
# IPs que o bloqueio AUTOMATICO nunca pega (falsos positivos ja revertidos)
$IGN = Join-Path $L 'autobloqueio-ignorar.conf'
function Get-Ignorado([string]$ip) {
    if (-not (Test-Path $IGN)) { return $null }
    foreach ($l in [IO.File]::ReadAllLines($IGN, $utf8)) { if ($l -match '^\s*([0-9A-Fa-f:./]{2,})' -and (Test-Sobrepoe $ip $Matches[1])) { return $Matches[1] } }
    return $null
}
function Invoke-Bloquear([string]$ip, [string]$com) {
    if (-not (Test-IpValido $ip)) { $script:rc = 1; return }
    $seg = 0
    if ($script:Expira) {
        $seg = Get-Duracao $script:Expira
        if ($null -eq $seg) { Write-Host "ERRO: duracao invalida em --expira: '$($script:Expira)' (ex.: 30m, 24h, 7d)"; $script:rc = 1; return }
    }
    if ($script:Automatico) {
        $script:quem = 'automatico'
        $ig = Get-Ignorado $ip
        if ($ig) { Write-Host "ERRO: $ip esta na lista de falsos positivos ($ig): o bloqueio automatico nao o pega"; $script:rc = 2; return }
        $ja = @(Get-Entradas $BLQ | Where-Object { Test-Contem $_.Rede $ip.Split('/')[0] }) | Select-Object -First 1
        if ($ja) { Write-Host "ERRO: $ip ja esta bloqueado ($($ja.Rede))"; $script:rc = 3; return }
    }
    $conf = @(Get-Protegidos | Where-Object { Test-Sobrepoe $ip $_.Rede })
    $rec = @($conf | Where-Object { $_.T -eq 'R' } | ForEach-Object { "$($_.Rede): $($_.Desc)" } | Sort-Object -Unique)
    $cfm = @($conf | Where-Object { $_.T -eq 'C' } | ForEach-Object { "$($_.Rede): $($_.Desc)" } | Sort-Object -Unique)
    if ($rec.Count) { Write-Host "ERRO: $ip NAO pode ser bloqueado, porque inclui:"; $rec | ForEach-Object { Write-Host "  - $_" }; $script:rc = 1; return }
    # o automatico NUNCA confirma por conta propria: agente, zona ou rede interna ficam de fora
    if ($cfm.Count -and $script:Automatico) { Write-Host "ERRO: $ip nao foi bloqueado automaticamente, porque inclui:"; $cfm | ForEach-Object { Write-Host "  - $_" }; $script:rc = 2; return }
    if ($cfm.Count -and -not $script:Confirmar) {
        Write-Host "ATENCAO: $ip inclui:"; $cfm | ForEach-Object { Write-Host "  - $_" }
        $x = $(if ($script:Interativo) { Read-Host 'Bloquear mesmo assim? Digite SIM para confirmar' } else { '' })   # so no menu
        if ($x -cne 'SIM') { Write-Host "ERRO: bloqueio nao confirmado (nada foi alterado). Para bloquear mesmo assim: acesso-restrito.bat bloquear $ip `"motivo`" --confirmar"; $script:rc = 1; return }
    }
    $com = Get-Limpo $com; if (-not $com) { $com = 'sem motivo' }
    if ($cfm.Count) { $c1 = $cfm[0]; if ($c1.Length -gt 60) { $c1 = $c1.Substring(0, 60) }; $com = Get-Limpo "$com (confirmado apesar de: $c1)" }
    $agora = Get-AgoraUnix
    $fim = ''   # validade: "[expira 03/12/2026 14:05 exp=<unix>]" no fim do comentario (igual ao Linux)
    if ($seg -gt 0) { $ex = $agora + $seg; $fim = " [expira $([DateTimeOffset]::FromUnixTimeSeconds($ex).ToOffset([TimeSpan]::FromHours(-3)).ToString('dd/MM/yyyy HH:mm', [Globalization.CultureInfo]::InvariantCulture)) exp=$ex]" }
    $b = Get-SemIp $BLQ $ip
    $b += ('{0,-22} 1;   # {1} {2}: {3}{4}' -f $ip, (Get-HoraBr 'dd/MM/yyyy HH:mm'), $script:quem, $com, $fim)
    Invoke-Aplicar 'bloquear' $ip ([IO.File]::ReadAllLines($ZON, $utf8)) $b "$com$fim"
}
function Invoke-Desbloquear([string]$ip) {
    if (-not (Test-IpValido $ip)) { $script:rc = 1; return }
    $e = @(Get-Entradas $BLQ | Where-Object { $_.Rede -ieq $ip }) | Select-Object -First 1
    if (-not $e) { Write-Host "ERRO: $ip nao esta na lista de bloqueados. Veja: acesso-restrito.ps1 bloqueios"; $script:rc = 1; return }
    $era = [string]$e.Comentario; if ($era.Length -gt 80) { $era = $era.Substring(0, 80) }
    Invoke-Aplicar 'desbloquear' $ip ([IO.File]::ReadAllLines($ZON, $utf8)) (Get-SemIp $BLQ $ip) ($(if ($script:FalsoPositivo) { 'falso positivo; ' } else { '' }) + "era: $era")
    if ($script:rc -ne 0) { return }
    if ($script:FalsoPositivo) {
        if (-not (Test-Path $IGN)) { [IO.File]::WriteAllText($IGN, "# IPs que o bloqueio automatico NUNCA pega (falsos positivos revertidos).`n# Tirar daqui: acesso-restrito.ps1 falso-positivo remover <IP>`n", $utf8) }
        if (-not (Get-Ignorado $ip)) { [IO.File]::AppendAllText($IGN, ('{0,-22} # {1} {2}: {3}' -f $ip, (Get-HoraBr 'dd/MM/yyyy HH:mm'), $script:quem, (Get-Limpo "era: $era")) + "`n", $utf8) }
        Write-Host "OK: $ip marcado como falso positivo; o bloqueio automatico nao vai bloquea-lo de novo."
    }
}
function Invoke-FalsoPositivo([string]$sub, [string]$ip) {
    switch ($sub) {
        'remover' {
            if (-not (Test-IpValido $ip)) { $script:rc = 1; return }
            $linhas = $(if (Test-Path $IGN) { @([IO.File]::ReadAllLines($IGN, $utf8)) } else { @() })
            if (-not @($linhas | Where-Object { $_ -match '^\s*(\S+)' -and $Matches[1] -ieq $ip })) { Write-Host "ERRO: $ip nao esta na lista de falsos positivos"; $script:rc = 1; return }
            [IO.File]::WriteAllText($IGN, ((Get-SemIp $IGN $ip) -join "`n") + "`n", $utf8)
            Add-Content -Path $LOG -Encoding UTF8 -Value ("{0}`t{1}`tfalso-positivo-removido`t{2}`t" -f (Get-HoraBr 'dd/MM/yyyy HH:mm:ss'), $script:quem, $ip)
            Write-Host "OK: $ip saiu da lista de falsos positivos (o bloqueio automatico volta a valer para ele)."
        }
        default {
            Write-Host "FALSOS POSITIVOS (o bloqueio automatico nao pega; $IGN):"
            $l = $(if (Test-Path $IGN) { @([IO.File]::ReadAllLines($IGN, $utf8) | Where-Object { $_ -notmatch '^\s*(#|$)' }) } else { @() })
            if ($l.Count) { $l | ForEach-Object { Write-Host "  $_" } } else { Write-Host '  (nenhum)' }
        }
    }
}
function Invoke-Expirar {   # tira os bloqueios vencidos (o ouvinte chama a cada minuto): lista geral e de cada cliente
    $orig = $script:BLQ
    foreach ($f in @($orig) + @(Get-ChildItem $L -Filter 'bloqueados-*.conf' -File | Sort-Object Name | ForEach-Object { $_.FullName })) {
        $script:BLQ = $f
        $script:Cliente = $(if ((Split-Path $f -Leaf) -match '^bloqueados-(.+)\.conf$') { $Matches[1] } else { '' })
        Invoke-ExpirarLista
        if ($script:rc -ne 0) { break }
    }
    $script:BLQ = $orig; $script:Cliente = ''
}
function Invoke-ExpirarLista {
    $agora = Get-AgoraUnix
    $venc = @(Get-Entradas $BLQ | Where-Object { $_.Comentario -match 'exp=(\d{1,12})\]' -and [int64]$Matches[1] -le $agora } | ForEach-Object { $_.Rede })
    if (-not $venc.Count) { return }
    $b = @([IO.File]::ReadAllLines($BLQ, $utf8) | Where-Object { -not ($_ -match '^\s*(\S+)\s' -and $venc -contains $Matches[1]) })
    $script:quem = 'automatico'
    Invoke-Aplicar 'expirou' "$($venc.Count) bloqueio(s)" ([IO.File]::ReadAllLines($ZON, $utf8)) $b 'validade vencida'
}
function Show-Bloqueios {   # lista geral e a de cada cliente
    $orig = $script:BLQ; $so = $script:Cliente
    foreach ($f in @(Join-Path $L 'bloqueados.conf') + @(Get-ChildItem $L -Filter 'bloqueados-*.conf' -File | Sort-Object Name | ForEach-Object { $_.FullName })) {
        $cl = $(if ((Split-Path $f -Leaf) -match '^bloqueados-(.+)\.conf$') { $Matches[1] } else { '' })
        if ($so -and $cl -ne $so) { continue }
        $script:BLQ = $f; Show-BloqueiosLista $cl; Write-Host ''
    }
    $script:BLQ = $orig
    if ((Test-Path $IGN) -and @([IO.File]::ReadAllLines($IGN, $utf8) | Where-Object { $_ -notmatch '^\s*(#|$)' }).Count) { Invoke-FalsoPositivo 'listar' '' }
}
function Show-BloqueiosLista([string]$cl) {
    $agora = Get-AgoraUnix
    if ($cl) { Write-Host "BLOQUEADOS SO NO CLIENTE $cl ($BLQ):" } else { Write-Host "BLOQUEADOS EM TODOS OS SISTEMAS ($BLQ):" }
    $b = @(Get-Entradas $BLQ)
    if (-not $b) { Write-Host '  (nenhum)' }
    else {
        Write-Host ('  {0,-22} {1,-17} {2,-12} {3,-22} {4}' -f 'IP/FAIXA', 'DESDE', 'POR', 'VALIDADE', 'MOTIVO')
        $auto = 0
        foreach ($e in $b) {
            $c = [string]$e.Comentario; $quando = '-'; $por = '-'; $motivo = $c
            if ($c -match '^(\d\d/\d\d/\d{4}(?: \d\d:\d\d)?) ([^:]*): (.*)$') { $quando = $Matches[1]; $por = $Matches[2]; $motivo = $Matches[3] }
            $val = 'permanente'
            if ($motivo -match '\s*\[expira [^\]]* exp=(\d{1,12})\]$') {
                $ex = [int64]$Matches[1]; $motivo = $motivo.Substring(0, $motivo.Length - $Matches[0].Length)
                $val = $(if ($ex -le $agora) { 'vencido (sai em 1 min)' } else { 'ate ' + [DateTimeOffset]::FromUnixTimeSeconds($ex).ToOffset([TimeSpan]::FromHours(-3)).ToString('dd/MM HH:mm', [Globalization.CultureInfo]::InvariantCulture) })
            }
            if ($por -eq 'automatico') { $auto++ }
            Write-Host ('  {0,-22} {1,-17} {2,-12} {3,-22} {4}' -f $e.Rede, $quando, $por, $val, $motivo)
        }
        Write-Host ''
        Write-Host "  $($b.Count) bloqueio(s), $auto automatico(s)."
        Write-Host ("  Desbloquear:                     acesso-restrito.ps1 desbloquear <IP>" + $(if ($cl) { " --cliente $cl" } else { '' }))
        if (-not $cl) {
            Write-Host '  Foi engano (falso positivo)?     acesso-restrito.ps1 desbloquear <IP> --falso-positivo'
            Write-Host '                                   (desbloqueia e o bloqueio automatico nao pega mais esse IP)'
        }
    }
}
# alteracoes nas listas: uma de cada vez (administrador, painel e bloqueio automatico)
function Invoke-ComTravaListas([scriptblock]$bloco) { Invoke-ComTravaAgentes $bloco 'listas' }
function Invoke-Remover([string]$ip) {
    if (-not (Test-IpValido $ip)) { $script:rc = 1; return }
    if ($script:SoZona) {   # excecao removida pelo painel: o bloqueio (se houver) fica
        if (-not (@(Get-Entradas $ZON) | Where-Object { $_.Rede -ieq $ip })) { Write-Host "ERRO: $ip nao esta em nenhuma zona."; $script:rc = 1; return }
        Invoke-Aplicar 'remover' $ip (Get-SemIp $ZON $ip) @([IO.File]::ReadAllLines($BLQ, $utf8)) ''; return
    }
    $existe = @(Get-Entradas $ZON) + @(Get-Entradas $BLQ) | Where-Object { $_.Rede -ieq $ip }
    if (-not $existe) { Write-Host "ERRO: $ip nao esta cadastrado (nem em zona, nem bloqueado)."; $script:rc = 1; return }
    Invoke-Aplicar 'remover' $ip (Get-SemIp $ZON $ip) (Get-SemIp $BLQ $ip) ''
}
function Show-Consulta([string]$ip) {
    if ($ip -match '/' -or -not (Get-Rede $ip)) { Write-Host "ERRO: informe um IP (sem /faixa): '$ip'"; return }
    $bloq = @(Get-Entradas $BLQ | Where-Object { Test-Contem $_.Rede $ip }) | Select-Object -First 1
    $zona = @(Get-Entradas $ZON | Where-Object { Test-Contem $_.Rede $ip } | Sort-Object { (Get-Rede $_.Rede)[1] } -Descending) | Select-Object -First 1
    $int = @(Get-Entradas (Join-Path $cfg 'ips-liberados.conf') | Where-Object { Test-Contem $_.Rede $ip }) | Select-Object -First 1
    Write-Host "IP $ip"
    Write-Host ("  bloqueado:     " + $(if ($bloq) { "SIM, em todos os sistemas ($($bloq.Rede): $($bloq.Comentario))" } else { 'nao (lista geral)' }))
    $bcl = @()   # listas de bloqueio dos clientes
    foreach ($f in @(Get-ChildItem $L -Filter 'bloqueados-*.conf' -File | Sort-Object Name)) {
        $cl = $f.BaseName.Substring(11)
        foreach ($b in @(Get-Entradas $f.FullName | Where-Object { Test-Contem $_.Rede $ip })) { $bcl += $cl; Write-Host "  bloqueado:     SIM no cliente $cl ($($b.Rede): $($b.Comentario))" }
    }
    Write-Host ("  zona:          " + $(if ($zona) { $zona.Valor } else { 'nenhuma' }))
    Write-Host ("  rede interna:  " + $(if ($int) { "sim ($($int.Rede))" } else { 'nao' }))
    Write-Host '  acesso aos sistemas:'
    foreach ($f in Get-ChildItem (Join-Path $cfg 'sistemas\*.conf')) {
        $txt = [IO.File]::ReadAllText($f.FullName, $utf8)
        $dom = $(if ($txt -match 'server_name ([^_;][^;]*);') { $Matches[1] } else { $f.BaseName })
        $z = $(if ($txt -match '(?m)^# ar-zonas: (\S+)') { $Matches[1] } else { 'livre' })
        $sc = $(if ($txt -match '(?m)^# ar-cliente: (\S+)') { $Matches[1] } else { '-' }); if ($sc -eq '-') { $sc = '' }
        $int2 = $int   # rede interna do cliente do sistema (somada a geral)
        if ($sc -and -not $int2) {
            $ci = Join-Path $cfg "clientes\$($sc.ToLower())-ips.conf"
            if (Test-Path $ci) { $int2 = @(Get-Entradas $ci | Where-Object { Test-Contem $_.Rede $ip }) | Select-Object -First 1 }
        }
        $zv = $(if ($zona) { [string]$zona.Valor } else { '' })
        if ($bloq) { $ok = 'NEGADO (bloqueado)' }
        elseif ($sc -and $sc -in $bcl) { $ok = "NEGADO (bloqueado no cliente $sc)" }
        elseif ($z -eq 'livre') { $ok = 'PERMITIDO (acesso livre)' }
        elseif ($int2) { $ok = 'PERMITIDO (rede interna' + $(if ($sc) { " do cliente $sc" } else { '' }) + ')' }
        elseif ($zv -and $sc -and $z -eq 'TODAS' -and $zv.StartsWith("${sc}__")) { $ok = "PERMITIDO (zona $zv)" }
        elseif ($zv -and -not $sc -and $z -eq 'TODAS' -and -not $zv.Contains('__')) { $ok = "PERMITIDO (zona $zv)" }
        elseif ($zv -and $z -ne 'TODAS' -and (",$z," -like "*,$zv,*")) { $ok = "PERMITIDO (zona $zv)" }
        else { $ok = "NEGADO (fora das zonas $z" + $(if ($sc) { " do cliente $sc" } else { '' }) + ')' }
        Write-Host ('    {0,-40} {1}' -f $dom, $ok)
    }
}
function Show-Lista {
    Write-Host "ZONAS ($ZON):"
    $z = @(Get-Entradas $ZON); if (-not $z) { Write-Host '  (nenhuma)' }
    foreach ($e in ($z | Sort-Object Valor, Rede)) { Write-Host ('  {0,-14} {1,-22} {2}' -f $e.Valor, $e.Rede, $e.Comentario) }
    Show-Bloqueios
    Write-Host 'SISTEMAS:'
    foreach ($f in Get-ChildItem (Join-Path $cfg 'sistemas\*.conf')) {
        $txt = [IO.File]::ReadAllText($f.FullName, $utf8)
        $dom = $(if ($txt -match 'server_name ([^_;][^;]*);') { $Matches[1] } else { $f.BaseName })
        $zz = $(if ($txt -match '(?m)^# ar-zonas: (\S+)') { $Matches[1] } else { 'livre' })
        Write-Host ('  {0,-40} zonas: {1}' -f $dom, $zz)
    }
    Write-Host '  (zonas exigidas por sistema: <SISTEMA>_ZONAS no proxy\.env; vazio = livre)'
}
# ---- agentes das UBS (OUVINTE=1) -------------------------------------------------------
$AGT = Join-Path $L 'agentes.conf'; $ESTA = Join-Path $L 'agentes-estado.json'; $VINC = Join-Path $L 'agentes-maquinas.json'
$DINA = Join-Path $L 'zonas-dinamicas.conf'; $LOGA = Join-Path $L 'agentes.log'
function Get-JsonHash([string]$arq) { $h = @{}; if (Test-Path $arq) { try { $o = [IO.File]::ReadAllText($arq, $utf8) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } } catch { } }; return $h }
function Write-TextoAtomico([string]$caminho, [string]$conteudo) {
    $dir = Split-Path $caminho -Parent
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $tmp = "$caminho.tmp.$PID.$([Guid]::NewGuid().ToString('N'))"
    try {
        [IO.File]::WriteAllText($tmp, $conteudo, $utf8)
        if (Test-Path $caminho) { [IO.File]::Replace($tmp, $caminho, [NullString]::Value, $true) }
        else { [IO.File]::Move($tmp, $caminho) }
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
    }
}
function Invoke-ComTravaAgentes([scriptblock]$bloco, [string]$tipo = 'agentes') {
    $norm = [IO.Path]::GetFullPath($L).TrimEnd('\').ToLowerInvariant()
    $bytes = [Security.Cryptography.SHA256]::Create().ComputeHash($utf8.GetBytes($norm))
    $hex = -join ($bytes | ForEach-Object { $_.ToString('x2') })
    $nome = "Global\nginx-acesso-restrito-$tipo-" + $hex.Substring(0, 16)
    $criado = $false
    $sec = New-Object Security.AccessControl.MutexSecurity
    foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
        $regra = New-Object Security.AccessControl.MutexAccessRule((New-Object Security.Principal.SecurityIdentifier($sid)), 'FullControl', 'Allow')
        $sec.AddAccessRule($regra)
    }
    $mtx = $null
    try {
        $mtx = New-Object Threading.Mutex($false, $nome, [ref]$criado, $sec)
    } catch [Management.Automation.MethodException] {
        $mtx = New-Object Threading.Mutex($false, $nome)
    }
    $preso = $false
    try {
        try { $preso = $mtx.WaitOne(60000) } catch [Threading.AbandonedMutexException] { $preso = $true }
        if (-not $preso) { throw "tempo esgotado aguardando a trava ($nome): outra alteracao esta em andamento" }
        return (& $bloco)
    } finally {
        if ($preso) { try { $mtx.ReleaseMutex() } catch { } }
        $mtx.Dispose()
    }
}
function Get-Dominio { foreach ($f in Get-ChildItem (Join-Path $cfg 'sistemas\*.conf')) { $t = [IO.File]::ReadAllText($f.FullName, $utf8); if ($t -match 'server_name ([^_;][^;]*);') { return $Matches[1] } }; return 'seu-dominio' }
function Invoke-Agente([string]$sub, [string]$un) {
    if (-not (Test-Path $AGT)) { Write-Host "Lista de agentes nao encontrada ($AGT). OUVINTE=1 esta ativo?"; $script:rc = 1; return }
    $un = $un.ToUpper()
    if ($un -and $sub -in 'novo', 'revogar', 'desvincular') { $un = Get-ZonaDoCliente $un; if ($null -eq $un) { $script:rc = 1; return } }
    switch ($sub) {
        'novo' {
            if ($un -cnotmatch '^[A-Z][A-Z0-9_]{1,30}$') { Write-Host "ERRO: nome de unidade invalido: '$un' (ex.: UBS_CENTRO)"; $script:rc = 1; return }
            $resNovo = Invoke-ComTravaAgentes {
                $linhas = @([IO.File]::ReadAllLines($AGT, $utf8))
                if (@($linhas | Where-Object { $_ -match "^\s*$un\s" }).Count -gt 0) {
                    return @{ erro = "ERRO: a unidade $un ja tem token (revogue antes)" }
                }
                $b = New-Object byte[] 32; (New-Object Security.Cryptography.RNGCryptoServiceProvider).GetBytes($b); $tok = -join ($b | ForEach-Object { $_.ToString('x2') })
                $novaLinha = '{0,-14} {1}   # criado em {2} por {3}' -f $un, $tok, (Get-HoraBr 'dd/MM/yyyy HH:mm'), $quem
                $novoTexto = ((@($linhas) + @($novaLinha)) -join "`n") + "`n"
                Write-TextoAtomico $AGT $novoTexto
                & icacls $AGT /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null   # token e segredo
                Add-Content -Path $LOG -Encoding UTF8 -Value ("{0}`t{1}`tagente-novo`t{2}`t" -f (Get-HoraBr 'dd/MM/yyyy HH:mm:ss'), $quem, $un)
                return @{ tok = $tok }
            }
            if ($resNovo.erro) { Write-Host $resNovo.erro; $script:rc = 1; return }
            $tok = $resNovo.tok
            $d = Get-Dominio
            # proxy fechada no firewall: o sinal vai pela porta dos agentes (a 443 esta fechada para a UBS ate o 1o sinal)
            $ev = @{}   # .env e, por cima, o painel.env
            foreach ($ea in @((Join-Path $Pasta 'proxy\.env'), (Join-Path $Pasta 'proxy\painel.env'))) {
                if (Test-Path $ea) { foreach ($l in [IO.File]::ReadAllLines($ea, $utf8)) { if ($l -match '^\s*(FIREWALL_PROXY_RESTRITA|PORTA_AGENTES)\s*=(.*)$') { $ev[$Matches[1]] = $Matches[2].Trim().Trim('"') } } }
            }
            if ($ev['FIREWALL_PROXY_RESTRITA'] -eq '1') { $d += ':' + $(if ($ev['PORTA_AGENTES'] -match '^\d{2,5}$') { $ev['PORTA_AGENTES'] } else { '8443' }) }
            Write-Host "Agente criado para a unidade $un. Guarde o token (so aparece agora):"; Write-Host ''; Write-Host "  $tok"; Write-Host ''
            Write-Host 'Instalar na maquina da UBS:'
            Write-Host "  Windows:  sentinela-lite-agente_setup_v<versao>_Windows.exe /VERYSILENT /SERVIDOR=https://$d /UNIDADE=$un /TOKEN=$tok"
            Write-Host "  Linux:    sudo ./instalar-agente.sh https://$d $un $tok"
            Write-Host "  (instaladores do agente na pagina Releases: https://github.com/jean2020p/sentinela-lite/releases)"
            Write-Host "Para o sistema aceitar a unidade: <SISTEMA>_ZONAS=TODAS (ou incluir $un) no proxy\.env."
        }
        'listar' {
            $e = Get-JsonHash $ESTA; $v = Get-JsonHash $VINC
            $uns = @([IO.File]::ReadAllLines($AGT, $utf8) | Where-Object { $_ -match '^\s*([A-Z][A-Z0-9_]{1,30})\s+[0-9a-f]{64}' } | ForEach-Object { ($_ -split '\s+')[0] })
            # Situacao (mesma regra do Linux): Conectado = sinal nos ultimos 10 min (2 x intervalo
            # do agente); Atrasado = ate AGENTE_EXPIRA sem sinal (IP ainda liberado); Sem sinal = o
            # IP ja saiu; Nunca conectou; Problema = recusa recente (token, outra maquina, relogio).
            $agora = Get-AgoraUnix; $INTERVALO = 300
            $ultOk = @{}; $ultProb = @{}
            $evt = Join-Path (Split-Path $AGT -Parent) 'agentes-eventos.jsonl'
            if (Test-Path $evt) {
                foreach ($l in (Get-Content $evt -Tail 20000)) {
                    try { $x = $l | ConvertFrom-Json } catch { continue }
                    $q = [int64]$x.quando
                    if ($x.cat -eq 'AUTENTICADO') { if (-not $ultOk[$x.unidade] -or $q -gt $ultOk[$x.unidade]) { $ultOk[$x.unidade] = $q } }
                    elseif ($x.cat -in 'ALERTA', 'FALHA', 'IP_DIVERGENTE', 'FORA_DA_JANELA') { $ultProb[$x.unidade] = @($q, $x.cat, $x.det) }
                }
            }
            function Format-Ha([int64]$s) { if ($s -lt 60) { "ha $s s" } elseif ($s -lt 3600) { "ha $([int][Math]::Floor($s / 60)) min" } elseif ($s -lt 172800) { 'ha {0} h {1:00} min' -f [int][Math]::Floor($s / 3600), [int][Math]::Floor(($s % 3600) / 60) } else { "ha $([int][Math]::Floor($s / 86400)) dias" } }
            if (-not $uns) { Write-Host '  (nenhum agente cadastrado)' }
            else { Write-Host ('  {0,-16} {1,-15} {2,-24} {3,-22} {4,-12} {5}' -f 'UNIDADE', 'SITUACAO', 'ULTIMO SINAL', 'IP', 'AGENTE', 'MAQUINA') }
            $cont = @{}
            foreach ($u in $uns) {
                $x = $v[$u]; $maq = $(if ($x -is [string]) { $x.Substring(0, 12) } elseif ($x) { "$($x.nome) ($(([string]$x.maquina).Substring(0,12)))" } else { '-' })
                $d = $e[$u]; $ultimo = $(if ($d) { [int64]$d.ultimo } elseif ($ultOk[$u]) { $ultOk[$u] } else { 0 })
                $sit = $(if ($d) { if ($agora - [int64]$d.ultimo -lt 2 * $INTERVALO) { 'Conectado' } else { 'Atrasado' } } elseif ($x) { 'Sem sinal' } else { 'Nunca conectou' })
                $p = $ultProb[$u]
                if ($p -and $p[0] -gt $ultimo -and ($agora - $p[0]) -lt 3600) { $sit = 'Problema' }
                $cont[$sit] = 1 + [int]$cont[$sit]
                $ver = $(if ($d -and $d.versao) { $d.versao } elseif ($d) { '1.1.0 ou ant.' } else { '-' })
                $sinal = $(if ($ultimo) { [DateTimeOffset]::FromUnixTimeSeconds($ultimo).ToOffset([TimeSpan]::FromHours(-3)).ToString('dd/MM HH:mm', [Globalization.CultureInfo]::InvariantCulture) + ' ' + (Format-Ha ($agora - $ultimo)) } else { 'nunca' })
                Write-Host ('  {0,-16} {1,-15} {2,-24} {3,-22} {4,-12} {5}' -f $u, $sit, $sinal, $(if ($d) { $d.ip } else { '-' }), $ver, $maq)
                if ($sit -eq 'Problema') { Write-Host ('  {0,-16} -> {1} {2}: {3}' -f '', $p[1], (Format-Ha ($agora - $p[0])), $p[2]) }
            }
            if ($uns) {
                Write-Host ''
                Write-Host ('  ' + (($cont.Keys | Sort-Object | ForEach-Object { "$($cont[$_]) $($_.ToLower())" }) -join ', '))
                Write-Host '  Conectado: sinal nos ultimos 10 min. Atrasado: o IP continua liberado ate AGENTE_EXPIRA sem sinal.'
                Write-Host '  Sem sinal: o IP ja saiu da zona. Problema: recusa recente (token errado, outra maquina, relogio). Detalhes: agentes-eventos.jsonl'
            }
        }
        { $_ -in 'revogar', 'desvincular' } {
            $resRev = Invoke-ComTravaAgentes {
                $linhasAgt = @([IO.File]::ReadAllLines($AGT, $utf8))
                if (@($linhasAgt | Where-Object { $_ -match "^\s*$un\s" }).Count -eq 0) {
                    return @{ erro = "ERRO: unidade $un nao cadastrada" }
                }
                if ($sub -eq 'desvincular') {
                    $v = Get-JsonHash $VINC; $v.Remove($un); Write-TextoAtomico $VINC (ConvertTo-Json $v -Compress -Depth 3)
                    Add-Content -Path $LOGA -Encoding UTF8 -Value ("{0}`tDESVINCULADO`t{1}`tpor {2}" -f (Get-HoraBr 'dd/MM/yyyy HH:mm:ss'), $un, $quem)
                    return @{ msg = "OK: $un desvinculada; o proximo sinal valido vincula a maquina nova." }
                }
                $novasAgt = @($linhasAgt | Where-Object { $_ -notmatch "^\s*$un\s" })
                $txtAgt = $(if ($novasAgt.Count) { ($novasAgt -join "`n") + "`n" } else { '' })
                Write-TextoAtomico $AGT $txtAgt
                & icacls $AGT /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
                $v = Get-JsonHash $VINC; $v.Remove($un); Write-TextoAtomico $VINC (ConvertTo-Json $v -Compress -Depth 3)
                $e = Get-JsonHash $ESTA; $e.Remove($un); Write-TextoAtomico $ESTA (ConvertTo-Json $e -Compress -Depth 3)
                if (Test-Path $DINA) {
                    $linhasDin = @([IO.File]::ReadAllLines($DINA, $utf8) | Where-Object { $_ -notmatch "\s$un;" })
                    $txtDin = $(if ($linhasDin.Count) { ($linhasDin -join "`n") + "`n" } else { '' })
                    Write-TextoAtomico $DINA $txtDin
                }
                Update-ArNginx $Pasta | Out-Null
                $rc = Join-Path $Pasta 'redes-confiaveis.ps1'; if (Test-Path $rc) { & powershell -NoProfile -ExecutionPolicy Bypass -File $rc aplicar -Automatico | Out-Null }
                Add-Content -Path $LOGA -Encoding UTF8 -Value ("{0}`tREVOGADO`t{1}`tpor {2}" -f (Get-HoraBr 'dd/MM/yyyy HH:mm:ss'), $un, $quem)
                return @{ msg = "OK: agente $un revogado; o IP dele saiu da lista e o nginx foi recarregado." }
            }
            if ($resRev.erro) { Write-Host $resRev.erro; $script:rc = 1; return }
            Write-Host $resRev.msg
        }
        default { Write-Host 'use: agente novo <UNIDADE> | agente listar | agente revogar <UNIDADE> | agente desvincular <UNIDADE>' }
    }
}

# ---- configuracao pelo painel administrativo (proxy\painel.env) -------------------------------
# O painel grava hosts, clientes, rede interna e os recursos de ligar/desligar no painel.env,
# que vale por cima do proxy\.env. Aplicar = validar numa copia do gerador, guardar a anterior
# e reaplicar pelo configurar-windows.ps1 (backup e reversao automatica). Mudanca que pode cortar
# o acesso do administrador volta sozinha (tarefa agendada) se nao for confirmada a tempo.
$PROXY = Join-Path $Pasta 'proxy'; $PENV = Join-Path $PROXY 'painel.env'; $PHIST = Join-Path $PROXY 'painel-historico'
$PPEND = Join-Path $PROXY 'painel-pendente.env'
$RX_CHAVE = '^(SISTEMAS|CLIENTES|IPS_LIBERADOS|USAR_CLOUDFLARE|LETSENCRYPT_EMAIL|TITULO|SUBTITULO|ORG_NOME|ORG_SETOR|RESPONSAVEL|APENAS_DOMINIO|HTTP2|TLS_SESSION_TICKETS|TLS_EARLY_DATA|LIMITE_REQ_POR_SEGUNDO|LIMITE_REQ_RAJADA|LIMITE_CONEXOES_POR_IP|TEMPO_LIMITE_CLIENTE|OCULTAR_ERROS_DO_SISTEMA|OUVINTE|AGENTE_EXPIRA|AUTOBLOQUEIO|AUTOBLOQUEIO_LIMITE|AUTOBLOQUEIO_HORAS|FIREWALL_RESTRITO|IPS_GESTAO|PORTAS_PUBLICAS|FIREWALL_PROXY_RESTRITA|PORTA_AGENTES|GEOBLOQUEIO|GEO_PAISES|PAINEL_EXTERNO|[A-Z][A-Z0-9_]{0,30}_(ATIVO|NOME|DOMINIO|UPSTREAM|SSL|SSL_CERT|SSL_KEY|ROTAS_RESTRITAS|PROTEGER_GRAPHQL_RESET|ZONAS|PORTA|CLIENTE|IPS_LIBERADOS))$'
$RX_FORA = '^(OUVINTE_PORTA|INSPECAO_PORTA|PAINEL|PAINEL_(?!DOMINIO$|EXTERNO$|SSL$|SSL_CERT$|SSL_KEY$)[A-Z0-9_]*)$'   # do painel, so o acesso de fora (dominio e certificado)
function Read-EnvArq([string]$a) {
    $h = [ordered]@{}
    if (Test-Path $a) { foreach ($l in [IO.File]::ReadAllLines($a, $utf8)) { if ($l -match '^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$') { $h[$Matches[1]] = $Matches[2].Trim().Trim('"') } } }
    return $h
}
function Invoke-ConfigInstalar {   # reaplica com o .env + painel.env atuais; 0 ou 2 = ok
    $c = Join-Path $PROXY 'scripts\configurar-windows.ps1'
    $ErrorActionPreference = 'Continue'
    & powershell -NoProfile -ExecutionPolicy Bypass -File $c -Pasta $Pasta *> $null
    return $LASTEXITCODE
}
function Write-ConfigLog([string]$acao, [string]$id) {
    Add-Content -Path $LOG -Encoding UTF8 -Value ("{0}`t{1}`t{2}`t{3}`t" -f (Get-HoraBr 'dd/MM/yyyy HH:mm:ss'), $quem, $acao, $id)
}
function Invoke-Config([string]$sub, [string]$arg) {
    switch ($sub) {
        'mostrar' {
            $v = Read-EnvArq (Join-Path $PROXY '.env')
            $p = Read-EnvArq $PENV
            foreach ($k in $p.Keys) { $v[$k] = $p[$k] }
            foreach ($k in @($v.Keys | Sort-Object)) { if ($k -cmatch $RX_CHAVE -and $k -cnotmatch $RX_FORA) { Write-Host "$k=$($v[$k])" } }
            # o .env sozinho (sem o painel.env): o painel grava no painel.env so o que difere dele
            $b = Read-EnvArq (Join-Path $PROXY '.env')
            foreach ($k in @($b.Keys | Sort-Object)) { if ($k -cmatch $RX_CHAVE -and $k -cnotmatch $RX_FORA) { Write-Host "#ENV $k=$($b[$k])" } }
        }
        'situacao' {
            if (Test-Path $PPEND) { $pe = Read-EnvArq $PPEND; Write-Host "PENDENTE $($pe['ID'])"; Write-Host "ATE $($pe['ATE'])" } else { Write-Host 'NADA PENDENTE' }
            Write-Host "GERADOR $PROXY"
        }
        'aplicar' {
            if (-not (Test-Path (Join-Path $PROXY 'gerar.ps1'))) { Write-Host "ERRO: o gerador nao esta em $PROXY"; $script:rc = 1; return }
            if (-not $arg -or -not (Test-Path $arg)) { Write-Host "ERRO: arquivo da configuracao nao encontrado: $arg"; $script:rc = 1; return }
            if (Test-Path $PPEND) { Write-Host 'ERRO: ha uma configuracao esperando confirmacao; confirme ou reverta antes'; $script:rc = 1; return }
            $linhas = @("# Configuracao feita pelo painel administrativo (vale por cima do .env). Gerado: nao edite a mao.", "# $(Get-HoraBr 'dd/MM/yyyy HH:mm:ss') por $quem")
            $vistos = @{}; $n = 0
            foreach ($l in [IO.File]::ReadAllLines($arg, $utf8)) {
                $n++
                if (-not $l.Trim() -or $l.TrimStart().StartsWith('#')) { continue }
                if ($l -notmatch '^([A-Z_][A-Z0-9_]*)=(.*)$') { Write-Host "ERRO: linha $n invalida"; $script:rc = 1; return }
                $k = $Matches[1]; $val = $Matches[2]
                if ($k -cnotmatch $RX_CHAVE -or $k -cmatch $RX_FORA) { Write-Host "ERRO: $k nao pode ser configurada pelo painel (fica no .env)"; $script:rc = 1; return }
                if ($val -match '[\x00-\x1f\x7f"`$\\]' -or $val.Length -gt 2000) { Write-Host "ERRO: valor invalido em $k"; $script:rc = 1; return }
                if ($vistos.ContainsKey($k)) { Write-Host "ERRO: $k repetida"; $script:rc = 1; return }
                $vistos[$k] = 1; $linhas += "$k=$val"
            }
            # 1) valida numa copia do gerador: se nao passar, nada muda
            $tst = Join-Path $env:TEMP ('sentinela-config-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
            New-Item -ItemType Directory -Force $tst | Out-Null
            foreach ($i in 'gerar.ps1', 'templates', 'scripts', 'VERSION', 'versoes-seguras.conf') { if (Test-Path (Join-Path $PROXY $i)) { Copy-Item (Join-Path $PROXY $i) $tst -Recurse } }
            $cand = Join-Path $tst 'painel.env'
            [IO.File]::WriteAllText($cand, (($linhas -join "`n") + "`n"), $utf8)
            $env:AR_PAINEL_ENV = $cand
            $ErrorActionPreference = 'Continue'
            $saidaGerar = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tst 'gerar.ps1') (Join-Path $PROXY '.env') 2>&1 | Out-String
            $codGerar = $LASTEXITCODE
            $ErrorActionPreference = 'Stop'
            Remove-Item Env:\AR_PAINEL_ENV
            if ($codGerar -ne 0) {
                $m = [regex]::Match($saidaGerar, 'ERRO: ([^\r\n]+)')
                Write-Host "ERRO: a configuracao nao passou na validacao: $(if ($m.Success) { $m.Groups[1].Value } else { 'veja o gerador' })"
                Remove-Item $tst -Recurse -Force -ErrorAction SilentlyContinue; $script:rc = 1; return
            }
            # 2) guarda a anterior e reaplica pelo configurar-windows.ps1
            $id = Get-HoraBr 'yyyyMMddHHmmss'
            New-Item -ItemType Directory -Force $PHIST | Out-Null
            $hist = Join-Path $PHIST "painel-$id.env"
            if (Test-Path $PENV) { Copy-Item $PENV $hist -Force } else { [IO.File]::WriteAllText($hist, '', $utf8) }
            Copy-Item $cand $PENV -Force
            Remove-Item $tst -Recurse -Force -ErrorAction SilentlyContinue
            $c = Invoke-ConfigInstalar
            if ($c -notin 0, 2) {
                if ((Get-Item $hist).Length -gt 0) { Copy-Item $hist $PENV -Force } else { Remove-Item $PENV -Force }
                Invoke-ConfigInstalar | Out-Null
                Write-Host 'ERRO: a instalacao recusou a configuracao nova (nginx); a anterior continua valendo. Veja logs\instalacao.log'
                $script:rc = 1; return
            }
            @(Get-ChildItem $PHIST -Filter 'painel-*.env' | Sort-Object Name -Descending) | Select-Object -Skip 30 | Remove-Item -Force
            Write-ConfigLog 'config-aplicada' $id
            if ($script:ConfirmarEm -gt 0) {
                # mudanca que pode cortar o acesso: volta sozinha se nao for confirmada a tempo
                $ate = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $script:ConfirmarEm
                [IO.File]::WriteAllText($PPEND, "ID=$id`nATE=$ate`n", $utf8)
                try {
                    $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" config reverter $id"
                    $g = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds($script:ConfirmarEm)
                    Register-ScheduledTask -TaskName "SentinelaConfigReverter-$id" -Action $a -Trigger $g -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
                } catch { Write-Host "AVISO: nao consegui agendar a reversao automatica: $($_.Exception.Message)" }
                Write-Host "PENDENTE $id $ate"
            }
            Write-Host "OK: configuracao aplicada ($id)."
        }
        'confirmar' {
            if (-not (Test-Path $PPEND)) { Write-Host 'ERRO: nenhuma configuracao esperando confirmacao'; $script:rc = 1; return }
            $pe = Read-EnvArq $PPEND
            if ($arg -ne $pe['ID']) { Write-Host "ERRO: a configuracao esperando confirmacao e a $($pe['ID'])"; $script:rc = 1; return }
            Unregister-ScheduledTask -TaskName "SentinelaConfigReverter-$arg" -Confirm:$false -ErrorAction SilentlyContinue
            Remove-Item $PPEND -Force
            Write-ConfigLog 'config-confirmada' $arg
            Write-Host "OK: configuracao $arg mantida."
        }
        'reverter' {
            $hist = Join-Path $PHIST "painel-$arg.env"
            if ($arg -notmatch '^\d{14}$' -or -not (Test-Path $hist)) { Write-Host "ERRO: versao $arg nao encontrada no historico"; $script:rc = 1; return }
            if ((Get-Item $hist).Length -gt 0) { Copy-Item $hist $PENV -Force } elseif (Test-Path $PENV) { Remove-Item $PENV -Force }
            $c = Invoke-ConfigInstalar
            if ($c -notin 0, 2) { Write-Host 'ERRO: nao consegui reaplicar a configuracao anterior; veja logs\instalacao.log'; $script:rc = 1; return }
            if ((Test-Path $PPEND) -and (Read-EnvArq $PPEND)['ID'] -eq $arg) { Remove-Item $PPEND -Force }
            Unregister-ScheduledTask -TaskName "SentinelaConfigReverter-$arg" -Confirm:$false -ErrorAction SilentlyContinue
            Write-ConfigLog 'config-revertida' $arg
            Write-Host "OK: configuracao anterior a $arg restaurada."
        }
        default { Write-Host 'use: config mostrar | config situacao | config aplicar <arquivo> [--confirmar-em <segundos>] | config confirmar <id> | config reverter <id>'; $script:rc = 1 }
    }
}

# ---- backups (tela Backups do painel) ----------------------------------------------------
# Sistemas (e-SUS, SAIS): o "original" e como estavam antes do Sentinela; os outros, guardados
# depois (instalacao, a pedido, antes de cada ajuste). Restaurar: o script do sistema guarda o
# estado atual antes e espera o sistema voltar a responder.
# Sentinela: .env, configuracao do painel, listas, paginas proprias e contas do painel. O pacote
# de migracao (exportar/importar) leva tudo isso, cifrado com senha, para outro servidor.
# Restaurar o Sentinela roda numa tarefa agendada (SYSTEM): a reinstalacao reinicia o painel, que
# e quem pediu. A situacao fica em ProgramData\nginx-acesso-restrito-ip\sentinela\restauracao.txt.
$RAIZ_BK = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip'; $DADOS_PNL = Join-Path $RAIZ_BK 'painel'
function Invoke-Sbk([string[]]$a) {   # @(codigo, saida) do sentinela-backup.py
    $py = Join-Path $Pasta 'python\python.exe'; $sbk = Join-Path $PROXY 'scripts\sentinela-backup.py'
    if (-not (Test-Path $py) -or -not (Test-Path $sbk)) { return @(1, "ERRO: $sbk ou o Python do painel nao encontrado (reinstale)") }
    # hora oficial (ultima medicao do diagnostico): datas dos backups certas mesmo com o relogio errado
    $hc = Join-Path $Pasta 'logs\hora-oficial.txt'; $env:SENTINELA_DESVIO = '0'
    try { $p_ = ([IO.File]::ReadAllText($hc).Trim() -split ' ')[0]; if ($p_ -match '^-?\d{1,9}$') { $env:SENTINELA_DESVIO = $p_ } } catch { }
    $ErrorActionPreference = 'Continue'
    $o = & $py -I $sbk @a 2>&1 | Out-String; $c = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    return @($c, $o.Trim())
}
function Save-BkSentinela([string]$motivo) {   # pasta do backup ou '' se falhou
    $v = ''; $va = Join-Path $Pasta 'versao.env'
    if (Test-Path $va) { foreach ($linhaV in [IO.File]::ReadAllLines($va, $utf8)) { if ($linhaV -match '^VERSAO=(.+)$') { $v = $Matches[1] } } }
    if (-not $v) { $v = '?' }   # o PowerShell 5.1 descarta argumento vazio ao chamar o Python
    $r = Invoke-Sbk @('guardar-sentinela', $RAIZ_BK, $motivo, (Join-Path $PROXY '.env'), $PENV, $L, (Join-Path $cfg 'extras'), $DADOS_PNL, $v)
    if ($r[0] -ne 0) { Write-Host $r[1]; return '' }
    return (($r[1] -split "`n")[-1]).Trim()
}
function Set-BkSituacao([string]$estado, [string]$nome, [string]$msg) {
    $d = Join-Path $RAIZ_BK 'sentinela'; New-Item -ItemType Directory -Force $d | Out-Null
    [IO.File]::WriteAllText((Join-Path $d 'restauracao.txt'), "estado=$estado`nquando=$(Get-HoraBr)`nnome=$nome`nmensagem=$msg`n", $utf8)
}
function Invoke-BkRestaurarAgora([string]$n) {   # roda na tarefa agendada (fora do painel)
    $antes = Save-BkSentinela 'antes-de-restaurar'
    if (-not $antes) { Set-BkSituacao 'erro' $n 'nao consegui guardar o estado atual; nada foi alterado'; $script:rc = 1; return }
    $arg = @((Join-Path $PROXY '.env'), $PENV, $L, (Join-Path $cfg 'extras'), $DADOS_PNL)
    $r = Invoke-Sbk (@('restaurar-sentinela', $RAIZ_BK, $n) + $arg)
    if ($r[0] -ne 0) { Set-BkSituacao 'erro' $n (($r[1] -replace '^ERRO: ', '') -split "`n")[0]; $script:rc = 1; return }
    $c = Invoke-ConfigInstalar
    if ($c -notin 0, 2) {
        [void](Invoke-Sbk (@('restaurar-sentinela', $RAIZ_BK, (Split-Path $antes -Leaf)) + $arg))
        Remove-Item (Join-Path $DADOS_PNL 'restaurar') -Recurse -Force -ErrorAction SilentlyContinue
        Invoke-ConfigInstalar | Out-Null
        Set-BkSituacao 'erro' $n 'a configuracao do backup nao pode ser aplicada (veja logs\instalacao.log); o Sentinela continua como estava'
        $script:rc = 1; return
    }
    Write-ConfigLog 'backup-restaurado' $n
    $msg = "Sentinela restaurado. Para desfazer, restaure o backup $(Split-Path $antes -Leaf)."
    $e = Move-BkContas
    if ($e) { $msg += " ATENCAO: as contas do painel ainda nao foram trocadas pelas do backup ($e); elas sao trocadas quando o servico do painel reiniciar." }
    Set-BkSituacao 'ok' $n $msg
}
# Contas do painel do backup (deixadas em painel\restaurar): com o servico do painel PARADO (o banco nao
# pode estar aberto), as atuais vao para painel\antes-de-restaurar-<data> e as do backup entram no lugar.
# O painel tambem faz essa troca ao iniciar (reserva). Devolve '' se deu certo (ou nada a trocar).
function Move-BkContas {
    $rs = Join-Path $DADOS_PNL 'restaurar'
    if (-not (Test-Path (Join-Path $rs 'painel.db'))) { return '' }
    $svc = 'nginx-acesso-restrito-painel'; $tinha = [bool](Get-Service $svc -ErrorAction SilentlyContinue)
    if ($tinha) { Stop-Service $svc -Force -ErrorAction SilentlyContinue }
    $g = Join-Path $DADOS_PNL ('antes-de-restaurar-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Force $g | Out-Null
    $erro = ''
    for ($i = 0; $i -lt 30; $i++) {   # ate 30 s: o processo do painel pode demorar a soltar o arquivo
        try {
            foreach ($a in 'painel.db', 'painel.db-wal', 'painel.db-shm', 'chave-2fa') {
                $f = Join-Path $DADOS_PNL $a; if (Test-Path -LiteralPath $f) { Move-Item -LiteralPath $f (Join-Path $g $a) -Force -ErrorAction Stop }
            }
            Move-Item -LiteralPath (Join-Path $rs 'painel.db') (Join-Path $DADOS_PNL 'painel.db') -Force -ErrorAction Stop
            if (Test-Path (Join-Path $rs 'chave-2fa')) { Move-Item -LiteralPath (Join-Path $rs 'chave-2fa') (Join-Path $DADOS_PNL 'chave-2fa') -Force -ErrorAction Stop }
            Remove-Item $rs -Recurse -Force -ErrorAction SilentlyContinue
            $erro = ''; break
        } catch { $erro = $_.Exception.Message; Start-Sleep 1 }
    }
    if ($erro) {   # nao conseguiu: as contas em uso voltam para o lugar (a troca fica para o proximo inicio do painel)
        foreach ($a in 'painel.db', 'painel.db-wal', 'painel.db-shm', 'chave-2fa') {
            $f = Join-Path $g $a; if ((Test-Path -LiteralPath $f) -and -not (Test-Path (Join-Path $DADOS_PNL $a))) { Move-Item -LiteralPath $f (Join-Path $DADOS_PNL $a) -Force -ErrorAction SilentlyContinue }
        }
    }
    if ($tinha) { Start-Service $svc -ErrorAction SilentlyContinue }
    return $erro
}
# Backup da desinstalacao (ProgramData\backup-desinstalacao-AAAAMMDD-HHMMSS): o restaurador
# (nginx-acesso-restrito-restaurar.exe) o devolve a uma instalacao nova. Vira um backup do Sentinela
# (motivo "desinstalacao") e segue o caminho de sempre: guarda o estado atual antes, restaura,
# reaplica e, se a configuracao nao subir, volta ao que estava. Os certificados voltam para ssl\.
function Invoke-BkRestaurarDesinstalacao([string]$n) {
    $d = Join-Path $RAIZ_BK $n
    if ($n -notmatch '^backup-desinstalacao-\d{8}-\d{6}$' -or -not (Test-Path (Join-Path $d 'proxy\.env'))) {
        Write-Host "ERRO: backup da desinstalacao nao encontrado: $n"; $script:rc = 1; return
    }
    $v = ''; $va = Join-Path $d 'versao.env'
    if (Test-Path $va) { foreach ($linhaV in [IO.File]::ReadAllLines($va, $utf8)) { if ($linhaV -match '^VERSAO=(.+)$') { $v = $Matches[1] } } }
    if (-not $v) { $v = '?' }   # o PowerShell 5.1 descarta argumento vazio ao chamar o Python
    $r = Invoke-Sbk @('guardar-sentinela', $RAIZ_BK, 'desinstalacao', (Join-Path $d 'proxy\.env'), (Join-Path $d 'proxy\painel.env'),
                      (Join-Path $d 'conf\acesso-restrito\listas'), (Join-Path $d 'conf\acesso-restrito\extras'), (Join-Path $d 'painel-dados'), $v)
    if ($r[0] -ne 0) { Write-Host $r[1]; Write-Host 'ERRO: nao consegui ler o backup da desinstalacao; nada foi alterado'; $script:rc = 1; return }
    $novo = (($r[1] -split "`n")[-1]).Trim(); $nome = Split-Path $novo -Leaf
    # backup de antes da 1.2.0 (sem PAINEL no .env): liga o painel, como a atualizacao faz
    $se = Join-Path $novo 'sentinela.env'
    if ((Test-Path $se) -and -not (Select-String -Path $se -Pattern '^\s*PAINEL\s*=' -Quiet)) { [IO.File]::AppendAllText($se, "`nPAINEL=1`n", $utf8) }
    foreach ($i in 'ssl', 'backup-acesso-restrito') {   # certificados e historico da configuracao (somam, nao apagam)
        $s = Join-Path $d $i
        if (Test-Path $s -PathType Container) { New-Item -ItemType Directory -Force (Join-Path $Pasta $i) | Out-Null; Copy-Item (Join-Path $s '*') (Join-Path $Pasta $i) -Recurse -Force }
    }
    Invoke-BkRestaurarAgora $nome
    $rt = Join-Path $RAIZ_BK 'sentinela\restauracao.txt'
    if (Test-Path $rt) { Write-Host ([IO.File]::ReadAllText($rt, $utf8)) }
}
function Start-BkRestaurar([string]$n) {   # agenda a restauracao (tarefa SYSTEM) e volta na hora
    if (-not (Test-Path (Join-Path $RAIZ_BK "sentinela\$n\sentinela.env"))) { Write-Host "ERRO: backup do Sentinela nao encontrado: $n"; $script:rc = 1; return }
    Set-BkSituacao 'andamento' $n 'restaurando (leva alguns minutos; o painel pode reiniciar)'
    try {
        $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" backups _restaurar sentinela $n"
        $g = New-ScheduledTaskTrigger -Once -At (Get-Date).AddYears(1)   # so para registrar; roda agora (Start-ScheduledTask)
        Register-ScheduledTask -TaskName 'nginx-acesso-restrito-restaurar-backup' -Action $a -Trigger $g -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
        Start-ScheduledTask -TaskName 'nginx-acesso-restrito-restaurar-backup'
        Write-Host "OK: restauracao do Sentinela iniciada ($n). Acompanhe em Backups (leva alguns minutos)."
    } catch { Write-Host "ERRO: nao consegui agendar a restauracao: $($_.Exception.Message)"; Set-BkSituacao 'erro' $n 'nao consegui agendar a restauracao'; $script:rc = 1 }
}
function Invoke-Backups([string]$sub, [string]$s, [string]$n) {
    $dirScr = Join-Path $PROXY 'scripts'
    switch ($sub) {
        'listar' { $r = Invoke-Sbk @('listar', $RAIZ_BK); if ($r[1]) { Write-Output $r[1] }; $script:rc = $r[0] }
        'guardar' {
            if ($s -in 'esus', 'sais') {
                Invoke-ComTravaAgentes { & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dirScr "$s-preparar.ps1") guardar; $script:rc = $LASTEXITCODE } 'config'
            } elseif ($s -eq 'sentinela') {
                $d = Save-BkSentinela 'manual'
                if ($d) { Write-Host "OK: configuracao do Sentinela guardada em $d" } else { Write-Host 'ERRO: nao consegui guardar o backup do Sentinela'; $script:rc = 1 }
            } else { Write-Host 'ERRO: use: backups guardar esus|sais|sentinela'; $script:rc = 1 }
        }
        { $_ -in 'restaurar', '_restaurar' } {
            if ($n -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$') { Write-Host 'ERRO: nome de backup invalido'; $script:rc = 1; return }
            if ($s -in 'esus', 'sais') {
                if (-not (Test-Path (Join-Path $RAIZ_BK "$s\$n\info.txt"))) { Write-Host "ERRO: backup nao encontrado: $s $n"; $script:rc = 1; return }
                Invoke-ComTravaAgentes { & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dirScr "$s-preparar.ps1") reverter $n; $script:rc = $LASTEXITCODE } 'config'
            } elseif ($s -eq 'sentinela') {
                if ($sub -eq '_restaurar') { Invoke-ComTravaAgentes { Invoke-BkRestaurarAgora $n } 'config' } else { Start-BkRestaurar $n }
            } elseif ($s -eq 'desinstalacao') {   # restaurador (como administrador): na hora, sem tarefa agendada
                Invoke-ComTravaAgentes { Invoke-BkRestaurarDesinstalacao $n } 'config'
            } else { Write-Host 'ERRO: use: backups restaurar esus|sais|sentinela|desinstalacao <nome>'; $script:rc = 1 }
        }
        'exportar' {   # <arquivo-com-a-senha> <arquivo-de-saida>
            if (-not $s -or -not (Test-Path $s) -or -not $n) { Write-Host 'ERRO: use: backups exportar <arquivo-com-a-senha> <arquivo-de-saida>'; $script:rc = 1; return }
            foreach ($x in 'esus', 'sais') { & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dirScr "$x-preparar.ps1") guardar migracao | Out-Null }
            $d = Save-BkSentinela 'migracao'
            if (-not $d) { Write-Host 'ERRO: nao consegui guardar o backup do Sentinela'; $script:rc = 1; return }
            $r = Invoke-Sbk @('exportar', $RAIZ_BK, $s, $n, $d); Write-Host $r[1]; $script:rc = $r[0]
        }
        'importar' {   # <arquivo-com-a-senha> <pacote>
            if (-not $s -or -not (Test-Path $s) -or -not $n -or -not (Test-Path $n)) { Write-Host 'ERRO: use: backups importar <arquivo-com-a-senha> <pacote.slmig>'; $script:rc = 1; return }
            $r = Invoke-Sbk @('importar', $RAIZ_BK, $s, $n); Write-Host $r[1]
            if ($r[0] -ne 0) { $script:rc = 1; return }
            $m = [regex]::Match($r[1], '(?m)^NOME=(\S+)'); Start-BkRestaurar $m.Groups[1].Value
        }
        default { Write-Host 'ERRO: use: backups listar | guardar esus|sais|sentinela | restaurar esus|sais|sentinela <nome> | exportar <senha> <saida> | importar <senha> <pacote>'; $script:rc = 1 }
    }
}

# ---- autodiagnostico da maquina principal (Windows) --------------------------------------
function Show-Diagnostico([switch]$SemSair, [switch]$Rapido) {
    $tmo = $(if ($Rapido) { 3 } else { 10 })   # Rapido: saude para o painel (sem internet, respostas curtas, nao grava)
    $res = New-Object System.Collections.Generic.List[string]; $script:dErros = 0; $script:dAvisos = 0
    function Add-Resultado([string]$n, [string]$m) { $res.Add("[$n] $m"); Write-Host "[$n] $m"; if ($n -eq 'ERRO') { $script:dErros++ }; if ($n -eq 'AVISO') { $script:dAvisos++ } }
    $env_ = @{}   # .env e, por cima, o painel.env
    foreach ($ea in @((Join-Path $Pasta 'proxy\.env'), (Join-Path $Pasta 'proxy\painel.env'))) {
        if (Test-Path $ea) { foreach ($l in [IO.File]::ReadAllLines($ea, $utf8)) { if ($l -match '^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$') { $env_[$Matches[1]] = $Matches[2].Trim().Trim('"') } } }
    }
    Write-Host "== Diagnostico da maquina principal ($(Get-HoraBr 'dd/MM/yyyy HH:mm:ss')) =="
    $va = Join-Path $Pasta 'versao.env'
    if (Test-Path $va) {
        $vv = @{}; foreach ($l in [IO.File]::ReadAllLines($va, $utf8)) { if ($l -match '^([A-Z_]+)=(.*)$') { $vv[$Matches[1]] = $Matches[2] } }
        $como = switch ($vv['INSTALACAO']) { 'nova' { 'instalacao nova' } 'reinstalacao' { 'reinstalacao' } 'atualizacao' { "atualizacao da $($vv['VERSAO_ANTERIOR'])" } 'downgrade' { "voltou da $($vv['VERSAO_ANTERIOR'])" } default { $vv['INSTALACAO'] } }
        Add-Resultado 'OK' "Sentinela Lite $($vv['VERSAO']) ($como em $($vv['INSTALADO_EM']))"
    } else { Add-Resultado 'AVISO' 'versao instalada desconhecida (instalada pela 1.0.0; reinstale para registrar)' }
    $t = Invoke-ArNginx $Pasta @('-t'); if ($t[0] -eq 0) { Add-Resultado 'OK' 'configuracao do nginx valida' } else { Add-Resultado 'ERRO' "nginx -t FALHOU: $(($t[1] -split "`n" | Select-String 'emerg' | Select-Object -First 1))" }
    $s = Get-CimInstance Win32_Service | Where-Object { $_.Name -eq 'nginx-acesso-restrito' }
    if ($s -and $s.State -eq 'Running') { Add-Resultado 'OK' "servico nginx-acesso-restrito em execucao (conta $($s.StartName))" } else { Add-Resultado 'ERRO' 'servico nginx-acesso-restrito PARADO ou ausente' }
    $dl = Join-Path $Pasta 'logs\diagnostico.txt'
    if (-not $Rapido) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Pasta 'verificar-nginx.ps1') -Nginx (Join-Path $Pasta 'nginx.exe') | Out-Null
        if ($LASTEXITCODE -eq 0) { Add-Resultado 'OK' 'nginx sem vulnerabilidades conhecidas' } else { Add-Resultado 'ERRO' 'nginx com vulnerabilidade conhecida: .\atualizar-nginx.ps1' }
    } elseif (Test-Path $dl) {
        # o que precisa de internet (avisos do nginx.org) vem do ultimo diagnostico completo (diario)
        $ultimo = [IO.File]::ReadAllText($dl, $utf8); $idade = [int]((Get-Date) - (Get-Item $dl).LastWriteTime).TotalHours
        if ($idade -gt 26) { Add-Resultado 'AVISO' "o diagnostico diario nao roda ha $idade h (tarefa agendada nginx-acesso-restrito-verificar)" }
        else { Add-Resultado 'OK' "diagnostico diario em dia ($((($ultimo -split "`n")[0] -replace '^== ', '').Trim()))" }
        if ($ultimo -match 'nginx com vulnerabilidade') { Add-Resultado 'ERRO' 'nginx com vulnerabilidade conhecida (diagnostico diario): .\atualizar-nginx.ps1' }
        else { Add-Resultado 'OK' 'nginx sem vulnerabilidades conhecidas (diagnostico diario)' }
    } else { Add-Resultado 'AVISO' 'o diagnostico diario ainda nao rodou (roda sozinho todo dia)' }
    foreach ($f in @(Get-ChildItem (Join-Path $cfg 'sistemas\*.conf')) + @(Get-ChildItem (Join-Path $cfg 'painel\*.conf') -ErrorAction SilentlyContinue)) {
        $txt = [IO.File]::ReadAllText($f.FullName, $utf8)
        if ($txt -notmatch 'ssl_certificate') { continue }   # o painel pela rede interna e HTTP (conferido abaixo)
        $dom = $(if ($txt -match 'server_name ([^_;][^;]*);') { $Matches[1] } else { $f.BaseName })
        if ($txt -match '(?m)^\s*ssl_certificate\s+([^;]+);') {
            $cp = $Matches[1].Trim(); if (-not [IO.Path]::IsPathRooted($cp)) { $cp = [IO.Path]::GetFullPath((Join-Path (Join-Path $Pasta 'conf') $cp)) }
            try { $c = New-Object Security.Cryptography.X509Certificates.X509Certificate2($cp); $dias = [int]($c.NotAfter - (Get-Date)).TotalDays
                if ($c.Issuer -eq $c.Subject) { Add-Resultado 'ERRO' "certificado de $dom e PROVISORIO (o navegador mostra 'nao seguro'): use o menu Iniciar > Sentinela Lite > Emitir certificado HTTPS (o dominio precisa apontar para este servidor e a porta 80 estar aberta)" }
                elseif ($dias -lt 15) { Add-Resultado 'ERRO' "certificado de $dom vence em $dias dia(s)" } elseif ($dias -lt 30) { Add-Resultado 'AVISO' "certificado de $dom vence em $dias dias" } else { Add-Resultado 'OK' "certificado de $dom valido por $dias dias" } }
            catch { Add-Resultado 'ERRO' "certificado de $dom ilegivel ($cp)" }
        }
        $up = @([regex]::Matches($txt, 'proxy_pass (https?://[^;]+);') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -notmatch '127\.0\.0\.1:18089' }) | Select-Object -First 1
        if ($up) { try { $null = Invoke-WebRequest -UseBasicParsing "$up/" -TimeoutSec $tmo; Add-Resultado 'OK' "sistema de $dom responde ($up)" } catch { if ($_.Exception.Response) { Add-Resultado 'OK' "sistema de $dom responde ($up)" } else { Add-Resultado 'ERRO' "sistema de $dom NAO responde em $up (servico parado?)" } } }
    }
    $perfis = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | ForEach-Object { switch ($_.NetworkCategory.ToString()) { 'DomainAuthenticated' { 'Domain' } 'Private' { 'Private' } default { 'Public' } } } | Sort-Object -Unique)
    $off = @($perfis | Where-Object { -not (Get-NetFirewallProfile -Profile $_).Enabled })
    if ($off) { Add-Resultado 'ERRO' "Firewall do Windows DESLIGADO na rede em uso ($($off -join ', ')): as protecoes de porta nao valem" } else { Add-Resultado 'OK' 'Firewall do Windows ligado na rede em uso' }
    if (Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: bloqueia acesso direto*' -ErrorAction SilentlyContinue) { Add-Resultado 'OK' 'porta interna do sistema fechada para fora' } else { Add-Resultado 'AVISO' 'regra que fecha a porta interna ausente (.\proteger-portas.ps1)' }
    if ($s -and $s.StartName -match 'LocalService') {
        if (Get-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar' -ErrorAction SilentlyContinue) { Add-Resultado 'OK' 'recarga graciosa disponivel (tarefa LocalService)' } else { Add-Resultado 'AVISO' 'tarefa de recarga graciosa ausente: mudancas vao reiniciar o servico' }
    }
    if ($env_['OUVINTE'] -eq '1') {
        $p = $(if ($env_['OUVINTE_PORTA']) { $env_['OUVINTE_PORTA'] } else { '18090' })
        $so = Get-Service 'nginx-acesso-restrito-ouvinte' -ErrorAction SilentlyContinue
        $vivo = $false; try { Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$p/__ar/sinal" -TimeoutSec $tmo | Out-Null } catch { if ($_.Exception.Response) { $vivo = $true } }
        if ($so -and $so.Status -eq 'Running' -and $vivo) { Add-Resultado 'OK' "ouvinte dos agentes em execucao (127.0.0.1:$p)" } else { Add-Resultado 'ERRO' 'ouvinte dos agentes PARADO ou sem resposta (servico nginx-acesso-restrito-ouvinte)' }
    }
    if ($env_['PAINEL'] -eq '1') {
        $pp = $(if ($env_['PAINEL_PORTA']) { $env_['PAINEL_PORTA'] } else { '18091' })
        $sp = Get-Service 'nginx-acesso-restrito-painel' -ErrorAction SilentlyContinue
        $pOk = $false; try { $pOk = (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$pp/estatico/painel.css" -TimeoutSec $tmo).StatusCode -eq 200 } catch { }
        if ($sp -and $sp.Status -eq 'Running' -and $pOk) { Add-Resultado 'OK' "painel administrativo em execucao (127.0.0.1:$pp)" }
        else { Add-Resultado 'ERRO' 'painel administrativo PARADO ou sem resposta (servico nginx-acesso-restrito-painel; veja logs\painel.log)' }
        $pr = $(if ($env_['PAINEL_PORTA_REDE']) { $env_['PAINEL_PORTA_REDE'] } else { '8090' })
        $rOk = $false; try { $rOk = (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$pr/estatico/painel.css" -TimeoutSec $tmo).StatusCode -eq 200 } catch { }
        if ($rOk) { Add-Resultado 'OK' "painel abre pela rede interna (http://<IP deste servidor>:$pr)" } else { Add-Resultado 'ERRO' "painel NAO abre pela rede interna na porta $pr" }
    }
    if ($env_['FIREWALL_RESTRITO'] -eq '1') {
        if (Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: redes nao confiaveis*' -ErrorAction SilentlyContinue) { Add-Resultado 'OK' 'firewall restrito as redes confiaveis ativo' } else { Add-Resultado 'ERRO' 'firewall restrito NAO esta ativo (.\redes-confiaveis.ps1 aplicar)' }
    }
    # relogio x hora oficial (internet). Na saude do painel (a cada minuto) vale a ultima medicao por 6 h.
    $hc = Join-Path $Pasta 'logs\hora-oficial.txt'; $hOf = $null
    if ($Rapido -and (Test-Path $hc) -and ((Get-Date) - (Get-Item $hc).LastWriteTime).TotalHours -lt 6) {
        $p_ = ([IO.File]::ReadAllText($hc, $utf8).Trim() -split ' ')
        if ($p_.Count -eq 3) { $hOf = @{ desvio = $(if ($p_[0] -eq '-') { $null } else { [int]$p_[0] }); fontes = [int]$p_[1]; total = [int]$p_[2] } }
    }
    if (-not $hOf) {
        $hOf = Get-HoraOficial $(if ($Rapido) { 3 } else { 4 })
        try { [IO.File]::WriteAllText($hc, "$(if ($null -eq $hOf.desvio) { '-' } else { $hOf.desvio }) $($hOf.fontes) $($hOf.total)", $utf8) } catch { }
    }
    $sit = Get-HoraSituacao $hOf; Add-Resultado $sit[0] $sit[1]
    try { $det = @(Get-MpThreatDetection -ErrorAction Stop | Where-Object { ($_.Resources -join ' ') -match 'nginx-acesso-restrito' })
        if ($det) { Add-Resultado 'ERRO' "o antivirus (Defender) detectou/bloqueou arquivos da proxy ($($det.Count) ocorrencia(s))" } else { Add-Resultado 'OK' 'antivirus (Defender): nenhuma deteccao nos arquivos da proxy' } }
    catch { Add-Resultado 'AVISO' 'antivirus: nao foi possivel consultar o Defender (outro antivirus?): confira se ele nao bloqueia nginx.exe/PowerShell' }
    $pol = Get-ExecutionPolicy -List | Where-Object { $_.Scope -in 'MachinePolicy', 'UserPolicy' -and $_.ExecutionPolicy -in 'AllSigned', 'RemoteSigned', 'Restricted' }
    if ($pol) { Add-Resultado 'ERRO' "politica de execucao imposta por GPO ($($pol.Scope): $($pol.ExecutionPolicy)): os scripts da proxy podem ser bloqueados" } else { Add-Resultado 'OK' 'politica de execucao: nenhuma GPO bloqueando os scripts' }
    if ($env_['GEOBLOQUEIO'] -eq '1') {
        $db = Join-Path $cfg 'listas\paises.db'
        if (-not (Test-Path $db) -or (Get-Item $db).Length -eq 0) { Add-Resultado 'ERRO' 'bloqueio por pais ligado, mas a lista de paises ainda nao foi baixada: ninguem esta sendo bloqueado por pais (tarefa nginx-acesso-restrito-geo)' }
        else {
            $ida = [int]((Get-Date) - (Get-Item $db).LastWriteTime).TotalDays
            if ($ida -gt 7) { Add-Resultado 'ERRO' "lista de paises desatualizada ha $ida dias (tarefa nginx-acesso-restrito-geo)" }
            elseif ($ida -gt 3) { Add-Resultado 'AVISO' "lista de paises sem atualizar ha $ida dias (tarefa nginx-acesso-restrito-geo)" }
            else { Add-Resultado 'OK' "bloqueio por pais ativo: so $(if ($env_['GEO_PAISES']) { $env_['GEO_PAISES'] } else { 'BR' }) chega aos sistemas" }
        }
    }
    $pend = Join-Path $Pasta 'proxy\painel-pendente.env'
    if (Test-Path $pend) {
        $ate = 0; foreach ($l in [IO.File]::ReadAllLines($pend, $utf8)) { if ($l -match '^ATE=(\d+)') { $ate = [long]$Matches[1] } }
        Add-Resultado 'AVISO' "alteracao da configuracao esperando confirmacao ate $([DateTimeOffset]::FromUnixTimeSeconds($ate).ToOffset([TimeSpan]::FromHours(-3)).ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture)): sem confirmar, volta sozinha"
    }
    $livre = [int]((Get-PSDrive ($Pasta.Substring(0, 1))).Free / 1MB)
    if ($livre -ge 500) { Add-Resultado 'OK' "espaco livre no disco: $livre MB" } else { Add-Resultado 'AVISO' "pouco espaco livre no disco: $livre MB" }
    $resumo = "Diagnostico: $($script:dErros) erro(s), $($script:dAvisos) aviso(s)."; Write-Host "== $resumo"
    if ($Rapido) { return }
    try { [IO.File]::WriteAllText((Join-Path $Pasta 'logs\diagnostico.txt'), "== $(Get-HoraBr 'dd/MM/yyyy HH:mm:ss')`r`n" + ($res -join "`r`n") + "`r`n== $resumo`r`n", $utf8) } catch { }
    try { if (-not [Diagnostics.EventLog]::SourceExists('nginx-acesso-restrito')) { New-EventLog -LogName Application -Source 'nginx-acesso-restrito' }
          Write-EventLog -LogName Application -Source 'nginx-acesso-restrito' -EventId 1010 -EntryType $(if ($script:dErros) { 'Error' } elseif ($script:dAvisos) { 'Warning' } else { 'Information' }) -Message ($resumo + "`n" + ($res -join "`n")) } catch { }
    if ($script:dErros -and -not $SemSair) { exit 1 }
}

function Show-Menu {
    $script:Interativo = $true
    while ($true) {
        Write-Host ''; Write-Host '== Sentinela Lite: zonas de seguranca, bloqueios e agentes =='
        Write-Host ' 1) Consultar um IP               2) Liberar IP de uma unidade (zona)'
        Write-Host ' 3) Bloquear IP                   4) Remover (desbloquear/desliberar) IP'
        Write-Host ' 5) Listar tudo                   6) Criar agente para uma UBS (token)'
        Write-Host ' 7) Ver agentes das UBS           8) Verificar se esta tudo certo'
        Write-Host ' 9) Ver bloqueios (e reverter falso positivo)'
        Write-Host ' 0) Sair'
        switch (Read-Host 'Digite o numero da opcao e Enter') {
            '6' { Invoke-Agente 'novo' (Read-Host 'Nome da unidade (ex.: UBS_CENTRO)') }
            '7' { Invoke-Agente 'listar' '' }
            '8' { Show-Diagnostico -SemSair }
            '1' { Show-Consulta (Read-Host 'IP') }
            '2' { $i = Read-Host 'IP ou faixa (ex.: 200.10.20.30 ou 200.10.20.0/24)'; $z = Read-Host 'Zona (ex.: UBS_CENTRO)'; $c = Read-Host 'Comentario (opcional)'; Invoke-ComTravaListas { Invoke-Liberar $i $z $c } }
            '3' { $i = Read-Host 'IP ou faixa'; $c = Read-Host 'Motivo'; Invoke-ComTravaListas { Invoke-Bloquear $i $c } }
            '4' { $i = Read-Host 'IP ou faixa'; Invoke-ComTravaListas { Invoke-Remover $i } }
            '5' { Show-Lista }
            '9' {
                Show-Bloqueios
                $i = Read-Host 'Desbloquear algum? IP (Enter = nao)'
                if ($i) {
                    $script:FalsoPositivo = (Read-Host 'Foi engano (falso positivo: o automatico nao bloqueia mais)? [s/N]') -match '^(s|sim)$'
                    Invoke-ComTravaListas { Invoke-Desbloquear $i }; $script:FalsoPositivo = $false
                }
            }
            '0' { return }
            default { Write-Host 'Opcao invalida.' }
        }
    }
}

switch ($Acao) {
    ''          { Show-Menu }
    'consultar' { Show-Consulta $Ip }
    'liberar'   { Invoke-ComTravaListas { Invoke-Liberar $Ip $Arg3 ($Resto -join ' ') }; exit $script:rc }
    'bloquear'  { $m = ((@($Arg3) + $Resto) -join ' ').Trim(); Invoke-ComTravaListas { Invoke-Bloquear $Ip $m }; exit $script:rc }
    'remover'   { Invoke-ComTravaListas { Invoke-Remover $Ip }; exit $script:rc }
    'desbloquear' { Invoke-ComTravaListas { Invoke-Desbloquear $Ip }; exit $script:rc }
    'expirar'   { Invoke-ComTravaListas { Invoke-Expirar }; exit $script:rc }
    'bloqueios' { Show-Bloqueios }
    'falso-positivo' { Invoke-ComTravaListas { Invoke-FalsoPositivo $(if ($Ip) { $Ip } else { 'listar' }) $Arg3 }; exit $script:rc }
    'listar'    { Show-Lista }
    'agente'    { Invoke-Agente $(if ($Ip) { $Ip } else { 'listar' }) $Arg3; exit $script:rc }
    'agentes'   { Invoke-Agente 'listar' '' }
    'config'    {
        [Console]::OutputEncoding = $utf8; $sub = $(if ($Ip) { $Ip } else { 'situacao' })
        # so leitura nao espera a trava: durante uma aplicacao (minutos) o painel continua lendo
        if ($sub -in 'mostrar', 'situacao') { Invoke-Config $sub '' } else { Invoke-ComTravaAgentes { Invoke-Config $sub $Arg3 } 'config' }
        exit $script:rc
    }
    'sistemas'  {   # e-SUS e SAIS deste servidor: detectar so le; ajustar e reverter so a pedido (com backup)
        [Console]::OutputEncoding = $utf8; $sub = $(if ($Ip) { $Ip } else { 'detectar' })
        $dirScr = Join-Path $Pasta 'proxy\scripts'
        if ($sub -eq 'detectar') {
            if ($Arg3 -and $Arg3 -ne '--backup') { Write-Host 'Uso: acesso-restrito.ps1 sistemas detectar [--backup]'; exit 1 }
            foreach ($s in 'esus', 'sais') {
                $scr = Join-Path $dirScr "$s-preparar.ps1"
                if (-not (Test-Path $scr)) { Write-Output "$($s.ToUpper())_ENCONTRADO=0"; continue }
                $a = @('detectar'); if ($Arg3 -eq '--backup') { $a += '-GuardarBackup' }
                & powershell -NoProfile -ExecutionPolicy Bypass -File $scr @a 2>$null
            }
            exit 0
        }
        if ($sub -notin 'ajustar', 'reverter' -or $Arg3 -notin 'esus', 'sais') { Write-Host 'Uso: acesso-restrito.ps1 sistemas detectar [--backup] | ajustar esus|sais | reverter esus|sais'; exit 1 }
        $scr = Join-Path $dirScr "$Arg3-preparar.ps1"
        if (-not (Test-Path $scr)) { Write-Host "ERRO: $scr nao encontrado (reinstale)."; exit 1 }
        $a = $(if ($sub -eq 'ajustar') { @('aplicar') } else { @('reverter', 'original') })
        Invoke-ComTravaAgentes { & powershell -NoProfile -ExecutionPolicy Bypass -File $scr @a; $script:rc = $LASTEXITCODE } 'config'
        exit $script:rc
    }
    'backups'   {   # tela Backups do painel: sistemas (o "original" = antes do Sentinela) e o proprio Sentinela
        [Console]::OutputEncoding = $utf8
        Invoke-Backups $(if ($Ip) { $Ip } else { 'listar' }) $Arg3 $(if ($Resto) { $Resto[0] } else { '' }); exit $script:rc
    }
    'restaurar' {   # o restaurador: sem nome abre o assistente; com --ultimo|<nome>, restaura direto (como no Linux)
        $exe = Join-Path $Pasta 'nginx-acesso-restrito-restaurar.exe'
        if (-not (Test-Path $exe)) { Write-Host "ERRO: $exe nao encontrado (reinstale a versao nova)."; exit 1 }
        if (-not $Ip) { Start-Process $exe; exit 0 }
        if ($Ip -eq '--original') {   # tudo como antes do Sentinela: a proxy e removida antes
            if ($Arg3 -ne '--sim') { Write-Host 'Voltar ao estado original REMOVE a proxy e devolve o e-SUS, o SAIS e o Firewall do Windows ao original. Para confirmar: .\acesso-restrito.ps1 restaurar --original --sim'; exit 1 }
            $p = Start-Process $exe -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/ORIGINAL=1') -PassThru -Wait
            Write-Host $(if ($p.ExitCode -eq 0) { 'OK: tudo de volta ao estado original.' } else { "ERRO: a volta ao estado original nao foi completa (codigo $($p.ExitCode))." }); exit $p.ExitCode
        }
        $b = $(if ($Ip -eq '--ultimo') { 'ultimo' } else { $Ip })
        Write-Host "Restaurando $b (leva alguns minutos: a configuracao e reaplicada)..."
        $p = Start-Process $exe -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', "/BACKUP=$b") -PassThru -Wait
        $rt = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\sentinela\restauracao.txt'
        if (Test-Path $rt) { Write-Host ([IO.File]::ReadAllText($rt, $utf8)) }
        if ($p.ExitCode -ne 0) { Write-Host "ERRO: restauracao nao concluida (codigo $($p.ExitCode)). Para ver a lista: .\acesso-restrito.ps1 restaurar" }
        exit $p.ExitCode
    }
    'desinstalar' {   # o desinstalador: abre o assistente; --sim desinstala sem perguntar (como no Linux)
        $exe = Join-Path $Pasta 'nginx-acesso-restrito-desinstalar.exe'
        if (-not (Test-Path $exe)) { Write-Host "ERRO: $exe nao encontrado."; exit 1 }
        $a = @(); if ($Ip -eq '--sim') { $a = @('/VERYSILENT', '/SUPPRESSMSGBOXES') }
        if (@($Ip, $Arg3) -contains '--manter-esus') { $a += '/MANTER_ESUS=1' }
        if ($a) { Start-Process $exe -ArgumentList $a } else { Start-Process $exe }
        exit 0
    }
    'diagnostico' { try { Invoke-ComTravaListas { Invoke-Expirar } | Out-Null } catch { }; Show-Diagnostico }
    'saude'     { [Console]::OutputEncoding = $utf8; Show-Diagnostico -SemSair -Rapido; exit 0 }
    'painel'    {   # administrador do painel (PAINEL=1): criar-admin, redefinir-senha, redefinir-2fa...
        $py = Join-Path $Pasta 'python\python.exe'
        if (-not (Test-Path $py)) { $cpy = Get-Command python.exe -ErrorAction SilentlyContinue | Where-Object { $_.Source -notmatch 'WindowsApps' } | Select-Object -First 1; $py = $(if ($cpy) { $cpy.Source } else { '' }) }
        $pnl = Join-Path $Pasta 'proxy\painel\sentinela-painel.py'
        if (-not $py -or -not (Test-Path $pnl)) { Write-Host 'ERRO: o painel nao esta instalado (PAINEL=1 no .env e reaplique a configuracao).'; exit 1 }
        if ($Ip -notin @('setup', 'criar-admin', 'redefinir-senha', 'redefinir-2fa', 'desbloquear', 'mostrar', 'conferir-auditoria')) {
            Write-Host 'Uso: acesso-restrito.ps1 painel setup|criar-admin|redefinir-senha|redefinir-2fa|desbloquear|mostrar|conferir-auditoria'; exit 1
        }
        $env:PAINEL_DADOS = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\painel'
        $extra = @(@($Arg3) + $Resto | Where-Object { $_ -ne '' })
        if ($Ip -eq 'setup' -and -not ($extra -contains '--arquivo')) {
            # chave nova pelo menu Iniciar: mostra e ja abre a tela de configuracao inicial preenchida
            $saida = & $py $pnl $Ip @extra 2>&1 | Out-String; $rcP = $LASTEXITCODE
            Write-Host $saida
            $k = [regex]::Match($saida, '[A-Za-z0-9]{5}(-[A-Za-z0-9]{5}){4}').Value
            if ($rcP -eq 0 -and $k -and [Environment]::UserInteractive) {
                $pr = '8090'; $ea = Join-Path $Pasta 'proxy\.env'
                if (Test-Path $ea) { foreach ($lp in [IO.File]::ReadAllLines($ea, $utf8)) { if ($lp -match '^\s*PAINEL_PORTA_REDE\s*=\s*(\d+)') { $pr = $Matches[1] } } }
                Write-Host "Abrindo o navegador em http://localhost:$pr/setup ..."
                try { Start-Process "http://localhost:$pr/setup#chave=$k" } catch { }
            }
            exit $rcP
        }
        & $py $pnl $Ip @extra
        exit $LASTEXITCODE
    }
    default     { Write-Host "Acao desconhecida: $Acao (use: consultar | liberar | bloquear | desbloquear | bloqueios | remover | listar | agente | diagnostico)"; exit 1 }
}
