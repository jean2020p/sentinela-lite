# Firewall restrito as REDES CONFIAVEIS (FIREWALL_RESTRITO=1) - Windows.
# Quem nao esta numa rede confiavel nao chega a NADA nesta maquina (Area de Trabalho
# Remota, WinRM, compartilhamentos, banco, qualquer porta), exceto as portas publicas
# da proxy (PORTAS_PUBLICAS, padrao 80,443): e por elas que os agentes das UBS avisam a
# troca de IP e o Let's Encrypt renova o certificado; o nginx as protege.
# Redes confiaveis = rede interna (IPS_LIBERADOS) + zonas manuais + IPS_GESTAO (sempre).
# As zonas DINAMICAS dos agentes ficam de fora de proposito: valem so no nginx
# (80/443). Um token vazado ou o IP de uma UBS atras de CGNAT nao pode abrir a
# Area de Trabalho Remota e o banco. A SAIDA nao muda e conexoes ja abertas
# NAO caem (o firewall do Windows guarda o estado das conexoes).
# Como: no Firewall do Windows, BLOQUEIO vence LIBERACAO; entao criamos regras de
# bloqueio (TCP e UDP) para TODOS os enderecos que NAO sao confiaveis (o complemento
# das redes confiaveis). Ping (ICMP) continua respondendo. Precisa do firewall LIGADO.
# FIREWALL_PROXY_RESTRITA=1: a proxy (80/443) TAMBEM fecha. Chegam a ela so as redes
# confiaveis e o IP atual de cada unidade com agente ativo (e so a ela, nunca ao resto
# da maquina). Abertas a qualquer rede ficam so a PORTA_AGENTES (o sinal dos agentes,
# nada do sistema) e a 80 se algum dominio usa Let's Encrypt.
# Uso (Administrador, na pasta do nginx):
#   .\redes-confiaveis.ps1 aplicar [-Forcar]  recusa se uma sessao remota aberta agora
#                                             (RDP/WinRM/SSH) ficaria de fora
#   .\redes-confiaveis.ps1 abrir              EMERGENCIA: remove a restricao
#   .\redes-confiaveis.ps1 status
#   .\redes-confiaveis.ps1 testar <IP>
# O ouvinte e a ferramenta chamam "aplicar -Automatico" a cada mudanca de lista
# (so atualiza os enderecos das regras existentes: nada cai).
param([string]$Acao = 'status', [string]$Ip = '', [switch]$Automatico, [switch]$Forcar)
$ErrorActionPreference = 'Stop'
$Pasta = $PSScriptRoot
$cfg = Join-Path $Pasta 'conf\acesso-restrito'
$prefixo = 'nginx-acesso-restrito-ip: redes nao confiaveis'
$env_ = @{}
$envArq = Join-Path $Pasta 'proxy\.env'
# .env e, por cima, o painel.env (configuracao feita pelo painel)
foreach ($a in @($envArq, (Join-Path $Pasta 'proxy\painel.env'))) {
    if (Test-Path $a) { foreach ($l in Get-Content $a -Encoding UTF8) { if ($l -match '^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$') { $env_[$Matches[1]] = $Matches[2].Trim().Trim('"') } } }
}
$ligado = $env_['FIREWALL_RESTRITO'] -eq '1'
$publicas = @(($(if ($env_['PORTAS_PUBLICAS']) { $env_['PORTAS_PUBLICAS'] } else { '80,443' })) -split '[,\s]+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ } | Sort-Object -Unique)
$restrita = $env_['FIREWALL_PROXY_RESTRITA'] -eq '1'
# portas da proxy: 80 + as portas externas dos sistemas (443 e as de <SISTEMA>_PORTA)
$psArq = Join-Path $cfg 'portas-sistemas.conf'
$portasProxy = @(80) + @($(if (Test-Path $psArq) { @(Get-Content $psArq | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ }) } else { @() }))
if ($portasProxy.Count -lt 2) { $portasProxy = @(80, 443) }
if (-not $restrita) { $publicas = @(@($publicas) + $portasProxy | Sort-Object -Unique) }   # os sistemas precisam estar alcancaveis
$portaAgentes = $(if ($env_['PORTA_AGENTES'] -match '^\d{2,5}$') { [int]$env_['PORTA_AGENTES'] } else { 8443 })
if ($restrita) {   # abertas a todos: so a porta dos agentes (com o ouvinte) e a 80 do Let's Encrypt
    $publicas = @()
    if ($env_['OUVINTE'] -eq '1') { $publicas += $portaAgentes }
    $le = Join-Path $cfg 'letsencrypt.conf'
    if ((Test-Path $le) -and (Select-String -Path $le -Pattern '^DOMINIOS=.+' -Quiet)) { $publicas += 80 }
}
# portas da proxy que, no modo restrito, so redes confiaveis e unidades com agente alcancam
$proxyFechada = @($portasProxy | Where-Object { $_ -notin $publicas })

