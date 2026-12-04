# Sentinela Lite - janela "Alterar configuração" (Windows).
# Para quem não quer editar o .env: mostra os campos, valida, salva e aplica
# (configurar-windows.ps1). Se a aplicação falhar, o .env anterior volta sozinho.
# Dois caminhos, o mesmo resultado: o painel grava no proxy\painel.env (vale por cima do .env) e
# esta janela grava no .env. Vale a ÚLTIMA alteração: a janela mostra o que está valendo (painel.env
# por cima do .env) e, ao salvar, as chaves dela saem do painel.env e passam a valer pelo .env.
# Menu Iniciar > Sentinela Lite > Alterar configuração.
param([switch]$SoMontar, [string]$TesteIps = '')   # testes: monta a janela e sai / simula "Salvar e aplicar" com outros IPs
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin -and -not $SoMontar -and -not $TesteIps) { Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`""); exit 0 }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$Pasta = $PSScriptRoot
$envArq = Join-Path $Pasta 'proxy\.env'
$utf8 = New-Object Text.UTF8Encoding($false)
$repo = 'https://github.com/jean2020p/sentinela-lite'
if (-not (Test-Path $envArq)) { [Windows.Forms.MessageBox]::Show("Configuração não encontrada: $envArq`nReinstale o Sentinela Lite.", 'Sentinela Lite', 'OK', 'Error') | Out-Null; exit 1 }

# ---- .env -----------------------------------------------------------------------
$linhas = New-Object System.Collections.Generic.List[string]
foreach ($l in [IO.File]::ReadAllLines($envArq, $utf8)) { $linhas.Add($l) }
$penvArq = Join-Path $Pasta 'proxy\painel.env'   # configuração feita pelo painel (vale por cima do .env)
$penv = @{}
if (Test-Path $penvArq) { foreach ($lp in [IO.File]::ReadAllLines($penvArq, $utf8)) { if ($lp -match '^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$') { $penv[$Matches[1]] = $Matches[2].Trim().Trim('"') } } }
# chaves desta janela: ao salvar, saem do painel.env (o que a janela gravou no .env passa a valer)
$CHAVES_JANELA = @('IPS_LIBERADOS', 'LIBERAR_REDE_LOCAL', 'ESUS_ATIVO', 'ESUS_DOMINIO', 'ESUS_UPSTREAM', 'ESUS_SSL', 'LETSENCRYPT_EMAIL',
    'ORG_NOME', 'ORG_SETOR', 'RESPONSAVEL', 'ESUS_ZONAS', 'OUVINTE', 'FIREWALL_RESTRITO', 'FIREWALL_PROXY_RESTRITA', 'PORTA_AGENTES', 'IPS_GESTAO')
function Get-Val([string]$k, [string]$padrao = '') {   # o que está valendo: painel.env, depois .env
    if ($penv.ContainsKey($k)) { return $penv[$k] }
    foreach ($l in $linhas) { if ($l -match "^\s*$k\s*=(.*)$") { return $Matches[1].Trim().Trim('"') } }
    return $padrao
}
function Set-Val([string]$k, [string]$v) {
    for ($i = 0; $i -lt $linhas.Count; $i++) { if ($linhas[$i] -match "^\s*$k\s*=") { $linhas[$i] = "$k=$v"; return } }
    for ($i = 0; $i -lt $linhas.Count; $i++) { if ($linhas[$i] -match "^#\s*$k\s*=") { $linhas[$i] = "$k=$v"; return } }
    $linhas.Add("$k=$v")
}
function Get-RedesLocais {
    @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -match '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)' -and $_.PrefixLength -ge 8 -and $_.PrefixLength -le 30 -and $_.InterfaceAlias -notmatch 'vEthernet|VirtualBox|VMware|Loopback' } |
        ForEach-Object {
            $b = ([Net.IPAddress]$_.IPAddress).GetAddressBytes(); [Array]::Reverse($b); $n = [BitConverter]::ToUInt32($b, 0)
            $m = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $_.PrefixLength))
            $o = [BitConverter]::GetBytes([uint32]($n -band $m)); [Array]::Reverse($o); "$(([Net.IPAddress]$o).ToString())/$($_.PrefixLength)"
        } | Sort-Object -Unique)
}
function Get-DominioLimpo([string]$s) {   # "https://X.gov.br:443/pagina" -> "x.gov.br"
    $d = $s.Trim().ToLower(); $i = $d.IndexOf('://'); if ($i -ge 0) { $d = $d.Substring($i + 3) }
    $d = ($d -split '[/?#]')[0]; if ($d.Contains('@')) { $d = $d.Substring($d.IndexOf('@') + 1) }
    return ($d -split ':')[0].TrimEnd('.')
}
function Test-Dominio([string]$d) {
    if ($d.Length -lt 4 -or $d.Length -gt 253 -or $d -notmatch '\.' -or $d -match '\.\.' -or $d -notmatch '^[a-z0-9.-]+$') { return $false }
    foreach ($r in $d.Split('.')) { if ($r.Length -lt 1 -or $r.Length -gt 63 -or $r.StartsWith('-') -or $r.EndsWith('-')) { return $false } }
    return ($d.Split('.')[-1] -match '^[a-z]{2,}$')
}
function Get-UpstreamLimpo([string]$s) {
    $u = $s.Trim(); if ($u -and $u -notmatch '^(?i)https?://') { $u = "http://$u" }
    return ($u -replace '^(?i)http://', 'http://' -replace '^(?i)https://', 'https://').TrimEnd('/')
}
function Test-Ips([string]$s) { return ($s.Trim() -and $s -match '^[0-9a-fA-F:./,\s]+$') }

