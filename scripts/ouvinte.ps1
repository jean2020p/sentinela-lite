# Ouvinte dos agentes das UBS (nginx-acesso-restrito-ip) - Windows.
# Mesmo protocolo do ouvinte.py (Linux). Roda como servico (NSSM, SYSTEM), escuta
# so em 127.0.0.1; o nginx encaminha /__ar/sinal e aplica limite por IP.
#   - IP igual ao atual: so renova a validade (NADA muda no nginx, nada no log);
#   - IP novo/diferente: atualiza listas\zonas-dinamicas.conf e recarrega o nginx de
#     forma GRACIOSA (tarefa LocalService; nenhuma conexao cai); registra no log;
#   - sem sinal por AGENTE_EXPIRA segundos: o IP sai da lista (registrado).
# Seguranca: HMAC-SHA256 por unidade, janela de 5 min, nonce anti-replay, comparacao
# em tempo constante, corpo de no maximo 4 KB. Falha = 404 (o nginx mostra a pagina generica).
# /__ar/teste: mesma assinatura (com o caminho /__ar/teste), mas NAO altera nada; so confirma
# o token e responde o IP visto e o vinculo (botao "Testar" do agente).
# Eventos (agentes-eventos.jsonl): cada pedido na rota dos agentes, aceito ou recusado, com
# categoria; repeticoes do mesmo IP/categoria/unidade viram contador (robo nao enche o disco).
# Bloqueio automatico (-AutoBloqueio 1): o IP que erra a rota dos agentes -AutoLimite vezes em
# 10 min (unidade inexistente, assinatura invalida, replay: robo varrendo) e bloqueado por
# -AutoHoras (0 = sem validade) pelo acesso-restrito.ps1, com a mesma protecao contra
# autobloqueio (nunca agente, zona, rede interna, o servidor nem falso positivo revertido).
# Roda em segundo plano (nao trava os sinais); no maximo 30 bloqueios automaticos por hora.
param([string]$Pasta = (Split-Path $PSScriptRoot -Parent), [int]$Porta = 18090, [int]$Expira = 1800,
      [int]$AutoBloqueio = 1, [int]$AutoLimite = 20, [int]$AutoHoras = 24)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path (Join-Path $Pasta 'nginx.exe'))) { $Pasta = $PSScriptRoot }
