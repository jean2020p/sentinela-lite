# Ouvinte dos agentes das UBS (nginx-acesso-restrito-ip) - Windows.
# Mesmo protocolo do ouvinte.py (Linux). Roda como servico (NSSM, SYSTEM), escuta
# so em 127.0.0.1; o nginx encaminha /__ar/sinal e aplica limite por IP.
#   - IP igual ao atual: so renova a validade (NADA muda no nginx, nada no log);
#   - IP novo/diferente: atualiza listas\zonas-dinamicas.conf e recarrega o nginx de
#     forma GRACIOSA (tarefa LocalService; nenhuma conexao cai); registra no log;
#   - sem sinal por AGENTE_EXPIRA segundos: o IP sai da lista (registrado).
# Seguranca: HMAC-SHA256 por unidade, janela de 5 min, nonce anti-replay, comparacao
# em tempo constante, corpo de no maximo 4 KB. Falha = 404 (o nginx mostra a pagina generica).
param([string]$Pasta = (Split-Path $PSScriptRoot -Parent), [int]$Porta = 18090, [int]$Expira = 1800)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path (Join-Path $Pasta 'nginx.exe'))) { $Pasta = $PSScriptRoot }
. (Join-Path $Pasta 'acesso-restrito-backup.ps1')
$L = Join-Path $Pasta 'conf\acesso-restrito\listas'
$AGT = Join-Path $L 'agentes.conf'; $DIN = Join-Path $L 'zonas-dinamicas.conf'; $EST = Join-Path $L 'agentes-estado.json'; $LOG = Join-Path $L 'agentes.log'
$VIN = Join-Path $L 'agentes-maquinas.json'   # unidade -> maquina vinculada
$utf8 = New-Object Text.UTF8Encoding($false)
$JANELA = 300; $nonces = @{}; $falhas = @{}