$locais = Get-RedesLocais
$ipsAtuais = @(((Get-Val 'IPS_LIBERADOS') -split '[,\s]+') | Where-Object { $_ })
# marcada se a opcao esta ligada OU se a rede local ja esta liberada (instalacoes anteriores a
# esta opcao): desmarcar sem querer tiraria o acesso da rede local
$redeLocalLigada = ((Get-Val 'LIBERAR_REDE_LOCAL' '0') -eq '1') -or ($locais -and -not @($locais | Where-Object { $ipsAtuais -notcontains $_ }).Count)
$ipsSemLocais = @(((Get-Val 'IPS_LIBERADOS') -split '[,\s]+') | Where-Object { $_ -and ($locais -notcontains $_) }) -join ', '
$zonasAtual = Get-Val 'ESUS_ZONAS' ''

# ---- janela -----------------------------------------------------------------------
$f = New-Object Windows.Forms.Form
$f.Text = 'Sentinela Lite - Alterar configuração'
$f.Size = New-Object Drawing.Size(720, 760); $f.StartPosition = 'CenterScreen'; $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false
$f.Font = New-Object Drawing.Font('Segoe UI', 9)
$painel = New-Object Windows.Forms.Panel; $painel.Dock = 'Fill'; $painel.AutoScroll = $true; $f.Controls.Add($painel)
$script:y = 12
function Add-Titulo([string]$t) {
    $l = New-Object Windows.Forms.Label; $l.Text = $t; $l.Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)
    $l.Location = New-Object Drawing.Point(16, $script:y); $l.AutoSize = $true; $painel.Controls.Add($l); $script:y += 26
}
function Add-Texto([string]$t) {
    $l = New-Object Windows.Forms.Label; $l.Text = $t; $l.Location = New-Object Drawing.Point(16, $script:y)
    $l.MaximumSize = New-Object Drawing.Size(650, 0); $l.AutoSize = $true; $l.ForeColor = [Drawing.Color]::DimGray
    $painel.Controls.Add($l); $script:y += $l.PreferredHeight + 6
}
function Add-Campo([string]$rotulo, [string]$valor) {
    $l = New-Object Windows.Forms.Label; $l.Text = $rotulo; $l.Location = New-Object Drawing.Point(16, ($script:y + 3)); $l.Size = New-Object Drawing.Size(190, 20); $painel.Controls.Add($l)
    $c = New-Object Windows.Forms.TextBox; $c.Text = $valor; $c.Location = New-Object Drawing.Point(210, $script:y); $c.Width = 450; $painel.Controls.Add($c)
    $script:y += 30; return $c
}
function Add-Opcao([string]$rotulo, [bool]$marcado) {
    $c = New-Object Windows.Forms.CheckBox; $c.Text = $rotulo; $c.Checked = $marcado; $c.Location = New-Object Drawing.Point(16, $script:y)
    $c.MaximumSize = New-Object Drawing.Size(650, 0); $c.AutoSize = $true; $painel.Controls.Add($c); $script:y += $c.PreferredSize.Height + 6; return $c
}
function Add-Link([string]$texto, [string]$url) {
    $l = New-Object Windows.Forms.LinkLabel; $l.Text = $texto; $l.Location = New-Object Drawing.Point(16, $script:y); $l.AutoSize = $true
    $l.Add_LinkClicked({ Start-Process $url }.GetNewClosure()); $painel.Controls.Add($l); $script:y += 24
}
function Add-Espaco { $script:y += 10 }

