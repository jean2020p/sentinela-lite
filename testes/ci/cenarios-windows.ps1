# Testes de ponta a ponta do Sentinela Lite no Windows (GitHub Actions: windows-2022).
# Roda numa maquina DESCARTAVEL: instala com o instalador de verdade, reconfigura,
# desinstala e restaura. NAO rode num servidor de verdade.
#   powershell -ExecutionPolicy Bypass -File testes\ci\cenarios-windows.ps1 -Instalador (Get-Item releases\sentinela-lite_setup_v*_Windows.exe).FullName
# "Fora da rede" = conexoes saindo de 127.0.0.2 (a proxy so confia em 127.0.0.1 e IPS_LIBERADOS).
param([Parameter(Mandatory)][string]$Instalador, [string]$Agente = '', [string]$CacheNginx = '')
$ErrorActionPreference = 'Continue'
$Raiz = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Dom = 'esus.teste.local'; $Fora = '127.0.0.2'
$N = 'C:\Program Files\nginx-acesso-restrito'
$Trab = Join-Path $env:TEMP 'sentinela-ci'; New-Item -ItemType Directory -Force $Trab | Out-Null
$Corpo = Join-Path $Trab 'corpo.txt'
$script:ok = 0; $script:falhou = 0; $script:falhas = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object Text.UTF8Encoding($false)