# ---- aritmetica de enderecos (IPv4 e IPv6 com BigInteger) --------------------------------
function ConvertTo-Num([Net.IPAddress]$a) { $b = $a.GetAddressBytes(); [Array]::Reverse($b); return [Numerics.BigInteger]::new([byte[]]($b + [byte]0)) }
function ConvertTo-Ip([Numerics.BigInteger]$n, [int]$v) {
    $tam = $(if ($v -eq 4) { 4 } else { 16 }); $b = $n.ToByteArray(); $r = New-Object byte[] $tam
    for ($i = 0; $i -lt [Math]::Min($tam, $b.Length); $i++) { $r[$i] = $b[$i] }
    [Array]::Reverse($r); return ([Net.IPAddress]::new($r)).ToString()
}
function Get-Faixa([string]$t) {   # "rede/prefixo" ou IP -> @{v; ini; fim} (ou $null se invalido)
    $p = $t.Trim() -split '/'; $a = $null
    if (-not [Net.IPAddress]::TryParse($p[0], [ref]$a)) { return $null }
    $v = $(if ($a.AddressFamily -eq 'InterNetwork') { 4 } else { 6 }); $bits = $(if ($v -eq 4) { 32 } else { 128 })
    $pre = $bits; if ($p.Count -gt 1) { if ($p[1] -notmatch '^\d+$' -or [int]$p[1] -gt $bits) { return $null }; $pre = [int]$p[1] }
    if ($pre -eq 0) { return $null }   # 0.0.0.0/0 nao e "rede confiavel"
    $tamanho = [Numerics.BigInteger]::Pow(2, $bits - $pre); $ini = (ConvertTo-Num $a) / $tamanho * $tamanho
    return @{ v = $v; ini = $ini; fim = $ini + $tamanho - 1 }
}
function Get-Confiaveis {   # lista de faixas confiaveis (texto original), na ordem
    $r = New-Object System.Collections.Generic.List[string]
    foreach ($a in 'ips-liberados.conf', 'listas\zonas.conf') {
        $f = Join-Path $cfg $a
        if (Test-Path $f) { foreach ($l in Get-Content $f -Encoding UTF8) { if ($l -match '^\s*([0-9A-Fa-f:./]{2,})\s+\S+\s*;') { if ((Get-Faixa $Matches[1]) -and -not $r.Contains($Matches[1])) { $r.Add($Matches[1]) } } } }
    }
    foreach ($g in (($env_['IPS_GESTAO']) -split '[,;\s]+' | Where-Object { $_ })) { if ((Get-Faixa $g) -and -not $r.Contains($g)) { $r.Add($g) } }
    return $r.ToArray()
}
function Get-Unidades {   # IP atual das unidades com agente ativo (zonas dinamicas)
    $r = New-Object System.Collections.Generic.List[string]
    $f = Join-Path $cfg 'listas\zonas-dinamicas.conf'
    if (Test-Path $f) { foreach ($l in Get-Content $f -Encoding UTF8) { if ($l -match '^\s*([0-9A-Fa-f:.]{2,45})\s+\S+\s*;') { if ((Get-Faixa $Matches[1]) -and -not $r.Contains($Matches[1])) { $r.Add($Matches[1]) } } } }
    return $r.ToArray()
}
function Get-Complemento([int]$v, [string[]]$extra = @()) {   # faixas "ini-fim" de tudo que NAO e confiavel (nem loopback)
    $bits = $(if ($v -eq 4) { 32 } else { 128 }); $max = [Numerics.BigInteger]::Pow(2, $bits) - 1
    $fx = @(@(Get-Confiaveis) + @($extra) + $(if ($v -eq 4) { '127.0.0.0/8' } else { '::1' }) | ForEach-Object { Get-Faixa $_ } | Where-Object { $_.v -eq $v } | Sort-Object { $_.ini })
    $saida = New-Object System.Collections.Generic.List[string]; $prox = [Numerics.BigInteger]::Zero
    foreach ($f in $fx) {
        if ($f.ini -gt $prox) { $saida.Add((ConvertTo-Ip $prox $v) + '-' + (ConvertTo-Ip ($f.ini - 1) $v)) }
        if ($f.fim + 1 -gt $prox) { $prox = $f.fim + 1 }
    }
    if ($prox -le $max) { $saida.Add((ConvertTo-Ip $prox $v) + '-' + (ConvertTo-Ip $max $v)) }
    return $saida.ToArray()
}
function Test-Confiavel([string]$t) {
    $x = Get-Faixa $t; if (-not $x) { return $false }
    if (($x.v -eq 4 -and ($t -like '127.*')) -or $t -eq '::1') { return $true }
    foreach ($c in Get-Confiaveis) { $f = Get-Faixa $c; if ($f.v -eq $x.v -and $x.ini -ge $f.ini -and $x.ini -le $f.fim) { return $true } }
    return $false
}
function Get-PortasBloqueadas([int[]]$livres) {   # 1-65535 menos as portas livres, em faixas
    $r = New-Object System.Collections.Generic.List[string]; $ini = 1
    foreach ($p in ($livres | Sort-Object -Unique)) { if ($p -gt $ini) { $r.Add($(if ($p - 1 -eq $ini) { "$ini" } else { "$ini-$($p - 1)" })) }; $ini = $p + 1 }
    if ($ini -le 65535) { $r.Add($(if ($ini -eq 65535) { '65535' } else { "$ini-65535" })) }
    return $r.ToArray()
}
function Remove-Restricao {
    Get-NetFirewallRule -DisplayName "$prefixo*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    # versao antiga (so portas remotas): desfaz tambem
    Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: acesso remoto (redes confiaveis)' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    $g = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip\remoto-regras-desativadas.txt'
    if (Test-Path $g) { foreach ($n in Get-Content $g) { if ($n) { Enable-NetFirewallRule -Name $n -ErrorAction SilentlyContinue } }; Remove-Item $g -Force }
}