. (Join-Path $Pasta 'acesso-restrito-backup.ps1')
$L = Join-Path $Pasta 'conf\acesso-restrito\listas'
$AGT = Join-Path $L 'agentes.conf'; $DIN = Join-Path $L 'zonas-dinamicas.conf'; $EST = Join-Path $L 'agentes-estado.json'; $LOG = Join-Path $L 'agentes.log'
$VIN = Join-Path $L 'agentes-maquinas.json'   # unidade -> maquina vinculada
$EVT = Join-Path $L 'agentes-eventos.jsonl'; $EVT_MAX = 20MB; $agreg = @{}
$utf8 = New-Object Text.UTF8Encoding($false)
$JANELA = 300; $nonces = @{}; $falhas = @{}
# Hora oficial (internet; Get-HoraOficial em acesso-restrito-backup.ps1): o relogio deste Windows
# pode estar errado e a janela das assinaturas usa a hora oficial. Medida em segundo plano (nao
# trava os sinais) no inicio e a cada 6 h; sem consenso, tenta de novo em 5 min.
$script:HoraDesvio = 0; $script:horaProx = Get-Date; $script:horaTarefa = $null
function Update-HoraOficial {
    if ($script:horaTarefa) {
        if (-not $script:horaTarefa[1].IsCompleted) { return }
        $h = $null; try { $h = @($script:horaTarefa[0].EndInvoke($script:horaTarefa[1]))[0] } catch { }
        $script:horaTarefa[0].Dispose(); $script:horaTarefa = $null
        if ($h -and $null -ne $h.desvio) {
            if ([Math]::Abs($h.desvio) -gt 60 -and [Math]::Abs($h.desvio - $script:HoraDesvio) -gt 5) {
                Write-Log ("RELOGIO`to relogio deste servidor esta {0} s {1} em relacao a hora oficial ({2} de {3} fontes); compensado nas assinaturas" -f [Math]::Abs($h.desvio), $(if ($h.desvio -gt 0) { 'atrasado' } else { 'adiantado' }), $h.fontes, $h.total)
            }
            $script:HoraDesvio = [int]$h.desvio; $script:horaProx = (Get-Date).AddHours(6)
        } else { $script:horaProx = (Get-Date).AddMinutes(5) }
        return
    }
    if ((Get-Date) -lt $script:horaProx) { return }
    $p = [PowerShell]::Create(); [void]$p.AddScript("function Get-HoraOficial { ${function:Get-HoraOficial} }`nGet-HoraOficial 4")
    $script:horaTarefa = @($p, $p.BeginInvoke())
}
$AutoLimite = [Math]::Min([Math]::Max($AutoLimite, 5), 1000); $AutoHoras = [Math]::Min([Math]::Max($AutoHoras, 0), 8760)
$AUTO_JANELA = 600; $AUTO_MAX_HORA = 30; $SUSPEITAS = @('DESCONHECIDO', 'FALHA', 'REPETIDO')
$suspeitos = @{}; $tentados = @{}; $bloqHora = New-Object System.Collections.Generic.List[int64]; $autoProcs = New-Object System.Collections.ArrayList
$FERRAMENTA = Join-Path $Pasta 'acesso-restrito.ps1'; $BLQ = Join-Path $L 'bloqueados.conf'
$REDES = Join-Path $Pasta 'redes-confiaveis.ps1'; $script:redesPendente = $false
$PS = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Write-Log([string]$m) {   # nada de quebra de linha forjada no log
    $m = $m -replace '[\x00-\x08\x0a-\x1f\x7f]', '?'
    [IO.File]::AppendAllText($LOG, (Get-HoraBr 'dd/MM/yyyy HH:mm:ss') + "`t$m`n", $utf8)
}
function Write-LogFalha([string]$chave, [string]$m) {   # no maximo 1 registro por minuto por unidade/origem
    $agora = Get-Unix
    foreach ($k in @($falhas.Keys)) { if ($agora - $falhas[$k] -gt 60) { $falhas.Remove($k) } }
    if ($falhas.ContainsKey($chave)) { return }
    $falhas[$chave] = $agora; Write-Log $m
}
function Write-EventoLinha($reg) {
    try {
        if ((Test-Path $EVT) -and (Get-Item $EVT).Length -gt $EVT_MAX) { Move-Item $EVT "$EVT.1" -Force }
        $j = ConvertTo-Json $reg -Compress
        $j = [regex]::Replace($j, '[^\x20-\x7e]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })   # so ASCII, como o Linux
        [IO.File]::AppendAllText($EVT, "$j`n", $utf8)
    } catch { }   # registrar evento nunca derruba o ouvinte
}
function Write-Evento([string]$cat, [string]$ip, [string]$un = '', [string]$det = '', [int]$janela = 60) {
    # Categorias: AUTENTICADO, TESTE, FALHA, ALERTA, REPETIDO, FORA_DA_JANELA, IP_DIVERGENTE, DESCONHECIDO
    $un = ($un -replace '[^A-Za-z0-9_]', ''); if ($un.Length -gt 31) { $un = $un.Substring(0, 31) }
    $ip = ($ip -replace '[^0-9A-Fa-f:.]', ''); if ($ip.Length -gt 45) { $ip = $ip.Substring(0, 45) }; if (-not $ip) { $ip = '?' }
    $det = ($det -replace '[\x00-\x1f\x7f]', '?'); if ($det.Length -gt 200) { $det = $det.Substring(0, 200) }
    Add-Suspeito $cat $ip
    $k = "$cat|$ip|$un"; $agora = Get-Unix
    if ($agreg.ContainsKey($k) -and $agora - $agreg[$k].t -lt $agreg[$k].j) { $agreg[$k].n++; return }
    $agreg[$k] = @{ t = $agora; n = 0; j = $janela; cat = $cat; ip = $ip; un = $un }
    Write-EventoLinha ([ordered]@{ quando = $agora; cat = $cat; ip = $ip; unidade = $un; det = $det })
}
# ---- bloqueio automatico ----------------------------------------------------------------
function Start-Ferramenta([string[]]$argumentos, $info, [string]$script = $FERRAMENTA) {   # em segundo plano; o laco confere o fim
    $out = [IO.Path]::GetTempFileName(); $err = [IO.Path]::GetTempFileName()
    $a = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"") + $argumentos
    $p = Start-Process $PS -ArgumentList $a -PassThru -NoNewWindow -RedirectStandardOutput $out -RedirectStandardError $err
    $null = $p.Handle   # sem isto o PowerShell 5.1 perde o ExitCode do processo
    [void]$autoProcs.Add(@{ p = $p; out = $out; err = $err; info = $info })
}
function Request-Redes {   # atualiza o firewall em segundo plano, coalescendo pedidos concorrentes
    if (-not (Test-Path $REDES)) { return }
    if (@($autoProcs | Where-Object { $_.info.tipo -eq 'redes' }).Count) { $script:redesPendente = $true; return }
    $script:redesPendente = $false
    try { Start-Ferramenta @('aplicar', '-Automatico') @{ tipo = 'redes' } $REDES } catch { Write-Log "ERRO`tredes-confiaveis: $($_.Exception.Message)" }
}
function Add-Suspeito([string]$cat, [string]$ip) {
    if ($AutoBloqueio -ne 1 -or $SUSPEITAS -notcontains $cat -or -not $ip -or $ip -eq '?' -or -not (Get-IpNormal $ip)) { return }
    $agora = Get-Unix
    if (-not $suspeitos.ContainsKey($ip)) { $suspeitos[$ip] = New-Object System.Collections.Generic.List[int64] }
    $d = $suspeitos[$ip]; $d.Add($agora)
    while ($d.Count -and $agora - $d[0] -gt $AUTO_JANELA) { $d.RemoveAt(0) }
    if ($d.Count -lt $AutoLimite -or ($tentados.ContainsKey($ip) -and $agora - $tentados[$ip] -lt 3600)) { return }
    $tentados[$ip] = $agora; $n = $d.Count
    if ($suspeitos.Count -gt 5000) { foreach ($k in @($suspeitos.Keys)) { $v = $suspeitos[$k]; if (-not $v.Count -or $agora - $v[$v.Count - 1] -gt $AUTO_JANELA) { $suspeitos.Remove($k) } } }
    while ($bloqHora.Count -and $agora - $bloqHora[0] -gt 3600) { $bloqHora.RemoveAt(0) }
    if ($bloqHora.Count -ge $AUTO_MAX_HORA) { Write-Evento 'AUTOBLOQUEIO_RECUSADO' $ip '' "limite de $AUTO_MAX_HORA bloqueios automaticos por hora atingido" 600; return }
    $bloqHora.Add($agora)
    $motivo = "robo na rota dos agentes ($n tentativas suspeitas em $($AUTO_JANELA / 60) min, ex.: $cat)"
    $a = @('bloquear', $ip, "`"$motivo`"", '--automatico'); if ($AutoHoras) { $a += "--expira=$($AutoHoras)h" }
    Start-Ferramenta $a @{ tipo = 'bloquear'; ip = $ip; n = $n; motivo = $motivo }
}
function Update-Ferramenta {   # confere os bloqueios automaticos em andamento
    foreach ($x in @($autoProcs)) {
        if (-not $x.p.HasExited) { continue }
        $autoProcs.Remove($x)
        # o PowerShell 5.1 as vezes devolve ExitCode vazio no processo do Start-Process:
        # WaitForExit() acerta; se ainda vier vazio, confere na propria lista
        try { $x.p.WaitForExit() } catch { }
        $cod = $x.p.ExitCode
        try { $x.p.Dispose() } catch { }
        if ($null -eq $cod -and $x.info.tipo -eq 'bloquear') {
            $cod = $(if ((Test-Path $BLQ) -and ([IO.File]::ReadAllText($BLQ, $utf8) -match ('(?m)^' + [regex]::Escape($x.info.ip) + '\s.*automatico'))) { 0 } else { 1 })
        }
        $txt = ((Get-Content $x.out -Raw -ErrorAction SilentlyContinue) + ' ' + (Get-Content $x.err -Raw -ErrorAction SilentlyContinue)) -replace 'ERRO:', ''
        $txt = ($txt -split '\s+' | Where-Object { $_ }) -join ' '; if ($txt.Length -gt 200) { $txt = $txt.Substring(0, 200) }
        Remove-Item $x.out, $x.err -Force -ErrorAction SilentlyContinue
        $i = $x.info
        if ($i.tipo -eq 'redes') {
            if ($null -ne $cod -and $cod -ne 0) { Write-Log "ERRO`tredes-confiaveis (codigo $cod): $txt" }
            if ($script:redesPendente) { Request-Redes }
        } elseif ($i.tipo -eq 'expirar') {
            if ($cod -eq 0) { Write-Log "EXPIROU`t-`tbloqueio(s) com validade vencida removido(s)"; Write-Evento 'BLOQUEIO_EXPIROU' '-' '' 'validade vencida' 0 }
            else { Write-Log "ERRO`tnao consegui tirar os bloqueios vencidos: $txt" }
        } elseif ($cod -eq 0) {
            $val = $(if ($AutoHoras) { "por $AutoHoras h" } else { 'sem validade' })
            Write-Log "BLOQUEADO`t-`t$($i.ip) bloqueado automaticamente ${val}: $($i.motivo)"
            Write-Evento 'BLOQUEADO_AUTO' $i.ip '' "$val; $($i.n) tentativas em $($AUTO_JANELA / 60) min" 0
        } elseif ($cod -ne 3) {   # 3 = ja estava bloqueado
            Write-Log "AVISO`t-`t$($i.ip) nao foi bloqueado automaticamente: $txt"
            Write-Evento 'AUTOBLOQUEIO_RECUSADO' $i.ip '' $txt 0
        }
    }
}
function Invoke-ExpirarBloqueios {   # bloqueios com validade vencida saem (a ferramenta confere e recarrega)
    if (-not (Test-Path $BLQ) -or @($autoProcs | Where-Object { $_.info.tipo -eq 'expirar' }).Count) { return }
    $agora = Get-Unix
    # lista geral e a de cada cliente (listas\bloqueados-<C>.conf)
    $texto = ''
    foreach ($arq in @($BLQ) + @(Get-ChildItem $L -Filter 'bloqueados-*.conf' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })) {
        try { $texto += [IO.File]::ReadAllText($arq, $utf8) } catch { }
    }
    foreach ($m in [regex]::Matches($texto, 'exp=(\d{1,12})\]')) {
        if ([int64]$m.Groups[1].Value -le $agora) { Start-Ferramenta @('expirar') @{ tipo = 'expirar' }; return }
    }
}
function Write-EventosPendentes {
    $agora = Get-Unix
    foreach ($k in @($agreg.Keys)) {
        $a = $agreg[$k]
        if ($agora - $a.t -ge $a.j) {
            if ($a.n) { Write-EventoLinha ([ordered]@{ quando = $agora; cat = $a.cat; ip = $a.ip; unidade = $a.un; det = "repetido $($a.n) vez(es) desde $([DateTimeOffset]::FromUnixTimeSeconds($a.t).ToOffset([TimeSpan]::FromHours(-3)).ToString('HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture))"; repeticoes = $a.n }) }
            $agreg.Remove($k)
        }
    }
}
function Get-IpNormal([string]$t) {   # IP canonico ou '' (recusa scope-id "%x", loopback e formas estranhas)
    if ($t -notmatch '^[0-9A-Fa-f:.]{2,45}$') { return '' }
    $o = $null; if (-not [Net.IPAddress]::TryParse($t, [ref]$o)) { return '' }
    $s = $o.ToString()
    if ($s -match '%' -or $s -in '127.0.0.1', '::1', '0.0.0.0', '::') { return '' }
    return $s
}
function Get-Unix { [int64]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) + $script:HoraDesvio }   # hora oficial
function Get-Tokens {
    $t = @{}
    if (Test-Path $AGT) { foreach ($l in [IO.File]::ReadAllLines($AGT, $utf8)) { if ($l -match '^\s*([A-Z][A-Z0-9_]{1,30})\s+([0-9a-f]{64})\b') { $t[$Matches[1]] = $Matches[2] } } }
    return $t
}
function Get-Estado {
    $e = @{}
    if (Test-Path $EST) {
        try { $o = [IO.File]::ReadAllText($EST, $utf8) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $e[$p.Name] = @{ ip = $p.Value.ip; desde = [int64]$p.Value.desde; ultimo = [int64]$p.Value.ultimo; ts = [int64]$p.Value.ts }; if ($p.Value.versao) { $e[$p.Name].versao = [string]$p.Value.versao } } } catch { }
    }
    return $e
}
function Save-Estado($e) { Write-TextoAtomico $EST (ConvertTo-Json $e -Compress) }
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
function Get-NomeTrava {
    $norm = [IO.Path]::GetFullPath($L).TrimEnd('\').ToLowerInvariant()
    $hash = Get-Hex ([Security.Cryptography.SHA256]::Create().ComputeHash($utf8.GetBytes($norm)))
    return ('Global\nginx-acesso-restrito-agentes-' + $hash.Substring(0, 16))
}
function Invoke-ComTrava([scriptblock]$bloco) {
    $nome = Get-NomeTrava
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
        if (-not $preso) { throw "tempo esgotado aguardando trava dos agentes ($nome)" }
        return (& $bloco)
    } finally {
        if ($preso) { try { $mtx.ReleaseMutex() } catch { } }
        $mtx.Dispose()
    }
}
function Get-Hex([byte[]]$b) { -join ($b | ForEach-Object { $_.ToString('x2') }) }
function Get-HexBytes([string]$h) { [byte[]]($(for ($i = 0; $i -lt $h.Length; $i += 2) { [Convert]::ToByte($h.Substring($i, 2), 16) })) }
function Test-Igual([string]$a, [string]$b) {   # comparacao em tempo constante
    if ($a.Length -ne $b.Length) { return $false }
    $d = 0; for ($i = 0; $i -lt $a.Length; $i++) { $d = $d -bor ([int][char]$a[$i] -bxor [int][char]$b[$i]) }; return ($d -eq 0)
}
function Set-Dinamicas($e) {
    $cab = @(); if (Test-Path $DIN) { $cab = @([IO.File]::ReadAllLines($DIN, $utf8) | Where-Object { $_.StartsWith('#') }) }
    $linhas = foreach ($un in ($e.Keys | Sort-Object)) {
        $desde = [DateTimeOffset]::FromUnixTimeSeconds($e[$un].desde).ToOffset([TimeSpan]::FromHours(-3)).ToString('dd/MM/yyyy HH:mm', [Globalization.CultureInfo]::InvariantCulture)
        '{0,-40} {1};   # agente: desde {2}' -f $e[$un].ip, $un, $desde
    }
    $novo = -not (Test-Path $DIN)
    Write-TextoAtomico $DIN (((@($cab) + @($linhas)) -join "`n") + "`n")
    # arquivo recriado herda so Administradores/SYSTEM da pasta listas\: o nginx (LocalService) precisa ler
    if ($novo) { & icacls $DIN /grant '*S-1-5-19:R' | Out-Null }
}
function Invoke-Aplicar($e) {   # grava e recarrega; volta a lista se o nginx recusar
    $anterior = $(if (Test-Path $DIN) { [IO.File]::ReadAllText($DIN, $utf8) } else { '' })
    Set-Dinamicas $e
    if (-not (Update-ArNginx $Pasta)) {
        Write-TextoAtomico $DIN $anterior; Write-Log 'ERRO	nginx recusou a lista dinamica; mantida a anterior'; return $false
    }
    Request-Redes
    return $true
}
function Send-Resposta($ctx, [int]$cod, [string]$texto, [string]$tipo = 'text/plain') {
    $b = $utf8.GetBytes($texto); $ctx.Response.StatusCode = $cod; $ctx.Response.ContentType = $tipo
    $ctx.Response.ContentLength64 = $b.Length; $ctx.Response.OutputStream.Write($b, 0, $b.Length); $ctx.Response.Close()
}
function Read-CorpoLimite([IO.Stream]$stream, [int]$maxBytes = 4096, [int]$timeoutMs = 5000) {
    if ($null -eq $stream) { return $null }
    $ms = New-Object IO.MemoryStream
    $cts = New-Object Threading.CancellationTokenSource
    $buf = New-Object byte[] 1024
    $total = 0
    try {
        while ($true) {
            $pedir = [Math]::Min($buf.Length, ($maxBytes + 1) - $total)
            $t = $stream.ReadAsync($buf, 0, $pedir, $cts.Token)
            if (-not $t.Wait($timeoutMs)) {
                try { $cts.Cancel() } catch { }
                return $null
            }
            $lido = $t.Result
            if ($lido -le 0) { break }
            $total += $lido
            if ($total -gt $maxBytes) { return $null }
            $ms.Write($buf, 0, $lido)
        }
        return , $ms.ToArray()
    } catch {
        return $null
    } finally {
        $cts.Dispose()
        $ms.Dispose()
    }
}
function Invoke-Sinal($ctx) {
    $r = $ctx.Request; $rota = $r.Url.AbsolutePath
    if ($r.HttpMethod -ne 'POST' -or ($rota -ne '/__ar/sinal' -and $rota -ne '/__ar/teste')) { return Send-Resposta $ctx 404 "nao encontrado`n" }
    $origemBruta = [string]$r.Headers['X-Real-IP']; $origem = Get-IpNormal $origemBruta; $un = [string]$r.Headers['X-AR-Unidade']
    $negar = { param($cat, $det) Write-Evento $cat $(if ($origem) { $origem } else { $origemBruta }) $un $det; Send-Resposta $ctx 404 "nao encontrado`n" }
    if ($r.ContentLength64 -le 0 -or $r.ContentLength64 -gt 4096) { return & $negar 'DESCONHECIDO' 'corpo vazio ou grande demais' }
    $corpo = Read-CorpoLimite $r.InputStream 4096 5000
    if ($null -eq $corpo -or $corpo.Length -eq 0 -or $corpo.Length -gt 4096) {
        $ctx.Response.KeepAlive = $false
        return & $negar 'DESCONHECIDO' 'corpo invalido, grande demais ou tempo esgotado'
    }
    $ts = [string]$r.Headers['X-AR-Ts']; $sig = [string]$r.Headers['X-AR-Assinatura']
    if ($un -cnotmatch '^[A-Z][A-Z0-9_]{1,30}$' -or $ts -notmatch '^\d{9,12}$' -or $sig -cnotmatch '^[0-9a-f]{64}$' -or -not $origem) { return & $negar 'DESCONHECIDO' 'cabecalhos ausentes ou invalidos' }
    $tok = (Get-Tokens)[$un]
    if (-not $tok) { return & $negar 'DESCONHECIDO' 'unidade inexistente' }
    $dif = [int64]$ts - (Get-Unix)
    if ([Math]::Abs($dif) -gt $JANELA) { return & $negar 'FORA_DA_JANELA' ('relogio do agente {0:+0;-0} s' -f $dif) }
    $sha = Get-Hex ([Security.Cryptography.SHA256]::Create().ComputeHash($corpo))
    $h = New-Object Security.Cryptography.HMACSHA256 (, (Get-HexBytes $tok))
    $esperado = Get-Hex ($h.ComputeHash($utf8.GetBytes("POST`n$rota`n$sha`n$ts`n$un")))
    if (-not (Test-Igual $esperado $sig)) { Write-LogFalha "$un$origem" "FALHA`t$un`tassinatura invalida vinda de $origem"; return & $negar 'FALHA' 'assinatura invalida (token errado?)' }
    try { $d = $utf8.GetString($corpo) | ConvertFrom-Json } catch { return & $negar 'FALHA' 'corpo invalido' }
    $nonce = [string]$d.nonce; $maquina = [string]$d.maquina
    $versao = [string]$d.versao; if ($versao -notmatch '^\d{1,3}\.\d{1,3}\.\d{1,3}$') { $versao = '' }
    if ($d.unidade -cne $un -or $nonce -cnotmatch '^[0-9a-f]{16,64}$' -or $maquina -cnotmatch '^[0-9a-f]{16,64}$') { return & $negar 'FALHA' 'corpo invalido' }
    $agora = Get-Unix
    foreach ($k in @($nonces.Keys)) { if ($agora - $nonces[$k] -gt 2 * $JANELA) { $nonces.Remove($k) } }
    if ($nonces.ContainsKey($nonce)) { return & $negar 'REPETIDO' 'sinal repetido (replay)' }
    $nonces[$nonce] = $agora
    # O IP informado faz parte do que foi assinado: se veio de OUTRO endereco, o sinal foi
    # capturado e reenviado por terceiros (ou ha um proxy no caminho). Recusado.
    if ($d.ip -and (Get-IpNormal ([string]$d.ip)) -ne $origem) {
        $inf = ([string]$d.ip) -replace '[^0-9A-Fa-f:.]', ''
        Write-LogFalha "$un$origem" "AVISO`t$un`to agente assinou $inf, mas o sinal veio de $origem; recusado"
        return & $negar 'IP_DIVERGENTE' "assinou $inf"
    }
    $nome = ([string]$d.nome -replace '[^A-Za-z0-9_.-]', ''); if (-not $nome) { $nome = '?' }; if ($nome.Length -gt 40) { $nome = $nome.Substring(0, 40) }
    $placa = ([string]$d.placa -replace '[^A-Za-z0-9 *]', ''); if (-not $placa) { $placa = '?' }; if ($placa.Length -gt 24) { $placa = $placa.Substring(0, 24) }
    function Get-Vinculos { $v = @{}; if (Test-Path $VIN) { try { $o = [IO.File]::ReadAllText($VIN, $utf8) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $v[$p.Name] = $p.Value } } catch { } }; return $v }
    if ($rota -eq '/__ar/teste') {
        # Teste: NADA muda (vinculo, zonas, estado, nginx). So responde se esta tudo certo.
        $v = Get-Vinculos; $idV = $(if ($v[$un] -is [string]) { $v[$un] } elseif ($v[$un]) { [string]$v[$un].maquina } else { '' })
        $sit = $(if (-not $idV) { 'livre' } elseif ($idV -eq $maquina) { 'este' } else { 'outro' })
        Write-Evento 'TESTE' $origem $un ("vinculo $sit" + $(if ($versao) { "; agente $versao" } else { '' }))
        $json = '{"ok": true, "teste": true, "unidade": "' + $un + '", "ip": "' + $origem + '", "vinculo": "' + $sit + '", "hora_servidor": ' + (Get-Unix) + ', "expira_em": ' + $Expira + '}'
        return Send-Resposta $ctx 200 "$json`n" 'application/json'
    }
    # horario sempre crescente por unidade (gravado: vale mesmo depois de reiniciar o servico)
    $res = Invoke-ComTrava {
        $tokAtual = (Get-Tokens)[$un]
        if (-not $tokAtual -or -not (Test-Igual $tokAtual $tok)) { return @{ cod = 404; texto = "nao encontrado`n"; tipo = 'text/plain'; cat = 'FALHA'; det = 'unidade revogada durante o sinal' } }
        $e = Get-Estado
        if ($e.ContainsKey($un) -and [int64]$ts -le [int64]$e[$un].ts) { return @{ cod = 404; texto = "nao encontrado`n"; tipo = 'text/plain'; cat = 'REPETIDO'; det = 'horario repetido ou anterior ao ultimo sinal' } }
        # Unidade VINCULADA a maquina do primeiro sinal valido: token copiado para outro
        # computador e recusado (alerta). Trocar o PC da UBS: acesso-restrito agente desvincular
        $v = Get-Vinculos
        $idV = $(if ($v[$un] -is [string]) { $v[$un] } elseif ($v[$un]) { [string]$v[$un].maquina } else { '' })
        if (-not $idV) {
            $v[$un] = @{ maquina = $maquina; nome = $nome; placa = $placa; desde = $agora }
            Write-TextoAtomico $VIN (ConvertTo-Json $v -Compress -Depth 3); Write-Log "VINCULADO`t$un`tmaquina $($maquina.Substring(0,12)) ($nome, placa $placa)"
        } elseif ($idV -ne $maquina) {
            Write-Log "ALERTA`t$un`toutra maquina ($($maquina.Substring(0,12)), $nome, placa $placa) usou o token da unidade, vinda de $origem; recusado"
            return @{ cod = 404; texto = "nao encontrado`n"; tipo = 'text/plain'; cat = 'ALERTA'; det = "token usado em outra maquina ($nome)" }
        }
        $mudou = $false
        if ($e.ContainsKey($un) -and $e[$un].ip -eq $origem) {
            $e[$un].ultimo = $agora; $e[$un].ts = [int64]$ts; if ($versao) { $e[$un].versao = $versao }; Save-Estado $e   # nada muda no nginx
            $ev = @('AUTENTICADO', 'mesmo IP', 3600)
        } else {
            $velho = $(if ($e.ContainsKey($un)) { $e[$un].ip } else { $null })
            $e[$un] = @{ ip = $origem; desde = $agora; ultimo = $agora; ts = [int64]$ts }; if ($versao) { $e[$un].versao = $versao }
            if (-not (Invoke-Aplicar $e)) { return @{ cod = 503; texto = "indisponivel`n"; tipo = 'text/plain' } }
            Save-Estado $e; $mudou = $true
            if ($velho) { Write-Log "MUDOU`t$un`tde $velho para $origem" } else { Write-Log "NOVO`t$un`t$origem" }
            $ev = @('AUTENTICADO', $(if ($velho) { "IP mudou (antes $velho)" } else { 'IP novo' }), 60)
        }
        $json = '{"ok": true, "unidade": "' + $un + '", "ip": "' + $origem + '", "mudou": ' + $(if ($mudou) { 'true' } else { 'false' }) + ', "expira_em": ' + $Expira + '}'
        return @{ cod = 200; texto = "$json`n"; tipo = 'application/json'; ev = $ev }
    }
    if ($res.cat) { Write-Evento $res.cat $origem $un $res.det }
    if ($res.ev) { Write-Evento $res.ev[0] $origem $un $res.ev[1] $res.ev[2] }
    Send-Resposta $ctx $res.cod $res.texto $res.tipo
}
function Invoke-Varredura {
    Invoke-ComTrava {
        $e = Get-Estado; $agora = Get-Unix
        $vencidos = @($e.Keys | Where-Object { $agora - $e[$_].ultimo -gt $Expira })
        if (-not $vencidos) { return }
        foreach ($un in $vencidos) { Write-Log "EXPIROU`t$un`t$($e[$un].ip) (sem sinal ha mais de $([int]($Expira / 60)) min)"; $e.Remove($un) }
        if (Invoke-Aplicar $e) { Save-Estado $e }
    }
}