# anotacao no GitHub Actions (aparece no resumo e no PR; varias linhas viram %0A)
function Write-Anotacao([string]$tipo, [string]$titulo, [string]$msg) {
    if ($env:GITHUB_ACTIONS) { Write-Host ("::$tipo title=Windows - ${titulo}::" + ($msg -replace '%', '%25' -replace "`r?`n", '%0A')) }
}
function Secao([string]$t) { Write-Host ''; Write-Host "=================== $t ===================" }
function Confere([string]$desc, $esperado, $obtido) {
    if ("$esperado" -eq "$obtido") { $script:ok++; Write-Host ('  [OK    ] {0,-62} {1}' -f $desc, $obtido) }
    else { $script:falhou++; $script:falhas.Add("$desc (esperado $esperado, obtido $obtido)"); Write-Host ('  [FALHOU] {0,-62} esperado {1}, obtido {2}' -f $desc, $esperado, $obtido); Write-Anotacao 'error' $desc "esperado $esperado, obtido $obtido" }
}
function Get-Cod([string]$origem, [string]$caminho, [string[]]$extra = @()) {
    $a = @('-sk', '-m', '15', '-o', $Corpo, '-w', '%{http_code}', '--interface', $origem, '--resolve', "${Dom}:443:127.0.0.1") + $extra + @("https://$Dom$caminho")
    $c = & curl.exe @a 2>$null; if (-not $c) { $c = '000' }; return $c
}
function Test-Generica { $t = [IO.File]::ReadAllText($Corpo, $utf8); if ($t -match 'Solicita' -and $t -notmatch '(?i)nginx') { 'sim' } else { 'nao' } }
function Set-EnvVal([string]$k, [string]$v) {
    $arq = "$N\proxy\.env"; $l = [Collections.Generic.List[string]]([IO.File]::ReadAllLines($arq, $utf8))
    $i = $l.FindIndex([Predicate[string]] { param($x) $x -match "^#?$k=" }); if ($i -ge 0) { $l[$i] = "$k=$v" } else { $l.Add("$k=$v") }
    [IO.File]::WriteAllText($arq, (($l -join "`n") + "`n"), $utf8)
}
function Invoke-Reaplicar { & powershell -NoProfile -ExecutionPolicy Bypass -File "$N\proxy\scripts\configurar-windows.ps1" -Pasta $N *> (Join-Path $Trab 'configurar.log'); $r = $LASTEXITCODE; Start-Sleep 3; return $r }
function Invoke-Ferramenta([string[]]$a) { & powershell -NoProfile -ExecutionPolicy Bypass -File "$N\acesso-restrito.ps1" @a 2>&1 | Out-String }
function Set-Simulador([bool]$ligado) {
    Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'esus_simulado.py' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep 1
    if ($ligado) {
        Start-Process python -ArgumentList @("`"$Raiz\testes\ci\esus_simulado.py`"", '8080', '127.0.0.1') -WindowStyle Hidden
        # espera responder (ate 30 s): a maquina do GitHub as vezes demora para subir o python
        for ($i = 0; $i -lt 30; $i++) { if ((& curl.exe -s -m 2 -o NUL -w '%{http_code}' http://127.0.0.1:8080/ 2>$null) -eq '200') { break }; Start-Sleep 1 }
    }
}
function Invoke-Sinal([string]$tok, [string]$caso) { (& python "$Raiz\testes\ci\sinal_agente.py" "https://$Dom" UBS_CI $tok $caso $Fora 2>&1 | Out-String).Trim() }
function Invoke-Sinal2([string]$tok, [string]$un) { (& python "$Raiz\testes\ci\sinal_agente.py" "https://$Dom" $un $tok valido $Fora 2>&1 | Out-String).Trim() }

Secao 'Preparacao'
$hosts = "$env:SystemRoot\System32\drivers\etc\hosts"
if (-not (Select-String -Path $hosts -Pattern " $Dom" -Quiet)) { Add-Content -Path $hosts -Value "127.0.0.1 $Dom" -Encoding ASCII }
# portas 80/443 livres (a maquina do GitHub pode trazer IIS/http.sys ou outro servico nelas)
function Get-DonosPorta {
    @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in 80, 443 } | ForEach-Object {
        $pr = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
        "$($_.LocalAddress):$($_.LocalPort) pid=$($_.OwningProcess) $($pr.ProcessName)" })
}
$antes = Get-DonosPorta
if ($antes) {
    foreach ($s in 'W3SVC', 'WAS', 'IISADMIN', 'WMSVC', 'MsDepSvc', 'SSDPSRV', 'PeerDistSvc', 'BranchCache') {
        Stop-Service $s -Force -ErrorAction SilentlyContinue
    }
    Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in 80, 443 -and $_.OwningProcess -gt 4 } |
        ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
    Start-Sleep 2
    if (@(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in 80, 443 -and $_.OwningProcess -eq 4 }).Count) {
        & net.exe stop http /y 2>&1 | Out-Null; & net.exe start http 2>&1 | Out-Null; Start-Sleep 2   # http.sys (processo System)
    }
    $depois = Get-DonosPorta
    Write-Anotacao 'warning' 'portas 80/443 ocupadas antes da instalacao' ((@('antes:') + $antes + @('depois:') + $depois + @((netsh http show servicestate view=requestq 2>$null | Select-String 'URL|Process|ID' | Select-Object -First 20 | ForEach-Object { "$_".Trim() }))) -join "`n")
}
$excl = (netsh int ipv4 show excludedportrange protocol=tcp 2>$null | Out-String)
if ($excl -match '(?m)^\s*(\d+)\s+(\d+)') {
    foreach ($m in [regex]::Matches($excl, '(?m)^\s*(\d+)\s+(\d+)')) {
        $a = [int]$m.Groups[1].Value; $b = [int]$m.Groups[2].Value
        if (($a -le 80 -and $b -ge 80) -or ($a -le 443 -and $b -ge 443)) { Write-Anotacao 'warning' 'porta reservada pelo Windows' "faixa excluida $a-$b" }
    }
}
Set-Simulador $true
Confere 'e-SUS simulado no ar (8080)' '200' (& curl.exe -s -o NUL -w '%{http_code}' http://127.0.0.1:8080/)

Secao '0. Verificacao previa (antes de qualquer mudanca; com impedimento, nada e instalado)'
$s = & powershell -NoProfile -ExecutionPolicy Bypass -File "$Raiz\scripts\verificar-requisitos.ps1" 2>&1 | Out-String; $r = $LASTEXITCODE
Confere 'verificacao previa: maquina limpa passa' '0' $r
if ($r -ne 0) { Write-Anotacao 'error' 'verificar-requisitos.ps1' (($s -split "`n" | Where-Object { $_ -match 'FALTA' }) -join "`n") }
$relReq = Join-Path $env:TEMP 'sentinela-lite-requisitos.txt'
function Invoke-InstaladorRecusado([string]$desc, [string]$motivo) {
    Remove-Item $relReq -Force -ErrorAction SilentlyContinue
    $p = Start-Process $Instalador -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/IPS=203.0.113.10', "/DOMINIO=$Dom", '/EMAIL=ci@exemplo.org', '/REDELOCAL=0') -PassThru
    [void]$p.WaitForExit(300000)
    Confere "${desc}: instalador recusa" 'True' ($p.ExitCode -ne 0)
    Confere "${desc}: relatorio aponta o motivo" 'True' ([bool](Select-String -Path $relReq -SimpleMatch $motivo -Quiet -ErrorAction SilentlyContinue))
    Confere "${desc}: nada foi instalado" 'False False' "$(Test-Path "$N\nginx.exe") $([bool](Get-Service nginx-acesso-restrito -ErrorAction SilentlyContinue))"
}
# outro programa na porta 80 (ex.: IIS, outro servidor web)
$ocupa = Start-Process python -ArgumentList @('-c', '"import socket,time; s=socket.socket(); s.bind((''0.0.0.0'', 80)); s.listen(1); time.sleep(600)"') -WindowStyle Hidden -PassThru
Start-Sleep 2
Invoke-InstaladorRecusado 'porta 80 de outro programa' 'porta 80 ocupada por: python'
Stop-Process -Id $ocupa.Id -Force -ErrorAction SilentlyContinue; Start-Sleep 1
# politica de grupo exigindo scripts assinados: o proprio PowerShell nao roda a verificacao
$pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell'
New-Item $pol -Force | Out-Null; Set-ItemProperty $pol -Name EnableScripts -Value 1 -Type DWord; Set-ItemProperty $pol -Name ExecutionPolicy -Value 'AllSigned'
Invoke-InstaladorRecusado 'GPO exigindo scripts assinados' 'o PowerShell nao executou a verificacao'
Remove-Item $pol -Recurse -Force

Secao '1. Instalacao silenciosa (sem nada instalado antes)'
$p = Start-Process $Instalador -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/IPS=203.0.113.10', "/DOMINIO=$Dom", '/EMAIL=ci@exemplo.org', '/MUNICIPIO=Teste', '/REDELOCAL=0') -PassThru
$terminou = $p.WaitForExit(900000)
Confere 'instalador termina (sem travar)' 'True' $terminou
Confere 'instalador sem erro' '0' $p.ExitCode
if ($p.ExitCode -ne 0 -or (Get-Service nginx-acesso-restrito -ErrorAction SilentlyContinue).Status -ne 'Running') {
    Write-Anotacao 'error' 'log da instalacao' ((@(Get-Content "$N\logs\instalacao.log" -Tail 25 -ErrorAction SilentlyContinue) + @(Get-Content "$N\logs\error.log" -Tail 5 -ErrorAction SilentlyContinue)) -join "`n")
}
Confere 'servico da proxy em execucao' 'Running' (Get-Service nginx-acesso-restrito -ErrorAction SilentlyContinue).Status
Confere 'win-acme embutido' 'True' (Test-Path "$N\win-acme\wacs.exe")
Confere 'chaves do nginx embutidas' 'True' ((@(Get-ChildItem "$N\chaves-nginx\*.key" -ErrorAction SilentlyContinue).Count) -gt 0)
Confere 'atualizacao automatica agendada' 'True' ([bool](Get-ScheduledTask -TaskName 'nginx-acesso-restrito-atualizar' -ErrorAction SilentlyContinue))
Confere 'certificado provisorio registrado como pendente' 'True' (Test-Path "$N\logs\certificado-pendente.txt")
$d = Invoke-Ferramenta @('diagnostico')
Confere 'diagnostico aponta o certificado provisorio' 'True' ($d -match 'PROVISORIO')
Confere 'diagnostico: nginx valido e servico no ar' 'True' (($d -match '\[OK\] configuracao do nginx valida') -and ($d -match '\[OK\] servico nginx-acesso-restrito em execucao'))
$V = (Get-Content (Join-Path $Raiz 'VERSION') -TotalCount 1).Trim()
function Get-VersaoEnv([string]$arq) { $h = @{}; if (Test-Path $arq) { foreach ($l in Get-Content $arq) { if ($l -match '^([A-Z_]+)=(.*)$') { $h[$Matches[1]] = $Matches[2] } } }; return $h }
$HW = "$env:ProgramData\nginx-acesso-restrito-ip\versao-historico.log"
$ve = Get-VersaoEnv "$N\versao.env"
Confere 'versao gravada (instalacao nova)' "$V nova" "$($ve['VERSAO']) $($ve['INSTALACAO'])"
Confere 'historico de versoes registrado' 'True' ([bool](Select-String -Path $HW -SimpleMatch "nova`t- -> $V" -Quiet -ErrorAction SilentlyContinue))
Confere 'diagnostico mostra a versao' 'True' ($d -match [regex]::Escape("[OK] Sentinela Lite $V"))
# saude (faixa "operando normalmente" do painel): rapida, sem internet
$s = Invoke-Ferramenta @('saude')
Confere 'saude: nginx valido e servico no ar' 'True' (($s -match '\[OK\] configuracao do nginx valida') -and ($s -match '\[OK\] servico nginx-acesso-restrito em execucao'))
Confere 'saude: usa o diagnostico diario (sem internet)' 'True' ($s -match 'diagnostico diario')

Secao '1b. Versoes: reinstalar, downgrade recusado e downgrade de proposito'
$reg = 'HKLM:\SOFTWARE\nginx-acesso-restrito-ip'
function Invoke-Instalador([string[]]$extra = @()) { $p = Start-Process $Instalador -ArgumentList (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') + $extra) -PassThru; [void]$p.WaitForExit(900000); return $p.ExitCode }
$r = Invoke-Instalador; $ve = Get-VersaoEnv "$N\versao.env"
Confere 'reinstalar a mesma versao: reinstalacao' "0 reinstalacao $V" "$r $($ve['INSTALACAO']) $($ve['VERSAO_ANTERIOR'])"
Set-ItemProperty $reg -Name Version -Value '99.0.0'   # como se estivesse instalada uma versao mais nova
$antes = (Get-FileHash "$N\versao.env").Hash
$r = Invoke-Instalador
Confere 'downgrade sem permissao: recusado e nada muda' 'True True' "$($r -ne 0) $($antes -eq (Get-FileHash "$N\versao.env").Hash)"
$r = Invoke-Instalador @('/PERMITIRDOWNGRADE=1'); $ve = Get-VersaoEnv "$N\versao.env"
Confere 'downgrade de proposito (/PERMITIRDOWNGRADE=1) instala e registra' "0 downgrade 99.0.0 $V" "$r $($ve['INSTALACAO']) $($ve['VERSAO_ANTERIOR']) $($ve['VERSAO'])"
Confere 'registro do Windows volta para a versao instalada' $V (Get-ItemProperty $reg).Version
Confere 'depois do downgrade: servico no ar e /reset bloqueado' 'Running 404' "$((Get-Service nginx-acesso-restrito).Status) $(Get-Cod $Fora '/reset')"

Secao '2. Protecao do /reset'
Confere 'de fora: /reset bloqueado com pagina generica' '404 sim' "$(Get-Cod $Fora '/reset') $(Test-Generica)"
Confere 'de fora: /RESET (caixa alta) bloqueado' '404' (Get-Cod $Fora '/RESET')
Confere 'de fora: pagina inicial do e-SUS abre' '200' (Get-Cod $Fora '/')
$sens = '{"query":"query X($input: CpfContraChaveInput!) { validateResetAdmin(input: $input) }"}'
[IO.File]::WriteAllText("$Trab\sens.json", $sens, $utf8)
Confere 'de fora: GraphQL validateResetAdmin bloqueado' '404' (Get-Cod $Fora '/api/graphql' @('-X', 'POST', '-H', 'Content-Type: application/json', '--data-binary', "@$Trab\sens.json"))
Confere 'de fora: GraphQL comum segue livre' '200' (Get-Cod $Fora '/api/graphql' @('-X', 'POST', '-H', 'Content-Type: application/json', '--data-binary', '{"query":"query T { __typename }"}'))
Confere 'de dentro: /reset chega ao e-SUS' '200' (Get-Cod '127.0.0.1' '/reset')
Confere 'de dentro: e a tela de reset do e-SUS' 'True' ([IO.File]::ReadAllText($Corpo) -match 'TELA DE RESET')
# a MESMA lista de ataques do Linux (testes\testar.sh, pelo bash do Git for Windows):
# variacoes de caminho, GraphQL disfarcado, codificacoes, limite por IP
$bash = "$env:ProgramFiles\Git\bin\bash.exe"
if (Test-Path $bash) {
    Push-Location $Raiz
    $env:TESTAR_ORIGEM = $Fora; $env:TESTAR_LIMITE = '1'; $env:PORTAS_INTERNAS = ' '   # ' ' = nao confere (vazio o PowerShell apaga)
    $s = & $bash testes/testar.sh $Dom externo 127.0.0.1 2>&1 | Out-String; $r = $LASTEXITCODE
    Confere 'testar.sh externo: todos os casos (mesma lista do Linux)' '0' $r
    if ($r -ne 0) { Write-Host $s; Write-Anotacao 'error' 'testar.sh externo' (($s -split "`n" | Where-Object { $_ -match 'FALHOU' }) -join "`n") }
    Remove-Item Env:TESTAR_ORIGEM, Env:TESTAR_LIMITE -ErrorAction SilentlyContinue
    $s = & $bash testes/testar.sh $Dom interno 127.0.0.1 2>&1 | Out-String; $r = $LASTEXITCODE
    Confere 'testar.sh interno: todos os casos' '0' $r
    if ($r -ne 0) { Write-Host $s; Write-Anotacao 'error' 'testar.sh interno' (($s -split "`n" | Where-Object { $_ -match 'FALHOU' }) -join "`n") }
    Remove-Item Env:PORTAS_INTERNAS -ErrorAction SilentlyContinue
    Pop-Location
} else { Confere 'bash do Git for Windows disponivel' 'True' 'False' }
# PORTAS_INTERNAS=' ' no testar.sh porque ele conecta em 127.0.0.1:8080 (o Firewall do Windows
# nao filtra loopback, permitindo a proxy alcancar o e-SUS). Aqui validamos a regra de bloqueio direto.
$fwBloq = @(Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: bloqueia acesso direto*' -ErrorAction SilentlyContinue)
$fwRegra = $fwBloq | Select-Object -First 1
$fwFiltro = $(if ($fwRegra) { $fwRegra | Get-NetFirewallPortFilter } else { $null })
Confere 'firewall: regra de bloqueio direto existe' 'True' ($fwBloq.Count -eq 1)
Confere 'firewall: regra ativa, Inbound e Block' 'True Inbound Block' $(if ($fwRegra) { "$($fwRegra.Enabled) $($fwRegra.Direction) $($fwRegra.Action)" } else { 'ausente' })
Confere 'firewall: regra bloqueia porta TCP 8080' 'TCP True' $(if ($fwFiltro) { "$($fwFiltro.Protocol) $((@($fwFiltro.LocalPort) -contains '8080'))" } else { 'ausente' })

Secao '3. Respostas genericas'
Confere 'erro 500 do sistema = pagina generica' '500 sim' "$(Get-Cod $Fora '/erro500') $(Test-Generica)"
Confere 'stack trace do sistema nao vaza' 'False' ([IO.File]::ReadAllText($Corpo) -match 'stack trace')
# redirecionamento do proprio sistema: codigo e destino intactos (o login do e-SUS depende disso)
$cab = Join-Path $Trab 'cab.txt'
Confere 'redirecionamento do sistema preservado' '302 True' "$(Get-Cod $Fora '/redireciona' @('-D', $cab)) $([bool](Select-String -Path $cab -Pattern '^location:' -Quiet))"
$grande = Join-Path $Trab 'grande.json'; [IO.File]::WriteAllText($grande, ('a' * 11000000))   # acima do limite de 10 MB do GraphQL
Confere 'corpo grande demais (413) = pagina generica' '413 sim' "$(Get-Cod $Fora '/api/graphql' @('-X', 'POST', '-H', 'Content-Type: application/json', '--data-binary', "@$grande")) $(Test-Generica)"
# upload legitimo: anexo de exame do PEC (ate 5 MB) passa (vai a arquivo temporario do nginx); acima de ESUS_LIMITE_ENVIO (50m) nao
$exame = Join-Path $Trab 'exame.pdf'; $b = New-Object byte[] 4900000; (New-Object Random).NextBytes($b); [IO.File]::WriteAllBytes($exame, $b)
$c = Get-Cod $Fora '/api/atendimento/anexarArquivo' @('-F', "file=@$exame;type=application/pdf")
Confere 'anexo de exame de 4,9 MB, de fora, chega ao sistema' '200 True' "$c $([IO.File]::ReadAllText($Corpo) -match 'POST recebido')"
$imp = Join-Path $Trab 'importacao.zip'; $fs = [IO.File]::Create($imp); $fs.SetLength(60000000); $fs.Close()
Confere 'envio acima de ESUS_LIMITE_ENVIO (50m) = 413' '413' (Get-Cod $Fora '/api/transmissao/importarFichas' @('-F', "file=@$imp"))
Remove-Item $exame, $imp -Force -ErrorAction SilentlyContinue
$c80 = & curl.exe -s -m 10 -o $Corpo -w '%{http_code}' --interface $Fora --resolve "${Dom}:80:127.0.0.1" "http://$Dom/" 2>$null
Confere 'HTTP -> HTTPS (redirecionamento da proxy, sem corpo)' '301 0' "$c80 $((Get-Item $Corpo).Length)"
Set-Simulador $false
Confere 'sistema fora do ar (502) = pagina generica' '502 sim' "$(Get-Cod $Fora '/') $(Test-Generica)"
Set-Simulador $true

Secao '4. So pelo dominio'
Confere 'HTTPS pelo IP: TLS recusado' '000' ((& curl.exe -sk -m 8 -o NUL -w '%{http_code}' --interface $Fora https://127.0.0.1/ 2>$null) -replace '^$', '000')
Confere 'HTTP pelo IP: conexao fechada sem resposta' '000' ((& curl.exe -s -m 8 -o NUL -w '%{http_code}' --interface $Fora http://127.0.0.1/ 2>$null) -replace '^$', '000')

Secao '5. Bloqueio de IP'
Invoke-Ferramenta @('bloquear', $Fora, 'teste automatico') | Out-Null; Start-Sleep 3
Confere 'IP bloqueado nao acessa nem a pagina inicial' '404 sim' "$(Get-Cod $Fora '/') $(Test-Generica)"
Confere 'IP bloqueado na porta 80: sem resposta' '000' ((& curl.exe -s -m 8 -o NUL -w '%{http_code}' --interface $Fora --resolve "${Dom}:80:127.0.0.1" "http://$Dom/" 2>$null) -replace '^$', '000')
Invoke-Ferramenta @('remover', $Fora) | Out-Null; Start-Sleep 3
Confere 'desbloqueado volta a acessar' '200' (Get-Cod $Fora '/')

Secao '6. Janela "Alterar configuracao" (salvar e aplicar)'
$saida = & powershell -NoProfile -ExecutionPolicy Bypass -File "$N\configurador.ps1" -TesteIps '203.0.113.10; abc' 2>&1 | Out-String
Confere 'IP invalido e recusado' 'True' ($saida -match 'use s')
& powershell -NoProfile -ExecutionPolicy Bypass -File "$N\configurador.ps1" -TesteIps '203.0.113.10, 198.51.100.20' *> $null
Confere 'IP novo gravado no .env' 'True' ([bool](Select-String -Path "$N\proxy\.env" -Pattern '^IPS_LIBERADOS=.*198\.51\.100\.20' -Quiet))
Confere 'IP novo aplicado na proxy' 'True' ([bool](Select-String -Path "$N\conf\acesso-restrito\ips-liberados.conf" -Pattern '198\.51\.100\.20' -Quiet))

Secao '7. Zonas de seguranca'
Set-EnvVal 'ESUS_ZONAS' 'TODAS'; Confere 'reaplicar com zonas' 'True' ((Invoke-Reaplicar) -in 0, 2)
Confere 'fora de zona: e-SUS inteiro bloqueado' '404' (Get-Cod $Fora '/')
Confere 'rede interna continua acessando' '200' (Get-Cod '127.0.0.1' '/')
Invoke-Ferramenta @('liberar', $Fora, 'UBS_CI', 'zona de teste') | Out-Null; Start-Sleep 3
Confere 'na zona: acessa o e-SUS' '200' (Get-Cod $Fora '/')
Confere 'na zona: /reset continua bloqueado' '404' (Get-Cod $Fora '/reset')
# protecao contra autobloqueio: IP de zona pede confirmacao; sem ela, nada muda
$s = Invoke-Ferramenta @('bloquear', $Fora, 'sem confirmar')
Confere 'bloquear IP de zona sem --confirmar: recusado e explica' 'True' ($s -match 'a zona UBS_CI')
Confere 'bloqueio nao confirmado: a zona segue acessando' '200' (Get-Cod $Fora '/')
$srv = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' } | Select-Object -First 1).IPAddress
if ($srv) {
    $s = Invoke-Ferramenta @('bloquear', $srv, 'teste', '--confirmar')
    Confere 'IP do proprio servidor: recusado mesmo com --confirmar' 'True' ($s -match 'proprio servidor')
    Confere 'IP do proprio servidor: nao entrou na lista' 'False' ([bool](Select-String -Path "$N\conf\acesso-restrito\listas\bloqueados.conf" -SimpleMatch -Pattern "$srv " -Quiet))
}
Invoke-Ferramenta @('bloquear', $Fora, 'bloqueio vence a zona', '--confirmar') | Out-Null; Start-Sleep 3
Confere 'bloqueado vence a zona (com --confirmar)' '404' (Get-Cod $Fora '/')
Confere 'motivo registra que foi confirmado apesar da zona' 'True' ([bool](Select-String -Path "$N\conf\acesso-restrito\listas\bloqueados.conf" -Pattern 'confirmado apesar de: .*zona UBS_CI' -Quiet))
Invoke-Ferramenta @('remover', $Fora) | Out-Null; Start-Sleep 2

Secao '8. Agentes das UBS'
# limite baixo de proposito: o limite de taxa do nginx (30/min) deixa passar poucos pedidos do robo
Set-EnvVal 'OUVINTE' '1'; Set-EnvVal 'AUTOBLOQUEIO_LIMITE' '8'; Confere 'reaplicar com o ouvinte' 'True' ((Invoke-Reaplicar) -in 0, 2)
# $Fora manda sinais errados DE PROPOSITO: na lista de falsos positivos, o automatico nao o pega
[IO.File]::AppendAllText("$N\conf\acesso-restrito\listas\autobloqueio-ignorar.conf", "$Fora   # CI: origem dos testes de sinal errado`n", $utf8)
Confere 'servico do ouvinte em execucao' 'Running' (Get-Service nginx-acesso-restrito-ouvinte -ErrorAction SilentlyContinue).Status
$tok = ([regex]::Match((Invoke-Ferramenta @('agente', 'novo', 'UBS_CI')), '\b[0-9a-f]{64}\b')).Value
Confere 'token criado (64 hex)' '64' $tok.Length
Confere 'antes do sinal: unidade bloqueada' '404' (Get-Cod $Fora '/')
foreach ($caso in 'assinatura-errada', 'corpo-adulterado', 'horario-velho', 'token-errado', 'ip-diferente') { Confere "sinal com $caso e recusado" '404' (Invoke-Sinal $tok $caso) }
Confere 'sinal valido e aceito' '200' (Invoke-Sinal $tok 'valido'); Start-Sleep 4
Confere 'depois do sinal: unidade acessa o e-SUS' '200' (Get-Cod $Fora '/')
Confere 'replay do mesmo sinal e recusado' '404' (Invoke-Sinal $tok 'replay')
Start-Sleep 1; Confere 'horario repetido (nonce novo) e recusado' '404' (Invoke-Sinal $tok 'horario-repetido')
$L = "$N\conf\acesso-restrito\listas"
Confere 'log registra a unidade nova' 'True' ([bool](Select-String -Path "$L\agentes.log" -Pattern 'NOVO.*UBS_CI' -Quiet))
# Botao "Testar" do agente (/__ar/teste): confere o token SEM alterar nada no servidor
$hdr = & curl.exe -sk -m 10 -D - -o NUL --interface $Fora --resolve "${Dom}:443:127.0.0.1" "https://$Dom/__ar/ip" 2>$null | Out-String
Confere '/__ar/ip anuncia o recurso de teste (sem numero de versao)' 'True' ($hdr -match '(?im)^x-ar-recursos:\s*teste')
function Get-EstadoListas { -join (@('agentes-estado.json', 'agentes-maquinas.json', 'zonas-dinamicas.conf') | ForEach-Object { if (Test-Path "$L\$_") { (Get-FileHash "$L\$_").Hash } }) }
$antes = Get-EstadoListas
Start-Sleep 1; Confere 'teste com token certo: aceito, maquina ja vinculada' '200 este' (Invoke-Sinal $tok 'teste')
Start-Sleep 1; Confere 'teste de outra maquina: aceito e avisa o vinculo' '200 outro' (Invoke-Sinal $tok 'teste-outra-maquina')
foreach ($caso in 'teste-token-errado', 'teste-com-sinal') { Start-Sleep 1; Confere "teste com $caso e recusado" '404 -' (Invoke-Sinal $tok $caso) }
Confere 'teste com unidade inexistente e recusado' '404 -' ((& python "$Raiz\testes\ci\sinal_agente.py" "https://$Dom" UBS_NAO_EXISTE $tok teste $Fora 2>&1 | Out-String).Trim())
Confere 'teste nao alterou estado, vinculo nem lista dinamica' $antes (Get-EstadoListas)
Confere 'teste nao gerou alerta de outra maquina' 'False' ([bool](Select-String -Path "$L\agentes.log" -Pattern 'ALERTA.*UBS_CI' -Quiet))
Start-Sleep 1; Confere 'sinal com a versao do agente e aceito' '200' (Invoke-Sinal $tok 'valido-versao')
Confere 'estado guarda a versao do agente' '1.2.0' $(try { ([IO.File]::ReadAllText("$L\agentes-estado.json") | ConvertFrom-Json).UBS_CI.versao } catch { '' })
Confere 'agentes: UBS_CI conectado, com a versao do agente' 'True' ((Invoke-Ferramenta @('agentes')) -match '(?m)^\s+UBS_CI\s+Conectado .* 1\.2\.0 ')
$E = "$L\agentes-eventos.jsonl"
foreach ($cat in 'AUTENTICADO', 'TESTE', 'FALHA', 'DESCONHECIDO', 'REPETIDO', 'FORA_DA_JANELA', 'IP_DIVERGENTE') {
    Confere "evento $cat registrado" 'True' ([bool](Select-String -Path $E -SimpleMatch -Pattern "`"cat`":`"$cat`"" -Quiet -ErrorAction SilentlyContinue))
}
Confere 'eventos: todas as linhas sao JSON valido' 'True' $(try { Get-Content $E | ForEach-Object { [void]($_ | ConvertFrom-Json) }; $true } catch { $false })
# bloqueio automatico: robo (127.0.0.5) passa do limite e e bloqueado com validade
$BL = "$L\bloqueados.conf"; $robo = '127.0.0.5'
$sig0 = '0' * 64
for ($i = 0; $i -lt 60; $i++) { & curl.exe -sk -m 5 -o NUL --interface $robo --resolve "${Dom}:443:127.0.0.1" -X POST -H 'X-AR-Unidade: ROBO_X' -H 'X-AR-Ts: 1' -H "X-AR-Assinatura: $sig0" -d '{}' "https://$Dom/__ar/sinal" 2>$null | Out-Null }
for ($i = 0; $i -lt 40; $i++) { if ((Test-Path $BL) -and (Select-String -Path $BL -Pattern '^127\.0\.0\.5 .*automatico' -Quiet)) { break }; Start-Sleep 1 }
Confere 'robo bloqueado automaticamente (com validade)' 'True' ([bool](Select-String -Path $BL -Pattern '^127\.0\.0\.5 .*automatico: robo na rota dos agentes.*exp=' -Quiet))
if (-not (Select-String -Path $BL -Pattern '^127\.0\.0\.5 ' -Quiet)) { Write-Anotacao 'error' 'bloqueio automatico: log' ((Get-Content "$L\agentes.log" -Tail 8 | Out-String) + (Get-Content "$N\logs\ouvinte.log" -Tail 8 -ErrorAction SilentlyContinue | Out-String)) }
for ($i = 0; $i -lt 10; $i++) { if (Select-String -Path $E -SimpleMatch -Pattern '"cat":"BLOQUEADO_AUTO","ip":"127.0.0.5"' -Quiet) { break }; Start-Sleep 1 }
Confere 'evento BLOQUEADO_AUTO registrado' 'True' ([bool](Select-String -Path $E -SimpleMatch -Pattern '"cat":"BLOQUEADO_AUTO","ip":"127.0.0.5"' -Quiet))
if (-not (Select-String -Path $E -SimpleMatch -Pattern 'BLOQUEADO_AUTO' -Quiet)) { Write-Anotacao 'error' 'bloqueio automatico: eventos' ((Get-Content $E -Tail 5 | Out-String) + (Get-Content "$L\agentes.log" -Tail 5 | Out-String)) }
Start-Sleep 2; Confere 'robo bloqueado nao chega mais a rota dos agentes' '404' (Get-Cod $robo '/__ar/ip')
$s = Invoke-Ferramenta @('bloqueios')
Confere 'bloqueios: lista o automatico com validade e como reverter' 'True' (($s -match '(?m)^\s+127\.0\.0\.5 .* automatico +ate ') -and ($s -match 'falso-positivo'))
Confere 'listar tambem mostra o bloqueio automatico' 'True' ((Invoke-Ferramenta @('listar')) -match '(?m)^\s+127\.0\.0\.5 .* automatico')
Invoke-Ferramenta @('liberar', '127.0.0.7', 'UBS_AUTO', 'zona de teste') | Out-Null
$s = Invoke-Ferramenta @('bloquear', '127.0.0.7', 'robo?', '--automatico', '--confirmar'); $r = $LASTEXITCODE
Confere 'automatico nao bloqueia IP de zona (nem com --confirmar)' '2 True False' "$r $($s -match 'zona UBS_AUTO') $([bool](Select-String -Path $BL -Pattern '^127\.0\.0\.7 ' -Quiet))"
Invoke-Ferramenta @('remover', '127.0.0.7') | Out-Null
Invoke-Ferramenta @('desbloquear', $robo, '--falso-positivo') | Out-Null; $r = $LASTEXITCODE; Start-Sleep 2
Confere 'desbloquear --falso-positivo' '0 False' "$r $([bool](Select-String -Path $BL -Pattern '^127\.0\.0\.5 ' -Quiet))"
Confere 'desbloqueado volta a chegar a rota dos agentes' '200' (Get-Cod $robo '/__ar/ip')
$s = Invoke-Ferramenta @('bloquear', $robo, 'robo', '--automatico'); $r = $LASTEXITCODE
Confere 'falso positivo: o automatico nao bloqueia de novo' '2 True' "$r $($s -match 'falsos positivos')"
Invoke-Ferramenta @('bloquear', $robo, 'manual') | Out-Null; Confere 'falso positivo: o manual ainda pode bloquear' '0' $LASTEXITCODE
Invoke-Ferramenta @('remover', $robo) | Out-Null; Invoke-Ferramenta @('falso-positivo', 'remover', $robo) | Out-Null
Invoke-Ferramenta @('bloquear', $robo, 'robo', '--automatico', '--expira', '1s') | Out-Null; Confere 'falso-positivo remover: o automatico volta a valer' '0' $LASTEXITCODE
Start-Sleep 2; Invoke-Ferramenta @('expirar') | Out-Null
Confere 'bloqueio com validade vencida sai sozinho' 'False' ([bool](Select-String -Path $BL -Pattern '^127\.0\.0\.5 ' -Quiet))
Confere 'expiracao registrada em alteracoes.log' 'True' ([bool](Select-String -Path "$L\alteracoes.log" -Pattern "`tautomatico`texpirou`t" -Quiet))
Invoke-Ferramenta @('bloquear', '127.0.0.9', 'x', '--expira', '3semanas') | Out-Null; Confere 'duracao invalida em --expira e recusada' '1' $LASTEXITCODE
Start-Sleep 1; Confere 'token copiado para outra maquina e recusado' '404' (Invoke-Sinal $tok 'outra-maquina')
Confere 'token copiado: alerta no log' 'True' ([bool](Select-String -Path "$L\agentes.log" -Pattern 'ALERTA.*UBS_CI' -Quiet))
Confere 'agentes: token copiado aparece como Problema' 'True' ((Invoke-Ferramenta @('agentes')) -match '(?m)^\s+UBS_CI\s+Problema ')
Invoke-Ferramenta @('agente', 'desvincular', 'UBS_CI') | Out-Null
Start-Sleep 1; Confere 'depois de desvincular: maquina nova aceita' '200' (Invoke-Sinal $tok 'outra-maquina')
Invoke-Ferramenta @('agente', 'revogar', 'UBS_CI') | Out-Null; Start-Sleep 3
Confere 'revogado: o IP sai na hora' '404' (Get-Cod $Fora '/')
Start-Sleep 1; Confere 'token revogado: sinal novo e recusado' '404' (Invoke-Sinal $tok 'valido')
Confere 'token revogado: o IP nao volta' '404' (Get-Cod $Fora '/')
# corrida: revogar ENQUANTO a unidade manda sinais; o IP nao pode voltar e os arquivos ficam integros
$tok3 = ([regex]::Match((Invoke-Ferramenta @('agente', 'novo', 'UBS_CORRIDA')), '\b[0-9a-f]{64}\b')).Value
$job = Start-Job -ArgumentList "$Raiz\testes\ci\sinal_agente.py", "https://$Dom", $tok3, $Fora -ScriptBlock {
    param($py, $url, $tk, $orig); for ($i = 0; $i -lt 10; $i++) { & python $py $url UBS_CORRIDA $tk valido $orig | Out-Null; Start-Sleep -Milliseconds 1100 } }
Start-Sleep 4; Invoke-Ferramenta @('agente', 'revogar', 'UBS_CORRIDA') | Out-Null
[void](Wait-Job $job -Timeout 120); Remove-Job $job -Force; Start-Sleep 3
Confere 'corrida: revogado durante os sinais, o IP nao volta' '404' (Get-Cod $Fora '/')
Confere 'corrida: unidade fora da lista dinamica' 'False' ([bool](Select-String -Path "$L\zonas-dinamicas.conf" -Pattern 'UBS_CORRIDA' -Quiet))
Confere 'corrida: token fora da lista de agentes' 'False' ([bool](Select-String -Path "$L\agentes.conf" -Pattern '^\s*UBS_CORRIDA\s' -Quiet))
foreach ($j in 'agentes-estado.json', 'agentes-maquinas.json') {
    Confere "corrida: $j integro" 'True' $(try { [void]([IO.File]::ReadAllText("$L\$j") | ConvertFrom-Json); $true } catch { $false })
}
Confere 'corrida: nenhum arquivo temporario esquecido' '0' (@(Get-ChildItem $L -Filter '*.tmp.*' -File -ErrorAction SilentlyContinue).Count)
if ($Agente -and (Test-Path $Agente)) {
    $tok2 = ([regex]::Match((Invoke-Ferramenta @('agente', 'novo', 'UBS_WIN')), '\b[0-9a-f]{64}\b')).Value
    # /EXIGIRCONEXAO=1 com servidor inexistente: o teste falha e NADA e instalado
    $p = Start-Process $Agente -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/SERVIDOR=https://nao-existe.invalid', '/UNIDADE=UBS_WIN', "/TOKEN=$tok2", '/INSEGURO=1', '/EXIGIRCONEXAO=1') -PassThru
    [void]$p.WaitForExit(300000)
    Confere 'agente com /EXIGIRCONEXAO=1 e teste reprovado: recusado, nada instalado' 'True False' "$($p.ExitCode -ne 0) $([bool](Get-ScheduledTask -TaskName 'nginx-acesso-restrito-agente' -ErrorAction SilentlyContinue))"
    $p = Start-Process $Agente -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', "/SERVIDOR=https://$Dom", '/UNIDADE=UBS_WIN', "/TOKEN=$tok2", '/INSEGURO=1') -PassThru
    Confere 'instalador do agente termina' 'True' $p.WaitForExit(300000)
    Confere 'agente: tarefa agendada criada' 'True' ([bool](Get-ScheduledTask -TaskName 'nginx-acesso-restrito-agente' -ErrorAction SilentlyContinue))
    $dg = & powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\Program Files\nginx-acesso-restrito-agente\agente-ubs.ps1' -Diagnostico 2>&1 | Out-String
    # Na mesma maquina o agente sai por 127.0.0.1, que o servidor recusa de proposito (uma UBS de
    # verdade nunca vem de la). O sinal completo de um agente real e testado no Linux.
    Confere 'agente: servidor alcancavel em HTTPS' 'True' ($dg -match '\[OK\] servidor alcancavel em HTTPS')
    Confere 'agente: identidade da maquina criada' 'True' ($dg -match '\[OK\] identidade da maquina')
    # botao "Testar" (atalho do menu Iniciar): na mesma maquina o token e recusado (sai por 127.0.0.1),
    # mas os passos de rede, certificado, servidor e relogio precisam passar
    $tt = & powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\Program Files\nginx-acesso-restrito-agente\agente-ubs.ps1' -Testar 2>&1 | Out-String
    Confere 'agente -Testar: endereco, servidor e relogio OK' 'True True True' "$($tt -match '\[OK\]\s+endereco encontrado') $($tt -match '\[OK\]\s+servidor Sentinela respondeu') $($tt -match '\[OK\]\s+relogio certo')"
    Confere 'agente -Testar: atalho no menu Iniciar' 'True' (Test-Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\*\Testar conex*")
    $DA0 = "$env:ProgramData\nginx-acesso-restrito-agente"
    $tokAntes = (Select-String -Path "$DA0\agente.conf" -Pattern '^TOKEN=(.+)$').Matches[0].Groups[1].Value
    # atualizacao silenciosa SEM /TOKEN: mantem o token instalado
    $p = Start-Process $Agente -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES') -PassThru; [void]$p.WaitForExit(300000)
    Confere 'agente atualizado sem /TOKEN: token e unidade mantidos' "0 $tokAntes UBS_WIN" "$($p.ExitCode) $((Select-String -Path "$DA0\agente.conf" -Pattern '^TOKEN=(.+)$').Matches[0].Groups[1].Value) $((Select-String -Path "$DA0\agente.conf" -Pattern '^UNIDADE=(.+)$').Matches[0].Groups[1].Value)"
    # atualizar/reinstalar POR CIMA (a pasta ja tem arquivos): na 1.0.0 o icacls /T deixava os
    # arquivos sem permissao nenhuma, nem o SYSTEM lia o token, e o agente parava sem aviso
    $tok3 = ([regex]::Match((Invoke-Ferramenta @('agente', 'novo', 'UBS_WIN2')), '\b[0-9a-f]{64}\b')).Value
    $p = Start-Process $Agente -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', "/SERVIDOR=https://$Dom", '/UNIDADE=UBS_WIN2', "/TOKEN=$tok3", '/INSEGURO=1') -PassThru
    Confere 'agente reinstalado por cima: instalador termina' 'True' $p.WaitForExit(300000)
    $DA = "$env:ProgramData\nginx-acesso-restrito-agente"
    Confere 'agente reinstalado: configuracao nova gravada' 'True' ([bool](Select-String -Path "$DA\agente.conf" -Pattern '^UNIDADE=UBS_WIN2' -Quiet -ErrorAction SilentlyContinue))
    $sysLe = [bool]((Get-Acl "$DA\agente.conf").Access | Where-Object { try { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-18' } catch { $false } })
    Confere 'agente reinstalado: SYSTEM le o token' 'True' $sysLe
    Confere 'agente reinstalado: tarefa agendada existe' 'True' ([bool](Get-ScheduledTask -TaskName 'nginx-acesso-restrito-agente' -ErrorAction SilentlyContinue))
    $va = Get-VersaoEnv "$DA\versao.env"
    Confere 'agente: versao gravada (reinstalacao por cima)' "$V reinstalacao" "$($va['VERSAO']) $($va['INSTALACAO'])"
    $ka = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{9D0B6A21-4E37-4C8B-A1F5-2B7E6C0D93A4}_is1'
    Set-ItemProperty $ka -Name DisplayVersion -Value '99.0.0'   # como se o agente instalado fosse mais novo
    $argsAg = @('/VERYSILENT', '/SUPPRESSMSGBOXES', "/SERVIDOR=https://$Dom", '/UNIDADE=UBS_WIN2', "/TOKEN=$tok3", '/INSEGURO=1')
    $p = Start-Process $Agente -ArgumentList $argsAg -PassThru; [void]$p.WaitForExit(300000)
    Confere 'agente: downgrade sem permissao recusado' 'True' ($p.ExitCode -ne 0)
    $p = Start-Process $Agente -ArgumentList ($argsAg + @('/PERMITIRDOWNGRADE=1')) -PassThru; [void]$p.WaitForExit(300000)
    $va = Get-VersaoEnv "$DA\versao.env"
    Confere 'agente: downgrade de proposito instala e registra' "0 downgrade 99.0.0" "$($p.ExitCode) $($va['INSTALACAO']) $($va['VERSAO_ANTERIOR'])"
    Invoke-Ferramenta @('agente', 'revogar', 'UBS_WIN2') | Out-Null
}

Secao '8b. Permissoes: segredos fora do alcance de usuarios comuns e do nginx'
function Get-Le([string]$arq, [string]$sid) {   # 'le' se o SID tem leitura permitida no arquivo/pasta
    $le = $false
    foreach ($a in (Get-Acl $arq).Access) {
        try { $s = $a.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { continue }
        if ($s -eq $sid -and $a.AccessControlType -eq 'Allow' -and ($a.FileSystemRights -band [Security.AccessControl.FileSystemRights]::ReadData)) { $le = $true }
    }
    return $(if ($le) { 'le' } else { 'nao' })
}
$USU = 'S-1-5-32-545'; $LSV = 'S-1-5-19'
Confere 'usuarios comuns NAO leem o .env' 'nao' (Get-Le "$N\proxy\.env" $USU)
Confere 'usuarios comuns NAO leem os tokens (agentes.conf)' 'nao' (Get-Le "$L\agentes.conf" $USU)
Confere 'usuarios comuns NAO leem os logs' 'nao' (Get-Le "$N\logs" $USU)
Confere 'nginx (LocalService) NAO le os tokens' 'nao' (Get-Le "$L\agentes.conf" $LSV)
Confere 'nginx (LocalService) NAO le o estado dos agentes' 'nao' (Get-Le "$L\agentes-estado.json" $LSV)
foreach ($f in 'zonas.conf', 'bloqueados.conf', 'zonas-dinamicas.conf') { Confere "nginx (LocalService) le $f" 'le' (Get-Le "$L\$f" $LSV) }
# a lista dinamica apagada e recriada pelo ouvinte continua legivel para o nginx
Remove-Item "$L\zonas-dinamicas.conf" -Force; $tok4 = ([regex]::Match((Invoke-Ferramenta @('agente', 'novo', 'UBS_ACL')), '\b[0-9a-f]{64}\b')).Value
Confere 'lista dinamica recriada: sinal aceito' '200' (Invoke-Sinal2 $tok4 'UBS_ACL'); Start-Sleep 3
Confere 'lista dinamica recriada: nginx le' 'le' (Get-Le "$L\zonas-dinamicas.conf" $LSV)
Confere 'lista dinamica recriada: unidade acessa' '200' (Get-Cod $Fora '/')
Invoke-Ferramenta @('agente', 'revogar', 'UBS_ACL') | Out-Null
Set-EnvVal 'OUVINTE' '0'; Set-EnvVal 'ESUS_ZONAS' ''; Invoke-Reaplicar | Out-Null

Secao '9. Firewall restrito'
# a trava do firewall restrito recusa aplicar se uma sessao remota aberta agora ficaria de fora;
# como um administrador faria, os IPs dessas sessoes entram nos IPs da TI
$sessoes = @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue | Where-Object { $_.LocalPort -in 3389, 5985, 5986, 22 -and $_.RemoteAddress -notmatch '^(127\.|::1$)' } | ForEach-Object { $_.RemoteAddress -replace '^::ffff:', '' } | Sort-Object -Unique)
Set-EnvVal 'FIREWALL_RESTRITO' '1'; Set-EnvVal 'IPS_GESTAO' ((@('10.10.10.10') + $sessoes) -join ','); Invoke-Reaplicar | Out-Null
Confere 'regras de bloqueio criadas (TCP e UDP)' '2' (@(Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: redes nao confiaveis*' -ErrorAction SilentlyContinue).Count)
$t = & powershell -NoProfile -ExecutionPolicy Bypass -File "$N\redes-confiaveis.ps1" testar 10.10.10.10 | Out-String
Confere 'IP de gestao e confiavel' 'True' ($t -match 'e CONFIAVEL')

Secao '9b. Proxy fechada no firewall (FIREWALL_PROXY_RESTRITA=1)'
Set-EnvVal 'OUVINTE' '1'; Set-EnvVal 'ESUS_ZONAS' 'TODAS'; Set-EnvVal 'FIREWALL_PROXY_RESTRITA' '1'; Set-EnvVal 'PORTA_AGENTES' '8443'
$r = Invoke-Reaplicar; Confere 'reaplicar com a proxy fechada no firewall' 'True' ($r -in 0, 2)
if ($r -notin 0, 2) { Write-Anotacao 'error' 'proxy fechada: configurar.log' ((Get-Content (Join-Path $Trab 'configurar.log') -Tail 25 -ErrorAction SilentlyContinue) -join "`n") }
$rp = Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: redes nao confiaveis (proxy)' -ErrorAction SilentlyContinue
Confere 'regra de bloqueio da proxy criada' 'True' ([bool]$rp)
Confere 'regra da proxy bloqueia a 443' 'True' ($rp -and ((@($rp | Get-NetFirewallPortFilter).LocalPort) -contains '443'))
$lib = Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: libera HTTP/HTTPS' -ErrorAction SilentlyContinue | Get-NetFirewallPortFilter
Confere 'porta dos agentes liberada para o nginx' 'True' ((@($lib.LocalPort)) -contains '8443')
$c8443 = & curl.exe -sk -m 10 -o $Corpo -w '%{http_code}' --interface $Fora --resolve "${Dom}:8443:127.0.0.1" "https://${Dom}:8443/__ar/ip" 2>$null
Confere 'porta dos agentes: /__ar/ip responde' '200' $c8443
$c8443 = & curl.exe -sk -m 10 -o NUL -w '%{http_code}' --interface $Fora --resolve "${Dom}:8443:127.0.0.1" "https://${Dom}:8443/" 2>$null
Confere 'porta dos agentes: e-SUS NAO e servido' '000' $(if ($c8443) { $c8443 } else { '000' })
$t = & powershell -NoProfile -ExecutionPolicy Bypass -File "$N\redes-confiaveis.ps1" testar 8.8.8.8 | Out-String
Confere 'testar: IP qualquer nao chega a proxy' 'True' ($t -match 'nao chega a proxy')
$saida = Invoke-Ferramenta @('agente', 'novo', 'UBS_FW')
Confere 'agente novo ja mostra o endereco com a porta' 'True' ($saida -match [regex]::Escape("https://${Dom}:8443"))
Invoke-Ferramenta @('agente', 'revogar', 'UBS_FW') | Out-Null
# trocar a porta dos agentes (ex.: 8443 ocupada): tudo acompanha a porta nova
Set-EnvVal 'PORTA_AGENTES' '9443'; $r = Invoke-Reaplicar; Confere 'porta dos agentes trocada para 9443: reaplicar' 'True' ($r -in 0, 2)
$lib = Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: libera HTTP/HTTPS' -ErrorAction SilentlyContinue | Get-NetFirewallPortFilter
Confere 'firewall libera a 9443 e nao mais a 8443' 'True False' "$((@($lib.LocalPort)) -contains '9443') $((@($lib.LocalPort)) -contains '8443')"
Confere 'porta nova: /__ar/ip responde' '200' (& curl.exe -sk -m 10 -o NUL -w '%{http_code}' --interface $Fora --resolve "${Dom}:9443:127.0.0.1" "https://${Dom}:9443/__ar/ip" 2>$null)
Confere 'porta antiga (8443) nao responde mais' '000' ((& curl.exe -sk -m 8 -o NUL -w '%{http_code}' --interface $Fora --resolve "${Dom}:8443:127.0.0.1" "https://${Dom}:8443/__ar/ip" 2>$null) -replace '^$', '000')
$saida = Invoke-Ferramenta @('agente', 'novo', 'UBS_FW2')
Confere 'agente novo mostra o endereco com a porta nova' 'True' ($saida -match [regex]::Escape("https://${Dom}:9443"))
Invoke-Ferramenta @('agente', 'revogar', 'UBS_FW2') | Out-Null
Set-EnvVal 'PORTA_AGENTES' '8443'
Set-EnvVal 'FIREWALL_PROXY_RESTRITA' '0'; Set-EnvVal 'OUVINTE' '0'; Set-EnvVal 'ESUS_ZONAS' ''

& powershell -NoProfile -ExecutionPolicy Bypass -File "$N\redes-confiaveis.ps1" abrir *> $null
Confere 'emergencia (abrir) remove as regras' '0' (@(Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: redes nao confiaveis*' -ErrorAction SilentlyContinue).Count)
Set-EnvVal 'FIREWALL_RESTRITO' '0'; Invoke-Reaplicar | Out-Null

Secao '9c. Clientes isolados e porta externa por sistema'
Set-EnvVal 'CLIENTES' 'MUNA'; Set-EnvVal 'MUNA_IPS_LIBERADOS' '127.0.0.9'; Set-EnvVal 'ESUS_CLIENTE' 'MUNA'; Set-EnvVal 'ESUS_ZONAS' 'TODAS'
$r = Invoke-Reaplicar; Confere 'reaplicar com um cliente' 'True' ($r -in 0, 2)
if ($r -notin 0, 2) { Write-Anotacao 'error' 'cliente: configurar.log' ((Get-Content (Join-Path $Trab 'configurar.log') -Tail 25 -ErrorAction SilentlyContinue) -join "`n") }
Confere 'rede interna do cliente: /reset liberado' '200' (Get-Cod '127.0.0.9' '/reset')
$s = Invoke-Ferramenta @('bloquear', '127.0.0.9', 'teste')
Confere 'bloquear a rede interna de um cliente pede confirmacao' 'True False' "$($s -match 'rede interna do cliente MUNA') $([bool](Select-String -Path "$L\bloqueados.conf" -Pattern '^127\.0\.0\.9 ' -Quiet))"
Confere 'fora do cliente: sistema bloqueado' '404' (Get-Cod '127.0.0.10' '/')
Invoke-Ferramenta @('liberar', '127.0.0.10', 'UBS_A', 'zona do cliente', '--cliente', 'MUNA') | Out-Null; Start-Sleep 2
Confere 'liberar --cliente grava a zona MUNA__UBS_A' 'True' ([bool](Select-String -Path "$L\zonas.conf" -Pattern '^127\.0\.0\.10\s+MUNA__UBS_A;' -Quiet))
Confere 'zona do cliente entra' '200' (Get-Cod '127.0.0.10' '/')
Invoke-Ferramenta @('bloquear', '127.0.0.10', 'teste', '--cliente', 'MUNA', '--confirmar') | Out-Null; Start-Sleep 2
Confere 'bloquear --cliente vai para a lista do cliente' 'True False' "$([bool](Select-String -Path "$L\bloqueados-MUNA.conf" -Pattern '^127\.0\.0\.10 ' -Quiet)) $([bool](Select-String -Path "$L\bloqueados.conf" -Pattern '^127\.0\.0\.10 ' -Quiet))"
Confere 'lista de bloqueio do cliente vale' '404' (Get-Cod '127.0.0.10' '/')
Confere 'bloqueios mostra a lista do cliente' 'True' ((Invoke-Ferramenta @('bloqueios')) -match 'SO NO CLIENTE MUNA')
Confere 'consultar mostra o bloqueio do cliente' 'True' ((Invoke-Ferramenta @('consultar', '127.0.0.10')) -match 'SIM no cliente MUNA')
Invoke-Ferramenta @('desbloquear', '127.0.0.10', '--cliente', 'MUNA') | Out-Null; Start-Sleep 2
Confere 'desbloquear --cliente: entra de novo' '200' (Get-Cod '127.0.0.10' '/')
$s = Invoke-Ferramenta @('liberar', '127.0.0.13', 'X', '--cliente', 'NADA'); Confere 'cliente inexistente recusado' '1 True' "$LASTEXITCODE $($s -match 'nao existe')"
Invoke-Ferramenta @('remover', '127.0.0.10') | Out-Null
Set-EnvVal 'ESUS_PORTA' '9443'; $r = Invoke-Reaplicar; Confere 'reaplicar com ESUS_PORTA=9443' 'True' ($r -in 0, 2)
Confere 'sistema responde na 9443' '200' (& curl.exe -sk -m 15 -o NUL -w '%{http_code}' --resolve "${Dom}:9443:127.0.0.1" "https://${Dom}:9443/" 2>$null)
$lib = Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: libera HTTP/HTTPS' -ErrorAction SilentlyContinue | Get-NetFirewallPortFilter
Confere 'firewall libera a 9443 para o nginx' 'True' ((@($lib.LocalPort)) -contains '9443')
Set-EnvVal 'ESUS_PORTA' '443'; Set-EnvVal 'ESUS_CLIENTE' ''; Set-EnvVal 'CLIENTES' ''; Set-EnvVal 'ESUS_ZONAS' ''
$r = Invoke-Reaplicar; Confere 'volta sem cliente e na 443' 'True' ($r -in 0, 2)
Confere 'sistema de volta na 443' '200' (Get-Cod '127.0.0.1' '/')

Secao '9d. Configuracao pelo painel (painel.env por cima do .env)'
function New-Proposta([hashtable]$troca) {   # configuracao atual com essas chaves trocadas
    $cfg = [ordered]@{}
    foreach ($l in ((Invoke-Ferramenta @('config', 'mostrar')) -split "`r?`n")) { if ($l -match '^([A-Z_][A-Z0-9_]*)=(.*)$') { $cfg[$Matches[1]] = $Matches[2].TrimEnd() } }
    foreach ($k in $troca.Keys) { $cfg[$k] = $troca[$k] }
    $arq = Join-Path $Trab 'proposta.env'
    [IO.File]::WriteAllText($arq, ((@($cfg.Keys | ForEach-Object { "$_=$($cfg[$_])" }) -join "`n") + "`n"), $utf8)
    return $arq
}
function Get-Cod9443 { $c = & curl.exe -sk -m 15 -o NUL -w '%{http_code}' --resolve "${Dom}:9443:127.0.0.1" "https://${Dom}:9443/" 2>$null; if (-not $c) { '000' } else { $c } }
$PEND = "$N\proxy\painel-pendente.env"
$m = Invoke-Ferramenta @('config', 'mostrar')
Confere 'config mostrar traz a configuracao atual' 'True False' "$($m -match "(?m)^ESUS_DOMINIO=$([regex]::Escape($Dom))\s*$") $($m -match '(?m)^INSPECAO_PORTA=')"
$s = Invoke-Ferramenta @('config', 'aplicar', (New-Proposta @{ ESUS_PORTA = '9443' })); $r = $LASTEXITCODE
Confere 'aplicar pelo painel: ESUS_PORTA=9443' '0' "$r"
if ($r -ne 0) { Write-Anotacao 'error' 'config aplicar' ($s + ((Get-Content "$N\logs\instalacao.log" -Tail 20 -ErrorAction SilentlyContinue) -join "`n")) }
Confere 'sistema na 9443 (configurado pelo painel)' '200' (Get-Cod9443)
$s = Invoke-Ferramenta @('config', 'aplicar', (New-Proposta @{ ESUS_PORTA = '80' })); $r = $LASTEXITCODE
Confere 'configuracao invalida recusada, nada muda' '1 True 200' "$r $($s -match 'nao passou na validacao') $(Get-Cod9443)"
[IO.File]::WriteAllText((Join-Path $Trab 'proibida.env'), "INSPECAO_PORTA=1`n", $utf8)
$s = Invoke-Ferramenta @('config', 'aplicar', (Join-Path $Trab 'proibida.env')); $r = $LASTEXITCODE
Confere 'chave que fica so no .env e recusada' '1 True' "$r $($s -match 'fica no .env')"
$r = Invoke-Reaplicar; Confere 'reaplicar (Alterar configuracao) mantem o painel.env' 'True 200' "$($r -in 0, 2) $(Get-Cod9443)"
$s = Invoke-Ferramenta @('config', 'aplicar', (New-Proposta @{ ESUS_PORTA = '443' }), '--confirmar-em', '20')
$id = [regex]::Match($s, 'PENDENTE (\d{14}) ').Groups[1].Value
Confere 'aplicar com confirmacao fica pendente' 'True' ([bool]$id -and (Test-Path $PEND))
Confere 'pendente: a mudanca ja vale (443)' '200' (Get-Cod '127.0.0.1' '/')
for ($i = 0; $i -lt 240 -and (Test-Path $PEND); $i++) { Start-Sleep 1 }
Confere 'sem confirmar: voltou sozinho para a 9443' 'False 200' "$(Test-Path $PEND) $(Get-Cod9443)"
$s = Invoke-Ferramenta @('config', 'aplicar', (New-Proposta @{ ESUS_PORTA = '443' }), '--confirmar-em', '600')
$id = [regex]::Match($s, 'PENDENTE (\d{14}) ').Groups[1].Value
Invoke-Ferramenta @('config', 'confirmar', $id) | Out-Null; $r = $LASTEXITCODE
Confere 'confirmar mantem a mudanca' '0 False' "$r $(Test-Path $PEND)"
Confere 'confirmado: sistema na 443' '200' (Get-Cod '127.0.0.1' '/')
Confere 'tarefa de reversao removida' '0' (@(Get-ScheduledTask -TaskName "SentinelaConfigReverter-$id" -ErrorAction SilentlyContinue).Count)
Remove-Item "$N\proxy\painel.env" -Force -ErrorAction SilentlyContinue
$r = Invoke-Reaplicar; Confere 'sem o painel.env: volta so ao .env' 'True' ($r -in 0, 2)

Secao '9e. Bloqueio por pais (GEOBLOQUEIO)'
# lista de teste no formato dos registros regionais: 127.0.0.20-23 = Brasil, 127.0.0.24-31 = Argentina
$geoD = Join-Path $Trab 'geo-fonte'; New-Item -ItemType Directory -Force $geoD | Out-Null
[IO.File]::WriteAllText((Join-Path $geoD 'lacnic'), "lacnic|BR|ipv4|127.0.0.20|4|20200101|allocated|1`nlacnic|AR|ipv4|127.0.0.24|8|20200101|allocated|1`n", $utf8)
$env:GEO_FONTE = $geoD
# as secoes anteriores ja baixaram a lista real (mesmo pais): apaga para a 1a carga vir da lista de teste
Remove-Item "$L\paises.db", "$L\paises-permitidos.conf" -Force -ErrorAction SilentlyContinue
Set-EnvVal 'GEOBLOQUEIO' '1'; Set-EnvVal 'GEO_PAISES' 'BR'; $r = Invoke-Reaplicar; Confere 'reaplicar com bloqueio por pais' 'True' ($r -in 0, 2)
$permGeo = "$L\paises-permitidos.conf"
for ($i = 0; $i -lt 120 -and -not (Select-String -Path $permGeo -Pattern '^127\.0\.0\.20/30 1;' -Quiet -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
Confere 'lista dos paises permitidos gerada (1a carga)' 'True' ([bool](Select-String -Path $permGeo -Pattern '^127\.0\.0\.20/30 1;' -Quiet -ErrorAction SilentlyContinue))
Confere 'tabela de paises para o painel' 'True' ([bool](Select-String -Path "$L\paises.db" -Pattern ' AR$' -Quiet -ErrorAction SilentlyContinue))
Confere 'atualizacao diaria agendada' 'True' ([bool](Get-ScheduledTask -TaskName 'nginx-acesso-restrito-geo' -ErrorAction SilentlyContinue))
Start-Sleep 3
Confere 'pais permitido (BR) acessa' '200' (Get-Cod '127.0.0.21' '/')
Confere 'outro pais: bloqueado, pagina generica' '404 sim' "$(Get-Cod '127.0.0.25' '/') $(Test-Generica)"
Confere 'rede interna passa' '200' (Get-Cod '127.0.0.1' '/')
Invoke-Ferramenta @('liberar', '127.0.0.25', 'PARCEIRO', 'excecao de fora do pais') | Out-Null; Start-Sleep 2
Confere 'excecao (zona) passa mesmo de outro pais' '200' (Get-Cod '127.0.0.25' '/')
Invoke-Ferramenta @('remover', '127.0.0.25') | Out-Null
Set-EnvVal 'GEOBLOQUEIO' '0'; $r = Invoke-Reaplicar; Confere 'desligar o bloqueio por pais' 'True' ($r -in 0, 2)
Confere 'desligado: outro pais acessa' '200' (Get-Cod '127.0.0.25' '/')
Remove-Item Env:\GEO_FONTE

Secao '9f. Painel administrativo (PAINEL=1): servico, Python embutido e nginx na frente'
$PD = 'painel.teste.local'
function Get-CodPainel([string]$origem, [string]$caminho) {
    $c = & curl.exe -sk -m 15 -o $Corpo -w '%{http_code}' --interface $origem --resolve "${PD}:443:127.0.0.1" "https://$PD$caminho" 2>$null
    if (-not $c) { '000' } else { $c }
}
Confere 'Python embutido instalado' 'True' (Test-Path "$N\python\python.exe")
Set-EnvVal 'PAINEL' '1'; Set-EnvVal 'PAINEL_DOMINIO' $PD; Set-EnvVal 'PAINEL_EXTERNO' '0'
$r = Invoke-Reaplicar; Confere 'reaplicar com o painel' 'True' ($r -in 0, 2)
if ($r -notin 0, 2) { Write-Anotacao 'error' 'painel: configurar.log' ((Get-Content (Join-Path $Trab 'configurar.log') -Tail 25 -ErrorAction SilentlyContinue) -join "`n") }
for ($i = 0; $i -lt 30; $i++) { try { if ((Invoke-WebRequest -UseBasicParsing 'http://127.0.0.1:18091/login' -TimeoutSec 3).StatusCode -eq 200) { break } } catch { }; Start-Sleep 1 }
$sp = Get-Service 'nginx-acesso-restrito-painel' -ErrorAction SilentlyContinue
Confere 'servico do painel em execucao' 'Running' "$($sp.Status)"
if ("$($sp.Status)" -ne 'Running') { Write-Anotacao 'error' 'painel: logs\painel.log' ((Get-Content "$N\logs\painel.log" -Tail 20 -ErrorAction SilentlyContinue) -join "`n") }
# configuracao inicial pelo navegador: chave de instalacao de uso unico, tela /setup pela rede interna (:8090)
$arqSetup = Join-Path $Trab 'painel-setup.txt'
$o = Invoke-Ferramenta @('painel', 'setup', '--arquivo', $arqSetup)
$chave = ''; if (Test-Path $arqSetup) { $chave = ((Get-Content $arqSetup -Raw) -replace '^CHAVE=', '').Trim(); Remove-Item $arqSetup -Force }
Confere 'chave de instalacao gerada (painel setup)' 'True' ($chave -cmatch '^([A-Za-z0-9]{5}-){4}[A-Za-z0-9]{5}$')
if (-not $chave) { Write-Anotacao 'error' 'painel: setup' "$o" }
$J2 = Join-Path $Trab 'setup.cookies'; Remove-Item $J2 -ErrorAction SilentlyContinue
$c = & curl.exe -s -m 30 -c $J2 -b $J2 --interface 127.0.0.1 -o NUL -w '%{http_code} %{redirect_url}' 'http://127.0.0.1:8090/login' 2>$null
Confere 'painel sem administrador: o login leva ao setup' '303 http://127.0.0.1:8090/setup' "$c"
$h = (& curl.exe -s -m 30 -c $J2 -b $J2 --interface 127.0.0.1 'http://127.0.0.1:8090/setup' 2>$null) -join "`n"
$pre = ''; if ($h -match 'name="pre" value="([0-9a-f]+)"') { $pre = $Matches[1] }
$c = & curl.exe -s -m 30 -c $J2 -b $J2 --interface 127.0.0.1 -o NUL -w '%{http_code}' -H 'Origin: http://127.0.0.1:8090' `
    --data-urlencode "pre=$pre" --data-urlencode 'chave=AAAAA-BBBBB-CCCCC-DDDDD-EEEEE' --data-urlencode 'login=admin' `
    --data-urlencode 'senha=cavalo-bateria-grampo-9' --data-urlencode 'senha2=cavalo-bateria-grampo-9' 'http://127.0.0.1:8090/setup' 2>$null
Confere 'setup com a chave errada: recusado' '403' "$c"
# a tela devolvida ja traz um token "pre" novo (como o navegador faria, usa o formulario novo)
$h = (& curl.exe -s -m 30 -c $J2 -b $J2 --interface 127.0.0.1 'http://127.0.0.1:8090/setup' 2>$null) -join "`n"
$pre = ''; if ($h -match 'name="pre" value="([0-9a-f]+)"') { $pre = $Matches[1] }
$c = & curl.exe -s -m 30 -c $J2 -b $J2 --interface 127.0.0.1 -o NUL -w '%{http_code} %{redirect_url}' -H 'Origin: http://127.0.0.1:8090' `
    --data-urlencode "pre=$pre" --data-urlencode "chave=$chave" --data-urlencode 'login=admin' `
    --data-urlencode 'senha=cavalo-bateria-grampo-9' --data-urlencode 'senha2=cavalo-bateria-grampo-9' 'http://127.0.0.1:8090/setup' 2>$null
Confere 'criar o administrador pela tela de setup (e ja entrar)' '303 http://127.0.0.1:8090/' "$c"
$c = & curl.exe -s -m 30 -c $J2 -b $J2 --interface 127.0.0.1 -o NUL -w '%{http_code}' 'http://127.0.0.1:8090/' 2>$null
Confere 'entrou no painel depois do setup' '200' "$c"
$c = & curl.exe -s -m 30 -b $J2 --interface 127.0.0.1 -o NUL -w '%{http_code}' 'http://127.0.0.1:8090/setup' 2>$null
Confere 'depois de usada, a tela de setup nao existe' '404' "$c"
$noLog = $false; if ($chave) { $noLog = [bool](Get-ChildItem "$N\logs" -File -ErrorAction SilentlyContinue | Select-String -SimpleMatch $chave -List) }
Confere 'a chave nao aparece em nenhum log' 'False' "$noLog"
Confere 'setup recusado com administrador ja criado' 'True' ((Invoke-Ferramenta @('painel', 'setup')) -match 'administrador')
Confere 'painel pelo dominio, da rede interna' '200' (Get-CodPainel '127.0.0.1' '/login')
Confere 'de fora com PAINEL_EXTERNO=0: pagina generica' '404 sim' "$(Get-CodPainel $Fora '/login') $(Test-Generica)"
$c = & curl.exe -s -m 5 -o NUL -w '%{http_code}' -H 'X-Real-IP: 8.8.8.8' -H 'X-AR-Interna: 1' 'http://127.0.0.1:18091/login' 2>$null
Confere 'cabecalho de proxy forjado direto no painel: recusado' '403' "$c"
Confere 'saude confere o painel' 'True' ((Invoke-Ferramenta @('saude')) -match '\[OK\] painel administrativo em execucao')
# rede interna por HTTP (sem certificado): abre da rede interna, fecha a conexao para quem esta de fora
$c = & curl.exe -s -m 10 -o NUL -w '%{http_code}' --interface 127.0.0.1 'http://127.0.0.1:8090/login' 2>$null; if (-not $c) { $c = '000' }
Confere 'painel pela rede interna (HTTP :8090)' '200' "$c"
$c = & curl.exe -s -m 10 -o NUL -w '%{http_code}' --interface $Fora 'http://127.0.0.1:8090/login' 2>$null; if (-not $c) { $c = '000' }
Confere 'porta 8090 de fora: conexao fechada' '000' "$c"
Confere 'senha provisoria gerada (redefinir-senha --gerar)' 'True' ((Invoke-Ferramenta @('painel', 'redefinir-senha', '--gerar')) -match 'SENHA PROVIS')
Confere 'acesso-restrito painel mostrar' 'True' ((Invoke-Ferramenta @('painel', 'mostrar')) -match 'Login:\s+admin')
Set-EnvVal 'PAINEL' '0'; $r = Invoke-Reaplicar; Confere 'desligar o painel (PAINEL=0)' 'True' ($r -in 0, 2)
Confere 'servico do painel removido' 'False' ([bool](Get-Service 'nginx-acesso-restrito-painel' -ErrorAction SilentlyContinue))
Set-EnvVal 'PAINEL_DOMINIO' ''

Secao '10. Assinatura do nginx sem gpg'
if ($CacheNginx -and (Test-Path "$CacheNginx.asc")) {
    . "$N\assinatura-pgp.ps1"
    $chaves = @(Get-ChildItem "$N\chaves-nginx\*.key" | ForEach-Object FullName)
    Confere 'nginx original: assinatura valida' 'True' (Test-ArAssinatura $CacheNginx "$CacheNginx.asc" $chaves).Ok
    $adult = Join-Path $Trab 'adulterado.zip'; Copy-Item $CacheNginx $adult -Force
    $fs = [IO.File]::Open($adult, 'Open', 'ReadWrite'); $fs.Position = 1000; $fs.WriteByte(88); $fs.Close()
    Confere 'nginx com 1 byte alterado: recusado' 'False' (Test-ArAssinatura $adult "$CacheNginx.asc" $chaves).Ok
}

Secao '10b. Atualizacao do nginx com o servico no ar (troca e volta do executavel)'
$s = & powershell -NoProfile -ExecutionPolicy Bypass -File "$N\atualizar-nginx.ps1" -Pasta $N -Servico nginx-acesso-restrito -VersaoAtual 1.30.0 2>&1 | Out-String; $r = $LASTEXITCODE
Confere 'atualizar-nginx: termina sem erro' '0' $r
if ($r -ne 0) { Write-Host $s; Write-Anotacao 'error' 'atualizar-nginx' $s }
Confere 'atualizar-nginx: executavel anterior guardado' 'True' (Test-Path "$N\nginx.exe.anterior-1.30.0")
Confere 'atualizar-nginx: servico no ar depois da troca' 'Running' (Get-Service nginx-acesso-restrito).Status
Confere 'atualizar-nginx: protecao segue ativa' '404' (Get-Cod $Fora '/reset')
Confere 'atualizar-nginx: pasta temporaria apagada' '0' (@(Get-ChildItem $env:TEMP -Directory -Filter 'nginx-atualizar-*' -ErrorAction SilentlyContinue).Count)

Secao '10c. Backups: sistemas (original e guardados), o Sentinela e o pacote de migracao'
$BKR = Join-Path $env:ProgramData 'nginx-acesso-restrito-ip'
$s = Invoke-Ferramenta @('backups', 'listar'); Confere 'listar backups' 'True' ($LASTEXITCODE -eq 0)
$s = Invoke-Ferramenta @('backups', 'guardar', 'sentinela')
Confere 'guardar o backup do Sentinela' 'True' ($s -match 'OK: configuracao do Sentinela guardada')
if ($s -notmatch 'OK:') { Write-Host $s; Write-Anotacao 'error' 'backups guardar' $s }
Confere 'backup do Sentinela listado (com o .env)' 'True' (((Invoke-Ferramenta @('backups', 'listar')) -match '"tipo": "sentinela".*"motivo": "manual"') -and [bool](Get-ChildItem "$BKR\sentinela\*-manual\sentinela.env" -ErrorAction SilentlyContinue))
Confere 'tokens dos agentes no backup (se houver), estado do momento nao' "$(Test-Path "$L\agentes.conf") False" "$([bool](Get-ChildItem "$BKR\sentinela\*-manual\listas\agentes.conf" -ErrorAction SilentlyContinue)) $([bool](Get-ChildItem "$BKR\sentinela\*-manual\listas\agentes-estado.json" -ErrorAction SilentlyContinue))"
$sen = Join-Path $Trab 'senha.txt'; $senE = Join-Path $Trab 'senha-errada.txt'; $pac = Join-Path $Trab 'migracao.slmig'
[IO.File]::WriteAllText($sen, 'senha-do-pacote-ci'); [IO.File]::WriteAllText($senE, 'senha-errada-do-ci')
$envAntes = (Get-FileHash "$N\proxy\.env").Hash
$s = Invoke-Ferramenta @('backups', 'exportar', $sen, $pac)
Confere 'exportar o pacote de migracao' 'True' (($s -match 'OK: pacote de migracao criado') -and (Test-Path $pac) -and ([IO.File]::ReadAllText($pac).StartsWith('SENTINELA-MIGRACAO')))
if ($s -notmatch 'OK:') { Write-Host $s; Write-Anotacao 'error' 'backups exportar' $s }
Confere 'pacote cifrado (o .env nao aparece em texto)' 'False' ([IO.File]::ReadAllText($pac) -match 'IPS_LIBERADOS')
$s = Invoke-Ferramenta @('backups', 'importar', $senE, $pac)
Confere 'importar com a senha errada e recusado' 'True' ($s -match 'senha errada')
Add-Content "$N\proxy\.env" 'IPS_LIBERADOS=203.0.113.99'   # muda algo: a importacao tem de desfazer
$s = Invoke-Ferramenta @('backups', 'importar', $sen, $pac)
Confere 'importar o pacote: restauracao iniciada' 'True' ($s -match 'restauracao do Sentinela iniciada')
$rt = "$BKR\sentinela\restauracao.txt"
for ($i = 0; $i -lt 120; $i++) { if ((Test-Path $rt) -and ([IO.File]::ReadAllText($rt) -notmatch 'estado=andamento')) { break }; Start-Sleep 5 }
$est = $(if (Test-Path $rt) { ([regex]::Match([IO.File]::ReadAllText($rt), 'estado=(\w+)')).Groups[1].Value } else { '' })
Confere 'restauracao do Sentinela concluida' 'ok' $est
if ($est -ne 'ok') { $t = $(if (Test-Path $rt) { [IO.File]::ReadAllText($rt) } else { 'sem restauracao.txt' }); Write-Host $t; Write-Anotacao 'error' 'restauracao' $t }
Confere 'o .env voltou ao do pacote' $envAntes (Get-FileHash "$N\proxy\.env").Hash
Confere 'backup importado listado (veio do servidor ...)' 'True' ((Invoke-Ferramenta @('backups', 'listar')) -match '"motivo": "importado do servidor')
Confere 'estado de antes da restauracao guardado' 'True' ([bool](Get-ChildItem "$BKR\sentinela\*-antes-de-restaurar" -Directory -ErrorAction SilentlyContinue))
Confere 'servico no ar depois de restaurar' 'Running' (Get-Service nginx-acesso-restrito).Status
Confere 'sistema no ar depois de restaurar' '200' (Get-Cod '127.0.0.1' '/')
$s = Invoke-Ferramenta @('backups', 'restaurar', 'sentinela', '..\..\Windows'); Confere 'restaurar backup com nome invalido e recusado' 'True' ($s -match 'nome de backup invalido')

Secao '11. Desinstalar (com backup) e restaurar'
# o e-SUS guarda o keystore (certmgr-config\container.p12) no ProgramData: nao pode ir para a area de trabalho
$pd = "$env:ProgramData\nginx-acesso-restrito-ip"
New-Item -ItemType Directory -Force "$pd\certmgr-config" | Out-Null
Set-Content "$pd\certmgr-config\container.p12" 'segredo de teste'; Set-Content "$pd\teste-ci.pfx" 'segredo de teste'
$envAntes = (Get-FileHash "$N\proxy\.env").Hash
$p = Start-Process "$N\nginx-acesso-restrito-desinstalar.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES') -PassThru; [void]$p.WaitForExit(300000); Start-Sleep 10
Confere 'servico removido' 'False' ([bool](Get-Service nginx-acesso-restrito -ErrorAction SilentlyContinue))
Confere 'pasta do programa removida' 'False' (Test-Path "$N\nginx.exe")
Confere 'desinstalar: regra de bloqueio direto removida' '0' (@(Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: bloqueia acesso direto*' -ErrorAction SilentlyContinue).Count)
Confere 'backup da desinstalacao no ProgramData' 'True' ((@(Get-ChildItem "$env:ProgramData\nginx-acesso-restrito-ip" -Directory -Filter 'backup-desinstalacao-*' -ErrorAction SilentlyContinue).Count) -gt 0)
Confere 'atalhos do menu Iniciar removidos' 'False' (Test-Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Sentinela Lite")
$bkD = @(Get-ChildItem $pd -Directory -Filter 'backup-desinstalacao-*' | Sort-Object Name)[-1].FullName
Confere 'contas do painel levadas para o backup (a maquina fica limpa)' 'False True' "$(Test-Path "$pd\painel") $(Test-Path "$bkD\painel-dados\painel.db")"
# segunda copia: C:\sentinela-lite-backup, so de Administradores (com o restaurador, que funciona sem a proxy)
$copia = Join-Path ($env:SystemDrive + '\') 'sentinela-lite-backup'
Confere 'segunda copia tem a desinstalacao e o restaurador' 'True True' "$(Test-Path (Join-Path $copia (Split-Path $bkD -Leaf))) $(Test-Path "$copia\restaurar-backup.exe")"
$aclC = Get-Acl $copia
$sids = @($aclC.Access | ForEach-Object { try { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { "$($_.IdentityReference)" } } | Sort-Object -Unique)
Confere 'segunda copia: so SYSTEM e Administradores (dono Administradores)' 'S-1-5-18 S-1-5-32-544 S-1-5-32-544' "$($sids -join ' ') $($aclC.GetOwner([Security.Principal.SecurityIdentifier]).Value)"
Confere 'segunda copia: usuario comum nao le' 'False' ([bool](& icacls $copia | Select-String -Pattern 'Users|Usu|Everyone|Todos|Authenticated|Autenticados' -Quiet))
$p = Start-Process "$copia\restaurar-backup.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/BACKUP=ultimo') -PassThru; [void]$p.WaitForExit(120000)
Confere 'restaurar backup do Sentinela sem a proxy: recusado (instale antes)' 'True' ($p.ExitCode -ne 0)
# como o desinstalador da 1.2.0 deixava: contas do painel no ProgramData. O instalador novo tem de tira-las do caminho
Move-Item "$bkD\painel-dados" "$pd\painel"
$p = Start-Process $Instalador -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') -PassThru; [void]$p.WaitForExit(900000)
Confere 'reinstalar depois de desinstalar: sem erro' '0' $p.ExitCode
$envN = Get-Content "$N\proxy\.env" -ErrorAction SilentlyContinue
Confere 'reinstalar: comeca do zero (painel ligado, nenhum sistema)' 'True' (($envN -contains 'PAINEL=1') -and ($envN -contains 'ESUS_ATIVO=0'))
Confere 'reinstalar: contas antigas do painel guardadas no backup, nao apagadas' 'True' (Test-Path "$bkD\painel-dados\painel.db")
$arqSetup = Join-Path $Trab 'painel-setup-reinstalacao.txt'
[void](Invoke-Ferramenta @('painel', 'setup', '--arquivo', $arqSetup))
Confere 'reinstalar: configuracao inicial com chave de instalacao nova' 'True' ((Test-Path $arqSetup) -and ((Get-Content $arqSetup -Raw) -match 'CHAVE=\w'))
Remove-Item $arqSetup -Force -ErrorAction SilentlyContinue
$ve = Get-VersaoEnv "$N\versao.env"
Confere 'reinstalar depois de desinstalar: versao anterior vem do historico' "reinstalacao $V" "$($ve['INSTALACAO']) $($ve['VERSAO_ANTERIOR'])"
Confere 'restaurador instalado (menu Iniciar)' 'True True' "$(Test-Path "$N\nginx-acesso-restrito-restaurar.exe") $(Test-Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Sentinela Lite\Restaurar backup.lnk")"
$p = Start-Process "$N\nginx-acesso-restrito-restaurar.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/BACKUP=nao-existe') -PassThru; [void]$p.WaitForExit(120000)
Confere 'restaurador: backup inexistente e recusado' 'True' ($p.ExitCode -ne 0)
$p = Start-Process "$N\nginx-acesso-restrito-restaurar.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/BACKUP=ultimo') -PassThru; [void]$p.WaitForExit(900000)
Confere 'restaurador: sem erro' '0' $p.ExitCode
if ($p.ExitCode -ne 0) { Write-Anotacao 'error' 'restaurador' ((@(Get-Content "$pd\sentinela\restauracao.txt" -ErrorAction SilentlyContinue) + @(Get-Content "$N\logs\instalacao.log" -Tail 25 -ErrorAction SilentlyContinue)) -join "`n") }
Confere 'configuracao restaurada identica' $envAntes (Get-FileHash "$N\proxy\.env" -ErrorAction SilentlyContinue).Hash
Confere 'protecao de volta: /reset bloqueado de fora' '404' (Get-Cod $Fora '/reset')
Confere 'estado de antes da restauracao guardado (da para desfazer)' 'True' ([bool](Get-ChildItem "$pd\sentinela\*-antes-de-restaurar" -Directory -ErrorAction SilentlyContinue))
for ($i = 0; $i -lt 30 -and (Test-Path "$pd\painel\restaurar"); $i++) { Start-Sleep 2 }   # o painel troca o banco ao reiniciar
[void](Invoke-Ferramenta @('painel', 'setup', '--arquivo', $arqSetup))   # com administrador, o setup e recusado (sem chave)
Confere 'contas do painel de volta (administrador restaurado)' 'False' (Test-Path $arqSetup)
if (Test-Path $arqSetup) {
    Write-Anotacao 'error' 'contas do painel (diagnostico)' ((@("restaurar: $(Test-Path "$pd\painel\restaurar")", "pasta: $((Get-ChildItem "$pd\painel" -Force | ForEach-Object Name) -join ', ')",
        "restauracao: $(Get-Content "$pd\sentinela\restauracao.txt" -Raw -ErrorAction SilentlyContinue)", '--- painel.log:') + @(Get-Content "$N\logs\painel.log" -Tail 20 -ErrorAction SilentlyContinue)) -join "`n")
    Remove-Item $arqSetup -Force -ErrorAction SilentlyContinue
}

Secao '12. Instalacao nova sem perguntas: so o painel; o primeiro sistema vem depois'
$p = Start-Process "$N\nginx-acesso-restrito-desinstalar.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES') -PassThru; [void]$p.WaitForExit(300000); Start-Sleep 10
Confere 'desinstalar deixa a maquina sem administrador do painel' 'False' (Test-Path "$env:ProgramData\nginx-acesso-restrito-ip\painel")
# na raiz do disco qualquer usuario cria pastas: uma "segunda copia" plantada (aqui, uma juncao para
# outra pasta) tem de ser posta de lado, sem nada gravado no destino dela
$alvoJ = Join-Path $Trab 'alvo-juncao'; New-Item -ItemType Directory -Force $alvoJ | Out-Null
Rename-Item $copia 'sentinela-lite-backup-ci-real'
New-Item -ItemType Junction -Path $copia -Target $alvoJ | Out-Null
# um SAIS neste servidor (so o .env, com HTTPS proprio na 443): o instalador detecta, guarda o backup e NAO mexe
New-Item -ItemType Directory -Force 'C:\sais' | Out-Null; Set-Content 'C:\sais\sais.exe' 'x'
[IO.File]::WriteAllText('C:\sais\.env', "APP_PORT=443`r`nHTTPS_ENABLED=true`r`nSSL_DOMAIN=sais.teste.local`r`nDB_PASS=segredo-de-teste`r`n")
$saisAntes = (Get-FileHash 'C:\sais\.env').Hash
$p = Start-Process $Instalador -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') -PassThru; [void]$p.WaitForExit(900000)
Confere 'nova: instalador sem parametros, sem erro' '0' $p.ExitCode
if ($p.ExitCode -ne 0) { Write-Anotacao 'error' 'instalacao nova' ((@(Get-Content "$N\logs\instalacao.log" -Tail 25 -ErrorAction SilentlyContinue)) -join "`n") }
Confere 'segunda copia plantada (juncao): posta de lado, recriada, nada gravado no alvo' 'False True 0' `
    "$([bool]((Get-Item $copia -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) $([bool](Get-ChildItem "$copia.suspeito-*" -Force -ErrorAction SilentlyContinue)) $(@(Get-ChildItem $alvoJ -Force).Count)"
$envN = Get-Content "$N\proxy\.env" -ErrorAction SilentlyContinue
Confere 'nova: painel ligado e nenhum sistema' 'True' ((($envN -contains 'PAINEL=1') -and ($envN -contains 'ESUS_ATIVO=0') -and ($envN -contains 'SISTEMAS=ESUS')))
$ngx = @(Get-Process nginx -ErrorAction SilentlyContinue | ForEach-Object Id)
$portasNgx = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue | Where-Object { $ngx -contains $_.OwningProcess } | ForEach-Object LocalPort | Sort-Object -Unique)
Confere 'nova: o nginx nao ocupa a 80 nem a 443' 'False' ([bool](@($portasNgx | Where-Object { $_ -in 80, 443 }).Count))
Confere 'nova: painel na porta da rede interna (8090)' 'True' ($portasNgx -contains 8090)
Confere 'nova: o e-SUS segue como estava (8080 direto)' '200' (& curl.exe -s -m 10 -o NUL -w '%{http_code}' http://127.0.0.1:8080/ 2>$null)
Confere 'nova: .env do SAIS intocado' $saisAntes (Get-FileHash 'C:\sais\.env').Hash
Confere 'nova: backup da configuracao do SAIS (original)' 'True' (Test-Path "$env:ProgramData\nginx-acesso-restrito-ip\sais\original\sais.env")
$det = Invoke-Ferramenta @('sistemas', 'detectar')
Confere 'sistemas detectar: SAIS encontrado, precisa de ajuste' 'True' (($det -match 'SAIS_ENCONTRADO=1') -and ($det -match 'SAIS_PRONTO=0') -and ($det -match 'SAIS_DOMINIO=sais.teste.local'))
Remove-Item 'C:\sais', "$env:ProgramData\nginx-acesso-restrito-ip\sais" -Recurse -Force -ErrorAction SilentlyContinue
[void](Invoke-Ferramenta @('painel', 'setup'))
$cNova = (& curl.exe -s -m 15 -o NUL -w '%{http_code} %{redirect_url}' 'http://127.0.0.1:8090/login' 2>$null)
Confere 'nova: o painel leva a configuracao inicial' '303 http://127.0.0.1:8090/setup' $cNova
if ($cNova -notmatch '^303') {   # diagnostico (sem mostrar segredo nenhum): de onde vem a recusa?
    function Get-H12([string]$t) { if (-not $t) { return '(vazio)' }; -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($t.Trim())) | ForEach-Object { $_.ToString('x2') }) | ForEach-Object { $_.Substring(0, 12) } }
    $sPd = try { [IO.File]::ReadAllText("$env:ProgramData\nginx-acesso-restrito-ip\painel-segredo") } catch { "ERRO $($_.Exception.Message)" }
    $sNg = try { $t = [IO.File]::ReadAllText("$N\conf\acesso-restrito\painel-segredo.conf"); if ($t -match 'X-AR-Proxy\s+"([^"]*)"') { $Matches[1] } else { "SEM CABECALHO: $($t.Length) bytes" } } catch { "ERRO $($_.Exception.Message)" }
    $amb = @((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\nginx-acesso-restrito-painel\Parameters' -ErrorAction SilentlyContinue).AppEnvironmentExtra)
    $sSv = (@($amb | Where-Object { $_ -like 'PAINEL_SEGREDO_PROXY=*' }) -join '') -replace '^PAINEL_SEGREDO_PROXY=', ''
    $donos = @(Get-NetTCPConnection -State Listen -LocalPort 18091 -ErrorAction SilentlyContinue | ForEach-Object { $pp = Get-CimInstance Win32_Process -Filter "ProcessId=$($_.OwningProcess)"; "$($pp.Name) pid=$($pp.ProcessId) pai=$($pp.ParentProcessId) $($pp.CreationDate)" })
    Write-Anotacao 'error' 'diagnostico do 403 (instalacao nova)' (@("segredo ProgramData: $(Get-H12 $sPd)", "segredo nginx: $(Get-H12 $sNg)", "segredo servico: $(Get-H12 $sSv)",
        "18091: $($donos -join ' | ')", "servico painel: $((Get-CimInstance Win32_Service -Filter "Name='nginx-acesso-restrito-painel'").ProcessId)",
        "ambiente: $(($amb | Where-Object { $_ -notlike 'PAINEL_SEGREDO_PROXY=*' }) -join '; ')", '--- painel.log:') + @(Get-Content "$N\logs\painel.log" -Tail 15 -ErrorAction SilentlyContinue) -join "`n")
}
Confere 'nova: localhost em IPv6 (::1) tambem abre o painel' '303' (& curl.exe -s -g -m 15 -o NUL -w '%{http_code}' 'http://[::1]:8090/login' 2>$null)
# o primeiro sistema, pelo mesmo caminho do assistente do painel (config aplicar)
$prim = Join-Path $env:TEMP 'sentinela-primeiro.env'
[IO.File]::WriteAllText($prim, ("IPS_LIBERADOS=203.0.113.10`nLETSENCRYPT_EMAIL=ci@exemplo.org`nSISTEMAS=ESUS`nESUS_ATIVO=1`nESUS_NOME=e-SUS PEC`n" +
    "ESUS_DOMINIO=$Dom`nESUS_UPSTREAM=http://127.0.0.1:8080`nESUS_SSL=letsencrypt`nESUS_ROTAS_RESTRITAS=/reset`nESUS_PROTEGER_GRAPHQL_RESET=1`n"), (New-Object Text.UTF8Encoding($false)))
$o = Invoke-Ferramenta @('config', 'aplicar', $prim)
Confere 'primeiro sistema aplicado (config aplicar, como o painel)' 'True' ($o -match 'OK: configuracao aplicada')
if ($o -notmatch 'OK: configuracao aplicada') { Write-Anotacao 'error' 'config aplicar (primeiro sistema)' $o }
Confere 'primeiro sistema: /reset bloqueado de fora' '404' (Get-Cod $Fora '/reset')
Confere 'primeiro sistema: e-SUS abre de fora pela proxy' '200' (Get-Cod $Fora '/')

Secao '13. Restaurador, linha 1: voltar ao estado original (tudo como antes do Sentinela)'
$fwAntes = @(Get-ChildItem "$pd\estado-original\firewall-antes-de-voltar-*.wfw" -ErrorAction SilentlyContinue).Count
$p = Start-Process "$N\nginx-acesso-restrito-restaurar.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/ORIGINAL=1') -PassThru; [void]$p.WaitForExit(900000); Start-Sleep 10
Confere 'estado original: sem erro' '0' $p.ExitCode
if ($p.ExitCode -ne 0) { Write-Anotacao 'error' 'restaurador /ORIGINAL=1' ((Get-ChildItem $env:TEMP -Filter 'Setup Log*.txt' | Sort-Object LastWriteTime | Select-Object -Last 1 | Get-Content -Tail 30) -join "`n") }
Confere 'estado original: proxy removida (servico e registro)' 'False False' "$([bool](Get-Service nginx-acesso-restrito -ErrorAction SilentlyContinue)) $(Test-Path 'HKLM:\SOFTWARE\nginx-acesso-restrito-ip')"
Confere 'estado original: firewall de volta, a politica de antes guardada' 'True' ((@(Get-ChildItem "$pd\estado-original\firewall-antes-de-voltar-*.wfw" -ErrorAction SilentlyContinue).Count) -gt $fwAntes)
Confere 'estado original: configuracao da proxy guardada num backup de desinstalacao' 'True' ((@(Get-ChildItem $pd -Directory -Filter 'backup-desinstalacao-*').Count) -gt 0)
Confere 'estado original: e-SUS segue no ar (8080 direto)' '200' (& curl.exe -s -m 10 -o NUL -w '%{http_code}' http://127.0.0.1:8080/ 2>$null)
$p = Start-Process "$copia\restaurar-backup.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/ORIGINAL=1') -PassThru; [void]$p.WaitForExit(300000)
Confere 'estado original sem a proxy instalada (pela segunda copia): funciona' '0' $p.ExitCode

Set-Simulador $false
Write-Host ''; Write-Host "=================== RESULTADO: $($script:ok) OK, $($script:falhou) falha(s) ==================="
foreach ($f in $script:falhas) { Write-Host "  - $f" }
Write-Anotacao 'notice' 'resultado' "$($script:ok) OK, $($script:falhou) falha(s)"
exit $(if ($script:falhou) { 1 } else { 0 })