function Write-Log([string]$m) {   # nada de quebra de linha forjada no log
    $m = $m -replace '[\x00-\x08\x0a-\x1f\x7f]', '?'
    [IO.File]::AppendAllText($LOG, (Get-Date -Format 'dd/MM/yyyy HH:mm:ss') + "`t$m`n", $utf8)
}
function Write-LogFalha([string]$chave, [string]$m) {   # no maximo 1 registro por minuto por unidade/origem
    $agora = Get-Unix
    foreach ($k in @($falhas.Keys)) { if ($agora - $falhas[$k] -gt 60) { $falhas.Remove($k) } }
    if ($falhas.ContainsKey($chave)) { return }
    $falhas[$chave] = $agora; Write-Log $m
}
function Get-IpNormal([string]$t) {   # IP canonico ou '' (recusa scope-id "%x", loopback e formas estranhas)
    if ($t -notmatch '^[0-9A-Fa-f:.]{2,45}$') { return '' }
    $o = $null; if (-not [Net.IPAddress]::TryParse($t, [ref]$o)) { return '' }
    $s = $o.ToString()
    if ($s -match '%' -or $s -in '127.0.0.1', '::1', '0.0.0.0', '::') { return '' }
    return $s
}
function Get-Unix { [int64]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) }
function Get-Tokens {
    $t = @{}
    if (Test-Path $AGT) { foreach ($l in [IO.File]::ReadAllLines($AGT, $utf8)) { if ($l -match '^\s*([A-Z][A-Z0-9_]{1,30})\s+([0-9a-f]{64})\b') { $t[$Matches[1]] = $Matches[2] } } }
    return $t
}
function Get-Estado {
    $e = @{}
    if (Test-Path $EST) {
        try { $o = [IO.File]::ReadAllText($EST, $utf8) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $e[$p.Name] = @{ ip = $p.Value.ip; desde = [int64]$p.Value.desde; ultimo = [int64]$p.Value.ultimo; ts = [int64]$p.Value.ts } } } catch { }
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
        $desde = [DateTimeOffset]::FromUnixTimeSeconds($e[$un].desde).ToLocalTime().ToString('dd/MM/yyyy HH:mm')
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
    $rem = Join-Path $Pasta 'redes-confiaveis.ps1'
    if (Test-Path $rem) { & powershell -NoProfile -ExecutionPolicy Bypass -File $rem aplicar -Automatico | Out-Null }
    return $true
}
function Send-Resposta($ctx, [int]$cod, [string]$texto, [string]$tipo = 'text/plain') {
    $b = $utf8.GetBytes($texto); $ctx.Response.StatusCode = $cod; $ctx.Response.ContentType = $tipo
    $ctx.Response.ContentLength64 = $b.Length; $ctx.Response.OutputStream.Write($b, 0, $b.Length); $ctx.Response.Close()
}
function Invoke-Sinal($ctx) {
    $r = $ctx.Request
    if ($r.HttpMethod -ne 'POST' -or $r.Url.AbsolutePath -ne '/__ar/sinal' -or $r.ContentLength64 -le 0 -or $r.ContentLength64 -gt 4096) { return Send-Resposta $ctx 404 "nao encontrado`n" }
    $ms = New-Object IO.MemoryStream; $r.InputStream.CopyTo($ms); $corpo = $ms.ToArray()
    $un = [string]$r.Headers['X-AR-Unidade']; $ts = [string]$r.Headers['X-AR-Ts']; $sig = [string]$r.Headers['X-AR-Assinatura']; $origem = Get-IpNormal ([string]$r.Headers['X-Real-IP'])
    if ($un -cnotmatch '^[A-Z][A-Z0-9_]{1,30}$' -or $ts -notmatch '^\d{9,12}$' -or $sig -cnotmatch '^[0-9a-f]{64}$' -or -not $origem) { return Send-Resposta $ctx 404 "nao encontrado`n" }
    $tok = (Get-Tokens)[$un]
    if (-not $tok -or [Math]::Abs((Get-Unix) - [int64]$ts) -gt $JANELA) { return Send-Resposta $ctx 404 "nao encontrado`n" }
    $sha = Get-Hex ([Security.Cryptography.SHA256]::Create().ComputeHash($corpo))
    $h = New-Object Security.Cryptography.HMACSHA256 (, (Get-HexBytes $tok))
    $esperado = Get-Hex ($h.ComputeHash($utf8.GetBytes("POST`n/__ar/sinal`n$sha`n$ts`n$un")))
    if (-not (Test-Igual $esperado $sig)) { Write-LogFalha "$un$origem" "FALHA`t$un`tassinatura invalida vinda de $origem"; return Send-Resposta $ctx 404 "nao encontrado`n" }
    try { $d = $utf8.GetString($corpo) | ConvertFrom-Json } catch { return Send-Resposta $ctx 404 "nao encontrado`n" }
    $nonce = [string]$d.nonce; $maquina = [string]$d.maquina
    if ($d.unidade -cne $un -or $nonce -cnotmatch '^[0-9a-f]{16,64}$' -or $maquina -cnotmatch '^[0-9a-f]{16,64}$') { return Send-Resposta $ctx 404 "nao encontrado`n" }
    $agora = Get-Unix
    foreach ($k in @($nonces.Keys)) { if ($agora - $nonces[$k] -gt 2 * $JANELA) { $nonces.Remove($k) } }
    if ($nonces.ContainsKey($nonce)) { return Send-Resposta $ctx 404 "nao encontrado`n" }   # replay
    $nonces[$nonce] = $agora
    # O IP informado faz parte do que foi assinado: se veio de OUTRO endereco, o sinal foi
    # capturado e reenviado por terceiros (ou ha um proxy no caminho). Recusado.
    if ($d.ip -and (Get-IpNormal ([string]$d.ip)) -ne $origem) {
        Write-LogFalha "$un$origem" "AVISO`t$un`to agente assinou $(([string]$d.ip) -replace '[^0-9A-Fa-f:.]', ''), mas o sinal veio de $origem; recusado"
        return Send-Resposta $ctx 404 "nao encontrado`n"
    }
    # horario sempre crescente por unidade (gravado: vale mesmo depois de reiniciar o servico)
    $res = Invoke-ComTrava {
        $tokAtual = (Get-Tokens)[$un]
        if (-not $tokAtual -or -not (Test-Igual $tokAtual $tok)) { return @{ cod = 404; texto = "nao encontrado`n"; tipo = 'text/plain' } }
        $e = Get-Estado
        if ($e.ContainsKey($un) -and [int64]$ts -le [int64]$e[$un].ts) { return @{ cod = 404; texto = "nao encontrado`n"; tipo = 'text/plain' } }
        # Unidade VINCULADA a maquina do primeiro sinal valido: token copiado para outro
        # computador e recusado (alerta). Trocar o PC da UBS: acesso-restrito agente desvincular
        $nome = ([string]$d.nome -replace '[^A-Za-z0-9_.-]', ''); if (-not $nome) { $nome = '?' }; if ($nome.Length -gt 40) { $nome = $nome.Substring(0, 40) }
        $placa = ([string]$d.placa -replace '[^A-Za-z0-9 *]', ''); if (-not $placa) { $placa = '?' }; if ($placa.Length -gt 24) { $placa = $placa.Substring(0, 24) }
        $v = @{}; if (Test-Path $VIN) { try { $o = [IO.File]::ReadAllText($VIN, $utf8) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $v[$p.Name] = $p.Value } } catch { } }
        $idV = $(if ($v[$un] -is [string]) { $v[$un] } elseif ($v[$un]) { [string]$v[$un].maquina } else { '' })
        if (-not $idV) {
            $v[$un] = @{ maquina = $maquina; nome = $nome; placa = $placa; desde = $agora }
            Write-TextoAtomico $VIN (ConvertTo-Json $v -Compress -Depth 3); Write-Log "VINCULADO`t$un`tmaquina $($maquina.Substring(0,12)) ($nome, placa $placa)"
        } elseif ($idV -ne $maquina) {
            Write-Log "ALERTA`t$un`toutra maquina ($($maquina.Substring(0,12)), $nome, placa $placa) usou o token da unidade, vinda de $origem; recusado"
            return @{ cod = 404; texto = "nao encontrado`n"; tipo = 'text/plain' }
        }
        $mudou = $false
        if ($e.ContainsKey($un) -and $e[$un].ip -eq $origem) {
            $e[$un].ultimo = $agora; $e[$un].ts = [int64]$ts; Save-Estado $e   # nada muda no nginx
        } else {
            $velho = $(if ($e.ContainsKey($un)) { $e[$un].ip } else { $null })
            $e[$un] = @{ ip = $origem; desde = $agora; ultimo = $agora; ts = [int64]$ts }
            if (-not (Invoke-Aplicar $e)) { return @{ cod = 503; texto = "indisponivel`n"; tipo = 'text/plain' } }
            Save-Estado $e; $mudou = $true
            if ($velho) { Write-Log "MUDOU`t$un`tde $velho para $origem" } else { Write-Log "NOVO`t$un`t$origem" }
        }
        $json = '{"ok": true, "unidade": "' + $un + '", "ip": "' + $origem + '", "mudou": ' + $(if ($mudou) { 'true' } else { 'false' }) + ', "expira_em": ' + $Expira + '}'
        return @{ cod = 200; texto = "$json`n"; tipo = 'application/json' }
    }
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
Write-Host "ouvinte em 127.0.0.1:$Porta (expira em ${Expira}s)"
$proxima = (Get-Date).AddSeconds(60); $pendente = $ouv.GetContextAsync()
while ($ouv.IsListening) {
    if ($pendente.Wait(1000)) {
        $ctx = $pendente.Result; $pendente = $ouv.GetContextAsync()
        try { Invoke-Sinal $ctx } catch { Write-Log "ERRO`t$($_.Exception.Message)"; try { Send-Resposta $ctx 404 "nao encontrado`n" } catch { } }
    }
    if ((Get-Date) -ge $proxima) { $proxima = (Get-Date).AddSeconds(60); try { Invoke-Varredura } catch { Write-Log "ERRO`tvarredura: $($_.Exception.Message)" } }
}