Add-Texto 'Mostra a configuração que está valendo, inclusive o que foi feito pelo painel administrativo. O painel e esta janela dão o mesmo resultado: vale a última alteração, por qualquer um dos dois.'
Add-Espaco
Add-Titulo '1. Quem pode abrir o /reset do e-SUS'
Add-Texto 'O IP público da Secretaria de Saúde e outras redes internas, separados por vírgula. O restante do e-SUS continua acessível de qualquer lugar.'
$cIps = Add-Campo 'IPs liberados:' $ipsSemLocais
Add-Link 'Descobrir o IP público desta rede (abre https://ifconfig.me)' 'https://ifconfig.me'
$txtLocal = $(if ($locais) { "detectada: $($locais -join ', ')" } else { 'nenhuma rede local detectada' })
$cLocal = Add-Opcao "Liberar também a rede local deste servidor ($txtLocal). Recomendado quando o servidor fica dentro da Secretaria." $redeLocalLigada
Add-Espaco

Add-Titulo '2. Sistema protegido: e-SUS PEC'
Add-Texto 'Deixe o domínio vazio se o e-SUS ainda não deve passar pela proteção (ou cadastre-o pelo painel administrativo).'
$cDom = Add-Campo 'Domínio público:' (Get-Val 'ESUS_DOMINIO')
$cUps = Add-Campo 'Endereço interno do e-SUS:' (Get-Val 'ESUS_UPSTREAM' 'http://127.0.0.1:8080')
Add-Espaco

Add-Titulo '3. Certificado HTTPS (Let''s Encrypt)'
Add-Texto 'Recebe os avisos do certificado. O certificado é emitido e renovado sozinho.'
$cMail = Add-Campo 'E-mail:' (Get-Val 'LETSENCRYPT_EMAIL')
Add-Espaco

Add-Titulo '4. Página de bloqueio'
$cOrg = Add-Campo 'Instituição:' (Get-Val 'ORG_NOME')
$cSetor = Add-Campo 'Setor:' (Get-Val 'ORG_SETOR')
$cResp = Add-Campo 'Responsável (opcional):' (Get-Val 'RESPONSAVEL')
Add-Espaco

Add-Titulo '5. Configurações adicionais (opcionais)'
Add-Texto 'Deixe desmarcado se não tiver certeza. Antes de ligar, leia a documentação.'
$cZonas = Add-Opcao 'Zonas de segurança: o e-SUS inteiro só abre para a rede interna e para as unidades cadastradas' ($zonasAtual -ne '')
$cAgentes = Add-Opcao 'Agentes das UBS: unidades com IP que muda informam sozinhas o IP novo (exige as zonas)' ((Get-Val 'OUVINTE' '0') -eq '1')
$cFw = Add-Opcao 'Firewall restrito: a máquina inteira só aceita as redes confiáveis; de fora, só as portas 80/443' ((Get-Val 'FIREWALL_RESTRITO' '0') -eq '1')
$cProxyFw = Add-Opcao 'Proxy fechada no firewall: o e-SUS só fica acessível nas redes confiáveis e nas unidades com agente ativo (liga as três acima)' ((Get-Val 'FIREWALL_PROXY_RESTRITA' '0') -eq '1')
$portaAgAtual = Get-Val 'PORTA_AGENTES' '8443'
$cPortaAg = Add-Campo 'Porta dos agentes:' $portaAgAtual
Add-Texto 'Só vale com a proxy fechada no firewall: é a porta pela qual os agentes avisam o IP (padrão 8443). Libere-a para a internet no roteador ou firewall da rede. Se trocar, reinstale ou reaponte os agentes para https://<domínio>:<porta>.'
$cGestao = Add-Campo 'IPs da equipe de TI:' (Get-Val 'IPS_GESTAO')
Add-Link "Documentação: $repo" "$repo/blob/main/docs/GUIA.md"
Add-Espaco