switch ($Acao) {
    'aplicar' {
        if (-not $ligado) { Remove-Restricao; exit 0 }
        if (-not $Automatico -and -not $Forcar) {
            if (-not $env_['IPS_GESTAO']) { Write-Host 'Recusado: defina IPS_GESTAO (IP fixo da equipe de TI) no proxy\.env antes de restringir o firewall. (-Forcar ignora)'; exit 1 }
            $fora = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in 3389, 5985, 5986, 22 -and $_.RemoteAddress -notmatch '^(127\.|::1$|0\.0\.0\.0)' } |
                ForEach-Object { $_.RemoteAddress -replace '^::ffff:', '' } | Sort-Object -Unique | Where-Object { -not (Test-Confiavel $_) })
            if ($fora) { Write-Host "Recusado: a(s) sessao(oes) remota(s) aberta(s) agora de $($fora -join ', ') perderiam o acesso a esta maquina. Inclua em IPS_GESTAO ou numa zona. (-Forcar ignora)"; exit 1 }
        }
        $nao = @(Get-Complemento 4) + @(Get-Complemento 6)
        # no modo restrito, a regra TCP geral deixa 80/443 para a regra da proxy, abaixo
        $livresTcp = $(if ($restrita) { @($publicas) + $portasProxy } else { $publicas })
        $regras = @(
            @{ n = "$prefixo (TCP)"; p = 'TCP'; portas = Get-PortasBloqueadas $livresTcp; rem = $nao },
            @{ n = "$prefixo (UDP)"; p = 'UDP'; portas = Get-PortasBloqueadas @(68, 546); rem = $nao }   # DHCP / DHCPv6 (cliente)
        )
        $nomeProxy = "$prefixo (proxy)"
        if ($restrita -and $proxyFechada.Count) {
            # proxy: bloqueia tudo que nao e confiavel NEM unidade com agente ativo
            $un = @(Get-Unidades)
            $regras += @{ n = $nomeProxy; p = 'TCP'; portas = [string[]]$proxyFechada; rem = @(Get-Complemento 4 $un) + @(Get-Complemento 6 $un) }
        } else { Get-NetFirewallRule -DisplayName $nomeProxy -ErrorAction SilentlyContinue | Remove-NetFirewallRule }
        foreach ($r in $regras) {
            if (Get-NetFirewallRule -DisplayName $r.n -ErrorAction SilentlyContinue) { Set-NetFirewallRule -DisplayName $r.n -RemoteAddress $r.rem -LocalPort $r.portas -Enabled True }
            else { New-NetFirewallRule -DisplayName $r.n -Direction Inbound -Action Block -Protocol $r.p -LocalPort $r.portas -RemoteAddress $r.rem -Profile Any -Description 'Firewall restrito as redes confiaveis (nginx-acesso-restrito-ip). Emergencia: redes-confiaveis.ps1 abrir' | Out-Null }
        }
        if (-not $Automatico) {
            if ($restrita) { Write-Host "OK: so redes confiaveis ($(@(Get-Confiaveis).Count)) e unidades com agente ativo ($(@(Get-Unidades).Count)) chegam a proxy; abertas a qualquer rede: $(if ($publicas) { $publicas -join ', ' } else { 'nenhuma' })." }
            else { Write-Host "OK: so redes confiaveis chegam a esta maquina ($(@(Get-Confiaveis).Count) rede(s)); de fora, so as portas $($publicas -join ', ') da proxy." }
            Write-Host 'Emergencia (volta ao normal): .\redes-confiaveis.ps1 abrir'
            $off = @(Get-NetFirewallProfile | Where-Object { -not $_.Enabled })
            if ($off) { Write-Host "AVISO: Firewall do Windows desligado em $($off.Name -join ', '): a restricao NAO vale nesses perfis."; exit 2 }
        }
    }
    'abrir' {
        Remove-Restricao
        Write-Host 'Firewall restrito REMOVIDO: qualquer rede volta a chegar a maquina (emergencia). Para restringir de novo: .\redes-confiaveis.ps1 aplicar'
        Write-Host 'Para manter assim mesmo apos mudancas nas listas: FIREWALL_RESTRITO=0 no proxy\.env.'
    }
    'status' {
        Write-Host "FIREWALL_RESTRITO=$(if ($ligado) { 1 } else { 0 })  FIREWALL_PROXY_RESTRITA=$(if ($restrita) { 1 } else { 0 })  abertas a todos: $(if ($publicas) { $publicas -join ', ' } else { 'nenhuma' })  gestao: $(if ($env_['IPS_GESTAO']) { $env_['IPS_GESTAO'] } else { '(nenhum)' })"
        if (Get-NetFirewallRule -DisplayName "$prefixo*" -ErrorAction SilentlyContinue) {
            Write-Host 'Restricao ATIVA. Redes confiaveis:'; Get-Confiaveis | ForEach-Object { Write-Host "  $_" }
            if ($restrita) { Write-Host 'Unidades com agente ativo (so a proxy):'; Get-Unidades | ForEach-Object { Write-Host "  $_" } }
        }
        else { Write-Host 'Restricao inativa: a maquina aceita conexoes de qualquer rede.' }
        $off = @(Get-NetFirewallProfile | Where-Object { -not $_.Enabled }); if ($off) { Write-Host "AVISO: Firewall do Windows desligado em $($off.Name -join ', ')." }
    }
    'testar' {
        if (-not (Get-Faixa $Ip)) { Write-Host 'Informe um IP: .\redes-confiaveis.ps1 testar 200.1.2.3'; exit 1 }
        if (Test-Confiavel $Ip) { Write-Host "$Ip e CONFIAVEL: chega a esta maquina." }
        elseif ($restrita -and ($Ip -in @(Get-Unidades))) { Write-Host "$Ip e de uma UNIDADE COM AGENTE: chega so a proxy (80/443)." }
        elseif ($restrita) { Write-Host "$Ip NAO e confiavel: nao chega a proxy; so a porta dos agentes/validacao ($(if ($publicas) { $publicas -join ', ' } else { 'nenhuma' }))." }
        else { Write-Host "$Ip NAO e confiavel: so chega as portas publicas da proxy ($($publicas -join ', '))." }
    }
    default { Write-Host 'Uso: .\redes-confiaveis.ps1 aplicar [-Forcar] | abrir | status | testar <IP>'; exit 1 }
}