New-Item -ItemType Directory -Force $L | Out-Null
$ouv = New-Object Net.HttpListener; $ouv.Prefixes.Add("http://127.0.0.1:$Porta/__ar/"); $ouv.Start()
$auto = $(if ($AutoBloqueio -eq 1) { "bloqueio automatico: $AutoLimite tentativas em 10 min, " + $(if ($AutoHoras) { "por $AutoHoras h" } else { 'sem validade' }) } else { 'bloqueio automatico desligado' })
Write-Host "ouvinte em 127.0.0.1:$Porta (expira em ${Expira}s; $auto)"
$proxima = (Get-Date).AddSeconds(60); $pendente = $ouv.GetContextAsync()
while ($ouv.IsListening) {
    if ($pendente.Wait(1000)) {
        $ctx = $pendente.Result; $pendente = $ouv.GetContextAsync()
        try { Invoke-Sinal $ctx } catch { Write-Log "ERRO`t$($_.Exception.Message)"; try { Send-Resposta $ctx 404 "nao encontrado`n" } catch { } }
    }
    if ($autoProcs.Count) { try { Update-Ferramenta } catch { Write-Log "ERRO`tbloqueio automatico: $($_.Exception.Message)" } }
    try { Update-HoraOficial } catch { $script:horaTarefa = $null; $script:horaProx = (Get-Date).AddMinutes(5) }
    if ((Get-Date) -ge $proxima) {
        $proxima = (Get-Date).AddSeconds(60); try { Write-EventosPendentes } catch { }
        try { Invoke-Varredura } catch { Write-Log "ERRO`tvarredura: $($_.Exception.Message)" }
        try { Invoke-ExpirarBloqueios } catch { Write-Log "ERRO`texpirar bloqueios: $($_.Exception.Message)" }
    }
}