$status = New-Object Windows.Forms.Label; $status.Location = New-Object Drawing.Point(16, $script:y); $status.Size = New-Object Drawing.Size(650, 22); $status.ForeColor = [Drawing.Color]::DarkBlue; $painel.Controls.Add($status); $script:y += 30
$bSalvar = New-Object Windows.Forms.Button; $bSalvar.Text = 'Salvar e aplicar'; $bSalvar.Size = New-Object Drawing.Size(150, 32); $bSalvar.Location = New-Object Drawing.Point(400, $script:y); $painel.Controls.Add($bSalvar)
$bCancelar = New-Object Windows.Forms.Button; $bCancelar.Text = 'Fechar'; $bCancelar.Size = New-Object Drawing.Size(100, 32); $bCancelar.Location = New-Object Drawing.Point(560, $script:y); $painel.Controls.Add($bCancelar)
$bCancelar.Add_Click({ $f.Close() })
$f.AcceptButton = $bSalvar; $f.CancelButton = $bCancelar

function Show-Aviso([string]$m, [string]$icone = 'Warning') { if ($TesteIps) { Write-Output "[$icone] $m"; return }; [Windows.Forms.MessageBox]::Show($m, 'Sentinela Lite', 'OK', $icone) | Out-Null }

$acaoSalvar = {
    # ---- validação (mesmas regras do instalador) ----
    if ($cIps.Text.Trim() -and -not (Test-Ips $cIps.Text)) { Show-Aviso 'Em "IPs liberados" use só IPs e faixas, separados por vírgula (ex.: 203.0.113.10, 192.168.0.0/24).'; return }
    if (-not $cIps.Text.Trim() -and -not $cLocal.Checked) { Show-Aviso 'Informe pelo menos um IP ou faixa em "IPs liberados" (ex.: 203.0.113.10).'; return }
    # domínio vazio: o e-SUS ainda não é protegido (instalação nova; cadastre aqui ou pelo painel)
    $dom = $(if ($cDom.Text.Trim()) { Get-DominioLimpo $cDom.Text } else { '' })
    if ($dom -and -not (Test-Dominio $dom)) { Show-Aviso "Domínio público inválido: `"$($cDom.Text)`".`n`nInforme só o nome, por exemplo: esus.seumunicipio.uf.gov.br (sem https://, sem caminho, sem porta). Endereço IP não serve."; return }
    $ups = Get-UpstreamLimpo $cUps.Text
    if ($dom -and ($ups -notmatch '^https?://[A-Za-z0-9.\[\]:-]+$' -or $ups -match ':(\d{6,}|0)$')) { Show-Aviso "Endereço interno inválido: `"$($cUps.Text)`".`n`nUse http://endereço:porta, por exemplo: http://127.0.0.1:8080 (sem caminho depois da porta)."; return }
    if ($dom -and $cMail.Text -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') { Show-Aviso 'Informe um e-mail válido para o certificado (ex.: ti@seumunicipio.uf.gov.br).'; return }
    $portaAg = $cPortaAg.Text.Trim(); if (-not $portaAg) { $portaAg = '8443' }
    $reservadas = @('80', '443', (Get-Val 'OUVINTE_PORTA' '18090'), (Get-Val 'INSPECAO_PORTA' '18089'))
    if ($portaAg -notmatch '^\d{2,5}$' -or [int]$portaAg -lt 1 -or [int]$portaAg -gt 65535 -or $reservadas -contains $portaAg) {
        Show-Aviso "Porta dos agentes inválida: `"$($cPortaAg.Text)`".`n`nUse um número de 1 a 65535 que não seja $($reservadas -join ', ') (padrão: 8443)."; return
    }
    if ($cProxyFw.Checked -and -not ($cZonas.Checked -and $cAgentes.Checked -and $cFw.Checked)) {
        $cZonas.Checked = $true; $cAgentes.Checked = $true; $cFw.Checked = $true
        Show-Aviso "A proxy fechada no firewall depende das zonas, dos agentes e do firewall restrito: essas opções também foram marcadas.`n`nCom ela, o e-SUS SÓ fica acessível dentro das redes confiáveis e nas unidades onde o agente estiver instalado e ativo. Os agentes passam a usar a porta ${portaAg}: https://<domínio>:$portaAg (libere-a no roteador ou firewall da rede)." 'Information'
    }
    elseif ($cProxyFw.Checked -and $portaAg -ne $portaAgAtual -and (Get-Val 'FIREWALL_PROXY_RESTRITA' '0') -eq '1') {
        $r = [Windows.Forms.MessageBox]::Show("A porta dos agentes vai mudar de $portaAgAtual para $portaAg.`n`nOs agentes já instalados continuam mandando o sinal para a porta ${portaAgAtual}: reaponte cada um para https://<domínio>:$portaAg (o 'agente novo' mostra o comando). Libere a porta $portaAg no roteador ou firewall da rede.`n`nTrocar a porta mesmo assim?", 'Sentinela Lite', 'YesNo', 'Warning', 'Button2')
        if ($r -ne 'Yes') { return }
    }
    if ($cAgentes.Checked -and -not $cZonas.Checked) { $cZonas.Checked = $true; Show-Aviso 'Os agentes das UBS alimentam as zonas de segurança: a opção "Zonas de segurança" também foi marcada.' 'Information' }
    if ($cFw.Checked -and -not (Test-Ips $cGestao.Text)) { Show-Aviso 'Para o firewall restrito, informe os IPs da equipe de TI (sem eles, você pode perder o acesso remoto).'; return }
    if ($cZonas.Checked -and $zonasAtual -eq '') {
        $r = [Windows.Forms.MessageBox]::Show("Com as zonas de segurança, o e-SUS só abre para a rede interna e para as unidades cadastradas.`n`nAté você cadastrar as unidades (menu Iniciar > Zonas e bloqueios de IP) ou instalar os agentes, os profissionais de FORA da rede interna NÃO acessam o e-SUS.`n`nLigar as zonas mesmo assim?", 'Sentinela Lite', 'YesNo', 'Warning', 'Button2')
        if ($r -ne 'Yes') { return }
    }
    # ---- grava (guardando o anterior) ----
    $anterior = [IO.File]::ReadAllText($envArq, $utf8)
    $penvAnterior = $(if (Test-Path $penvArq) { [IO.File]::ReadAllText($penvArq, $utf8) } else { $null })
    $ips = @(($cIps.Text -split '[,\s]+') | Where-Object { $_ })
    if ($cLocal.Checked) { $ips += $locais }
    Set-Val 'IPS_LIBERADOS' ((@($ips) | Select-Object -Unique) -join ',')
    Set-Val 'LIBERAR_REDE_LOCAL' $(if ($cLocal.Checked) { '1' } else { '0' })
    Set-Val 'ESUS_DOMINIO' $dom; Set-Val 'ESUS_UPSTREAM' $ups
    if ($dom) { Set-Val 'ESUS_ATIVO' '1'; Set-Val 'ESUS_SSL' $(if ((Get-Val 'ESUS_SSL' '') -eq 'arquivo') { 'arquivo' } else { 'letsencrypt' }) }
    else { Set-Val 'ESUS_ATIVO' '0' }
    Set-Val 'LETSENCRYPT_EMAIL' $cMail.Text.Trim()
    Set-Val 'ORG_NOME' ($cOrg.Text.Trim() -replace '[\r\n]', ' '); Set-Val 'ORG_SETOR' ($cSetor.Text.Trim() -replace '[\r\n]', ' '); Set-Val 'RESPONSAVEL' ($cResp.Text.Trim() -replace '[\r\n]', ' ')
    Set-Val 'ESUS_ZONAS' $(if ($cZonas.Checked) { if ($zonasAtual) { $zonasAtual } else { 'TODAS' } } else { '' })
    Set-Val 'OUVINTE' $(if ($cAgentes.Checked) { '1' } else { '0' })
    Set-Val 'FIREWALL_RESTRITO' $(if ($cFw.Checked) { '1' } else { '0' })
    Set-Val 'FIREWALL_PROXY_RESTRITA' $(if ($cProxyFw.Checked) { '1' } else { '0' })
    Set-Val 'PORTA_AGENTES' $portaAg
    Set-Val 'IPS_GESTAO' ((@(($cGestao.Text -split '[,\s]+') | Where-Object { $_ })) -join ',')
    [IO.File]::WriteAllText($envArq, (($linhas -join "`n") + "`n"), $utf8)
    # vale a última alteração: as chaves desta janela deixam de ser sobrepostas pelo painel
    if ($null -ne $penvAnterior) {
        $resto = @([IO.File]::ReadAllLines($penvArq, $utf8) | Where-Object { -not ($_ -match '^\s*([A-Z_][A-Z0-9_]*)\s*=' -and $CHAVES_JANELA -contains $Matches[1]) })
        [IO.File]::WriteAllText($penvArq, (($resto -join "`n") + "`n"), $utf8)
    }
    # ---- aplica ----
    $bSalvar.Enabled = $false; $bCancelar.Enabled = $false
    $status.Text = 'Aplicando a configuração... (pode levar até 3 minutos se o certificado for emitido)'; $f.Refresh()
    $p = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $Pasta 'proxy\scripts\configurar-windows.ps1')`"", '-Pasta', "`"$Pasta`"")
    while (-not $p.HasExited) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 200 }
    $bSalvar.Enabled = $true; $bCancelar.Enabled = $true
    if ($p.ExitCode -in 0, 2) {
        $status.Text = 'Configuração aplicada.'
        $msg = 'Configuração salva e aplicada.'
        if ($p.ExitCode -eq 2) { $msg += "`n`nAtenção: o Firewall do Windows está desligado. Ligue-o em Painel de Controle > Firewall do Windows Defender, senão a proteção pode ser contornada." }
        $pend = Join-Path $Pasta 'logs\certificado-pendente.txt'
        if (Test-Path $pend) { $msg += "`n`n" + [IO.File]::ReadAllText($pend) }
        Show-Aviso $msg 'Information'
        $script:penv = @{}   # o painel.env já não sobrepõe as chaves desta janela
        $script:zonasAtual = Get-Val 'ESUS_ZONAS' ''
        $script:portaAgAtual = Get-Val 'PORTA_AGENTES' '8443'
    } else {
        [IO.File]::WriteAllText($envArq, $anterior, $utf8)
        if ($null -ne $penvAnterior) { [IO.File]::WriteAllText($penvArq, $penvAnterior, $utf8) }
        $status.Text = 'A aplicação falhou: a configuração anterior foi mantida.'
        Show-Aviso "A configuração NÃO pôde ser aplicada e a anterior foi mantida (nada mudou).`n`nVeja o motivo em:`n$(Join-Path $Pasta 'logs\instalacao.log')" 'Error'
    }
}
$bSalvar.Add_Click($acaoSalvar)
if ($TesteIps) { $cIps.Text = $TesteIps; & $acaoSalvar; exit 0 }
if ($SoMontar) { "janela montada: $($painel.Controls.Count) controles; IPs='$($cIps.Text)' local=$($cLocal.Checked) ($txtLocal) dominio='$($cDom.Text)' email='$($cMail.Text)' zonas=$($cZonas.Checked)"; exit 0 }
[void]$f.ShowDialog()
