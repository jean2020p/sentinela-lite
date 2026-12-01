# Testes de ponta a ponta do Sentinela Lite no Windows (GitHub Actions: windows-2022).
# Roda numa maquina DESCARTAVEL: instala com o instalador de verdade, reconfigura,
# desinstala e restaura. NAO rode num servidor de verdade.
#   powershell -ExecutionPolicy Bypass -File testes\ci\cenarios-windows.ps1 -Instalador releases\sentinela-lite_setup_v1.0.0_Windows.exe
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
    if ($ligado) { Start-Process python -ArgumentList @("`"$Raiz\testes\ci\esus_simulado.py`"", '8080', '127.0.0.1') -WindowStyle Hidden; Start-Sleep 2 }
}
function Invoke-Sinal([string]$tok, [string]$caso) { (& python "$Raiz\testes\ci\sinal_agente.py" "https://$Dom" UBS_CI $tok $caso $Fora 2>&1 | Out-String).Trim() }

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

Secao '3. Respostas genericas'
Confere 'erro 500 do sistema = pagina generica' '500 sim' "$(Get-Cod $Fora '/erro500') $(Test-Generica)"
$c80 = & curl.exe -s -m 10 -o $Corpo -w '%{http_code}' --interface $Fora --resolve "${Dom}:80:127.0.0.1" "http://$Dom/" 2>$null
Confere 'HTTP -> HTTPS (redirecionamento da proxy, sem corpo)' '301 0' "$c80 $((Get-Item $Corpo).Length)"
Set-Simulador $false
Confere 'sistema fora do ar (502) = pagina generica' '502 sim' "$(Get-Cod $Fora '/') $(Test-Generica)"
Set-Simulador $true

Secao '4. So pelo dominio'
Confere 'HTTPS pelo IP: TLS recusado' '000' ((& curl.exe -sk -m 8 -o NUL -w '%{http_code}' --interface $Fora https://127.0.0.1/ 2>$null) -replace '^$', '000')

Secao '5. Bloqueio de IP'
Invoke-Ferramenta @('bloquear', $Fora, 'teste automatico') | Out-Null; Start-Sleep 3
Confere 'IP bloqueado nao acessa nem a pagina inicial' '404' (Get-Cod $Fora '/')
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
Invoke-Ferramenta @('remover', $Fora) | Out-Null

Secao '8. Agentes das UBS'
Set-EnvVal 'OUVINTE' '1'; Confere 'reaplicar com o ouvinte' 'True' ((Invoke-Reaplicar) -in 0, 2)
Confere 'servico do ouvinte em execucao' 'Running' (Get-Service nginx-acesso-restrito-ouvinte -ErrorAction SilentlyContinue).Status
$tok = ([regex]::Match((Invoke-Ferramenta @('agente', 'novo', 'UBS_CI')), '\b[0-9a-f]{64}\b')).Value
Confere 'token criado (64 hex)' '64' $tok.Length
Confere 'antes do sinal: unidade bloqueada' '404' (Get-Cod $Fora '/')
foreach ($caso in 'assinatura-errada', 'corpo-adulterado', 'horario-velho', 'token-errado') { Confere "sinal com $caso e recusado" '404' (Invoke-Sinal $tok $caso) }
Confere 'sinal valido e aceito' '200' (Invoke-Sinal $tok 'valido'); Start-Sleep 4
Confere 'depois do sinal: unidade acessa o e-SUS' '200' (Get-Cod $Fora '/')
Confere 'replay do mesmo sinal e recusado' '404' (Invoke-Sinal $tok 'replay')
Invoke-Ferramenta @('agente', 'revogar', 'UBS_CI') | Out-Null; Start-Sleep 3
Confere 'revogado: o IP sai na hora' '404' (Get-Cod $Fora '/')
if ($Agente -and (Test-Path $Agente)) {
    $tok2 = ([regex]::Match((Invoke-Ferramenta @('agente', 'novo', 'UBS_WIN')), '\b[0-9a-f]{64}\b')).Value
    $p = Start-Process $Agente -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', "/SERVIDOR=https://$Dom", '/UNIDADE=UBS_WIN', "/TOKEN=$tok2", '/INSEGURO=1') -PassThru
    Confere 'instalador do agente termina' 'True' $p.WaitForExit(300000)
    Confere 'agente: tarefa agendada criada' 'True' ([bool](Get-ScheduledTask -TaskName 'nginx-acesso-restrito-agente' -ErrorAction SilentlyContinue))
    $dg = & powershell -NoProfile -ExecutionPolicy Bypass -File 'C:\Program Files\nginx-acesso-restrito-agente\agente-ubs.ps1' -Diagnostico 2>&1 | Out-String
    # Na mesma maquina o agente sai por 127.0.0.1, que o servidor recusa de proposito (uma UBS de
    # verdade nunca vem de la). O sinal completo de um agente real e testado no Linux.
    Confere 'agente: servidor alcancavel em HTTPS' 'True' ($dg -match '\[OK\] servidor alcancavel em HTTPS')
    Confere 'agente: identidade da maquina criada' 'True' ($dg -match '\[OK\] identidade da maquina')
}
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
Set-EnvVal 'FIREWALL_PROXY_RESTRITA' '0'; Set-EnvVal 'OUVINTE' '0'; Set-EnvVal 'ESUS_ZONAS' ''

& powershell -NoProfile -ExecutionPolicy Bypass -File "$N\redes-confiaveis.ps1" abrir *> $null
Confere 'emergencia (abrir) remove as regras' '0' (@(Get-NetFirewallRule -DisplayName 'nginx-acesso-restrito-ip: redes nao confiaveis*' -ErrorAction SilentlyContinue).Count)
Set-EnvVal 'FIREWALL_RESTRITO' '0'; Invoke-Reaplicar | Out-Null

Secao '10. Assinatura do nginx sem gpg'
if ($CacheNginx -and (Test-Path "$CacheNginx.asc")) {
    . "$N\assinatura-pgp.ps1"
    $chaves = @(Get-ChildItem "$N\chaves-nginx\*.key" | ForEach-Object FullName)
    Confere 'nginx original: assinatura valida' 'True' (Test-ArAssinatura $CacheNginx "$CacheNginx.asc" $chaves).Ok
    $adult = Join-Path $Trab 'adulterado.zip'; Copy-Item $CacheNginx $adult -Force
    $fs = [IO.File]::Open($adult, 'Open', 'ReadWrite'); $fs.Position = 1000; $fs.WriteByte(88); $fs.Close()
    Confere 'nginx com 1 byte alterado: recusado' 'False' (Test-ArAssinatura $adult "$CacheNginx.asc" $chaves).Ok
}

Secao '11. Desinstalar (com backup) e restaurar'
$envAntes = (Get-FileHash "$N\proxy\.env").Hash
$p = Start-Process "$N\nginx-acesso-restrito-desinstalar.exe" -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES') -PassThru; [void]$p.WaitForExit(300000); Start-Sleep 10
Confere 'servico removido' 'False' ([bool](Get-Service nginx-acesso-restrito -ErrorAction SilentlyContinue))
Confere 'pasta do programa removida' 'False' (Test-Path "$N\nginx.exe")
Confere 'backup da desinstalacao no ProgramData' 'True' ((@(Get-ChildItem "$env:ProgramData\nginx-acesso-restrito-ip" -Directory -Filter 'backup-desinstalacao-*' -ErrorAction SilentlyContinue).Count) -gt 0)
Confere 'copia do backup na area de trabalho' 'True' (Test-Path (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Backup nginx-acesso-restrito\maquina-e-esus'))
Confere 'atalhos do menu Iniciar removidos' 'False' (Test-Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Sentinela Lite")
$p = Start-Process $Instalador -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/RESTAURAR=1') -PassThru; [void]$p.WaitForExit(900000)
Confere 'reinstalar restaurando: sem erro' '0' $p.ExitCode
Confere 'configuracao restaurada identica' $envAntes (Get-FileHash "$N\proxy\.env" -ErrorAction SilentlyContinue).Hash
Confere 'protecao de volta: /reset bloqueado de fora' '404' (Get-Cod $Fora '/reset')

Set-Simulador $false
Write-Host ''; Write-Host "=================== RESULTADO: $($script:ok) OK, $($script:falhou) falha(s) ==================="
foreach ($f in $script:falhas) { Write-Host "  - $f" }
Write-Anotacao 'notice' 'resultado' "$($script:ok) OK, $($script:falhou) falha(s)"
exit $(if ($script:falhou) { 1 } else { 0 })
