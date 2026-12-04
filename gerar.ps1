# Gera as configuracoes do nginx (Windows e Linux) a partir de variaveis de
# ambiente ou do arquivo .env.
# Uso:  powershell -ExecutionPolicy Bypass -File .\gerar.ps1 [caminho\.env]
param([string]$EnvFile = (Join-Path $PSScriptRoot '.env'))
$ErrorActionPreference = 'Stop'
$T = Join-Path $PSScriptRoot 'templates'
$Saida = Join-Path $PSScriptRoot 'saida'

# ---- leitura: variavel de ambiente > painel.env > .env > padrao -----------
# painel.env: a configuracao feita pelo painel administrativo (ao lado do .env). Vale por
# cima do .env e continua valendo com o painel desligado (PAINEL=0).
$arquivo = @{}
$painelEnv = $env:AR_PAINEL_ENV
if (-not $painelEnv) { $painelEnv = Join-Path (Split-Path -Parent ([IO.Path]::GetFullPath($EnvFile))) 'painel.env' }
foreach ($arqEnv in @($EnvFile, $painelEnv)) {
    if (-not (Test-Path $arqEnv)) { continue }
    foreach ($linha in Get-Content $arqEnv -Encoding UTF8) {
        if ($linha -match '^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$') { $arquivo[$Matches[1]] = $Matches[2].Trim().Trim('"') }
    }
}
if (Test-Path $painelEnv) { Write-Host "Configuracao do painel: $painelEnv (vale por cima do .env)" }
function Get-Valor([string]$nome, [string]$padrao = '') {
    $v = [Environment]::GetEnvironmentVariable($nome)
    if ([string]::IsNullOrEmpty($v)) { $v = $arquivo[$nome] }
    if ([string]::IsNullOrEmpty($v)) { $v = $padrao }
    return [string]$v
}
function Stop-Erro([string]$m) { throw "ERRO: $m" }
function Assert-Formato([string]$nome, [string]$valor, [string]$regex) {
    if ([string]::IsNullOrEmpty($valor)) { Stop-Erro "Defina $nome (variavel de ambiente ou .env)." }
    if ($valor -cnotmatch $regex) { Stop-Erro "Valor invalido em ${nome}: '$valor'" }
}
function Get-Html([string]$t) { return $t.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;') }
function Get-Lista([string]$t) { return @($t -split '[,;\s]+' | Where-Object { $_ }) }
function Read-Modelo([string]$nome) {   # como $(<arquivo) no bash: sem \n no final
    return (Get-Content (Join-Path $T $nome) -Raw -Encoding UTF8).Replace("`r`n", "`n").TrimEnd("`n")
}
function Write-Saida([string]$caminho, [string]$texto, [switch]$Cru) {
    New-Item -ItemType Directory -Force (Split-Path $caminho) | Out-Null
    if (-not $Cru) { $texto = $texto.Replace("`r`n", "`n").TrimEnd("`n") + "`n" }
    [IO.File]::WriteAllText($caminho, $texto, (New-Object Text.UTF8Encoding($false)))
}

$RX_DOM  = '^[A-Za-z0-9.-]+$'
$RX_UPS  = '^https?://[A-Za-z0-9.:\[\]-]+/?$'
$RX_IP   = '^[0-9A-Fa-f:.]+(/[0-9]{1,3})?$'
# versao do Sentinela Lite (o instalador grava, e reconhece atualizacao e downgrade)
$sentinelaVersao = ''; $vArq = Join-Path $PSScriptRoot 'VERSION'; if (Test-Path $vArq) { $sentinelaVersao = ([IO.File]::ReadAllLines($vArq)[0]).Trim() }
$RX_ROTA = '^/[A-Za-z0-9/_.-]+$'
$RX_EMAIL = '^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+\z'
$RX_CAMINHO = '^/[A-Za-z0-9/_.-]+\z'
$RX_ARQ = '^(/|[A-Za-z]:/)[A-Za-z0-9_-][A-Za-z0-9_.-]*(/[A-Za-z0-9_-][A-Za-z0-9_.-]*)*\z'   # certificado proprio: caminho absoluto (/... ou C:/...), sem .., engine:, // nem ; $ aspas

$porta = Get-Valor 'INSPECAO_PORTA' '18089'; Assert-Formato 'INSPECAO_PORTA' $porta '^[0-9]{2,5}$'
$tlsProt = Get-Valor 'TLS_PROTOCOLOS' 'TLSv1.2 TLSv1.3'; Assert-Formato 'TLS_PROTOCOLOS' $tlsProt '^TLSv1.[23]( TLSv1.3)?$'
$leEmail = Get-Valor 'LETSENCRYPT_EMAIL'
# tudo que vai para arquivos lidos como root (letsencrypt.conf, instalar.env) ou para o
# nginx e validado aqui: nada de $( ), aspas, ; ou quebra de linha
if ($leEmail) { Assert-Formato 'LETSENCRYPT_EMAIL' $leEmail $RX_EMAIL }
foreach ($k in 'CONF_DIR', 'WWW_DIR', 'LOG_DIR') { if (Get-Valor $k) { Assert-Formato $k (Get-Valor $k) $RX_CAMINHO } }
function Assert-SemQuebra([string]$n, [string]$v) { if ($v -match "[`r`n]") { Stop-Erro "Valor invalido em ${n}: nao pode ter quebra de linha" } }
Assert-SemQuebra 'ORG_NOME' (Get-Valor 'ORG_NOME')

# ---- endurecimento: tudo desativavel, padrao = mais seguro --------------------
function Get-Liga([string]$n, [string]$p) { $v = Get-Valor $n $p; Assert-Formato $n $v '^[01]$'; if ($v -eq '1') { 'on' } else { 'off' } }
$http2 = Get-Liga 'HTTP2' '0'; $tlsTickets = Get-Liga 'TLS_SESSION_TICKETS' '0'; $tlsEarly = Get-Liga 'TLS_EARLY_DATA' '0'
$lim = @{}
foreach ($k in @(@('LIMITE_REQ_POR_SEGUNDO', '50'), @('LIMITE_REQ_RAJADA', '500'), @('LIMITE_CONEXOES_POR_IP', '300'), @('TEMPO_LIMITE_CLIENTE', '15'))) {
    $v = Get-Valor $k[0] $k[1]; Assert-Formato $k[0] $v '^[0-9]{1,5}$'; $lim[$k[0]] = $v
}
foreach ($k in 'ATUALIZACAO_AUTOMATICA', 'CONFINAR_NGINX', 'BLOQUEAR_ACESSO_DIRETO', 'OCULTAR_ERROS_DO_SISTEMA', 'APENAS_DOMINIO') { Assert-Formato $k (Get-Valor $k '1') '^[01]$' }
Assert-Formato 'ESUS_PREPARAR' (Get-Valor 'ESUS_PREPARAR' 'auto') '^(auto|0|1)$'; Assert-Formato 'ESUS_ESCUTAR_LOCAL' (Get-Valor 'ESUS_ESCUTAR_LOCAL' '0') '^[01]$'

# ---- ouvinte dos agentes das UBS e firewall restrito ------------------------------
$ouvinte = Get-Valor 'OUVINTE' '0'; Assert-Formato 'OUVINTE' $ouvinte '^[01]$'
$ouvPorta = Get-Valor 'OUVINTE_PORTA' '18090'; Assert-Formato 'OUVINTE_PORTA' $ouvPorta '^[0-9]{2,5}$'
Assert-Formato 'AGENTE_EXPIRA' (Get-Valor 'AGENTE_EXPIRA' '1800') '^[0-9]{2,6}$'
Assert-Formato 'AUTOBLOQUEIO' (Get-Valor 'AUTOBLOQUEIO' '1') '^[01]$'
Assert-Formato 'AUTOBLOQUEIO_LIMITE' (Get-Valor 'AUTOBLOQUEIO_LIMITE' '20') '^([5-9]|[1-9][0-9]{1,2}|1000)$'
Assert-Formato 'AUTOBLOQUEIO_HORAS' (Get-Valor 'AUTOBLOQUEIO_HORAS' '24') '^([0-9]{1,3}|[1-7][0-9]{3}|8[0-6][0-9]{2}|87[0-5][0-9]|8760)$'
Assert-Formato 'FIREWALL_RESTRITO' (Get-Valor 'FIREWALL_RESTRITO' '0') '^[01]$'
Assert-Formato 'PORTAS_PUBLICAS' (Get-Valor 'PORTAS_PUBLICAS' '80,443') '^[0-9]{1,5}(,[0-9]{1,5})*$'
foreach ($ip in Get-Lista (Get-Valor 'IPS_GESTAO')) { Assert-Formato 'IPS_GESTAO' $ip $RX_IP }
# FIREWALL_PROXY_RESTRITA=1: a proxy (80/443) tambem fecha no firewall; so redes confiaveis e
# unidades com agente ativo chegam. O sinal dos agentes passa a ir pela PORTA_AGENTES.
$proxyRestrita = Get-Valor 'FIREWALL_PROXY_RESTRITA' '0'; Assert-Formato 'FIREWALL_PROXY_RESTRITA' $proxyRestrita '^[01]$'
$portaAgentes = Get-Valor 'PORTA_AGENTES' '8443'; Assert-Formato 'PORTA_AGENTES' $portaAgentes '^[1-9][0-9]{1,4}$'
if ([int]$portaAgentes -gt 65535) { Stop-Erro "PORTA_AGENTES invalida: $portaAgentes (a maior porta e 65535)." }
if ($proxyRestrita -eq '1') {
    if ((Get-Valor 'FIREWALL_RESTRITO' '0') -ne '1') { Stop-Erro 'FIREWALL_PROXY_RESTRITA=1 exige FIREWALL_RESTRITO=1 (e IPS_GESTAO).' }
    # pela Cloudflare as conexoes chegam dos IPs dela, nao das unidades: o firewall barraria todos
    if ((Get-Valor 'USAR_CLOUDFLARE' '0') -eq '1') { Stop-Erro 'FIREWALL_PROXY_RESTRITA=1 nao funciona com USAR_CLOUDFLARE=1 (o firewall veria so os IPs da Cloudflare).' }
    if ($portaAgentes -in @('80', '443', $ouvPorta, $porta)) { Stop-Erro "PORTA_AGENTES nao pode ser $portaAgentes (use outra, ex.: 8443)." }
}
# ---- painel administrativo (PAINEL=1): servico em 127.0.0.1 e, com PAINEL_DOMINIO, pelo nginx
$RX_DOM_ESTRITO = '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z'
$painel = Get-Valor 'PAINEL' '0'; Assert-Formato 'PAINEL' $painel '^[01]$'
$painelPorta = Get-Valor 'PAINEL_PORTA' '18091'; Assert-Formato 'PAINEL_PORTA' $painelPorta '^[1-9][0-9]{3,4}$'
if ([int]$painelPorta -gt 65535) { Stop-Erro ("PAINEL_PORTA inv" + [char]0xE1 + "lida: $painelPorta (a maior porta " + [char]0xE9 + " 65535).") }
if ($painel -eq '1' -and $painelPorta -in @($ouvPorta, $porta)) { Stop-Erro ("PAINEL_PORTA n" + [char]0xE3 + "o pode ser $painelPorta (j" + [char]0xE1 + " " + [char]0xE9 + " a porta do ouvinte ou da inspe" + [char]0xE7 + [char]0xE3 + "o).") }
$painelPortaRede = Get-Valor 'PAINEL_PORTA_REDE' '8090'; Assert-Formato 'PAINEL_PORTA_REDE' $painelPortaRede '^[1-9][0-9]{3,4}$'
if ([int]$painelPortaRede -gt 65535) { Stop-Erro ("PAINEL_PORTA_REDE inv" + [char]0xE1 + "lida: $painelPortaRede (a maior porta " + [char]0xE9 + " 65535).") }
if ($painel -eq '1' -and $painelPortaRede -in @($painelPorta, $ouvPorta, $porta, $portaAgentes)) { Stop-Erro ("PAINEL_PORTA_REDE n" + [char]0xE3 + "o pode ser $painelPortaRede (j" + [char]0xE1 + " " + [char]0xE9 + " usada pela proxy).") }
$painelDom = (Get-Valor 'PAINEL_DOMINIO').ToLower(); if ($painelDom) { Assert-Formato 'PAINEL_DOMINIO' $painelDom $RX_DOM_ESTRITO }
$painelExterno = Get-Valor 'PAINEL_EXTERNO' '0'; Assert-Formato 'PAINEL_EXTERNO' $painelExterno '^[01]$'
$painelSsl = Get-Valor 'PAINEL_SSL' 'letsencrypt'; Assert-Formato 'PAINEL_SSL' $painelSsl '^(letsencrypt|arquivo)$'
Assert-Formato 'PAINEL_2FA' (Get-Valor 'PAINEL_2FA' '0') '^[01]$'
Assert-Formato 'PAINEL_SESSAO_MIN' (Get-Valor 'PAINEL_SESSAO_MIN' '15') '^[0-9]{1,3}$'
if (Get-Valor 'PAINEL_IPINFO_TOKEN') { Assert-Formato 'PAINEL_IPINFO_TOKEN' (Get-Valor 'PAINEL_IPINFO_TOKEN') '^[A-Za-z0-9]{6,64}$' }
$ouvZona = '# ouvinte dos agentes das UBS desativado (OUVINTE=0)'; $ouvLoc = ''; $ouvExc = ''
if ($ouvinte -eq '1') {
    $ouvZona = "# --- Ouvinte dos agentes das UBS (OUVINTE=1) ---------------------`nlimit_req_zone `$binary_remote_addr zone=ar_sinal:1m rate=30r/m;"
    $ouvLoc = (Read-Modelo 'ouvinte.loc.template').Replace('{{OUVINTE_PORTA}}', $ouvPorta) + "`n"
    # so com o ouvinte ligado: sem ele, a excecao deixaria /__ar/* chegar ao sistema
    $ouvExc = (Read-Modelo 'ouvinte-excecao.template') + "`n"
}
$agSrv = ''; $agPadrao = ''   # servidor da porta dos agentes (proxy fechada no firewall + ouvinte)
if ($proxyRestrita -eq '1' -and $ouvinte -eq '1') {
    $agSrv = (Read-Modelo 'porta-agentes.conf.template').Replace('{{OUVINTE_LOC}}', $ouvLoc).Replace('{{PORTA_AGENTES}}', $portaAgentes)
    $agPadrao = (Read-Modelo 'porta-agentes-padrao.conf.template').Replace('{{PORTA_AGENTES}}', $portaAgentes)
}
$zonas = '# --- Limites por IP (a rede interna nunca e limitada) ----------------'; $limites = ''
if ($lim['LIMITE_REQ_POR_SEGUNDO'] -ne '0' -or $lim['LIMITE_CONEXOES_POR_IP'] -ne '0') {
    $zonas += "`nmap `$ar_interna `$ar_limite_chave {`n    default `$binary_remote_addr;`n    1       `"`";`n}`nlimit_req_status  429;`nlimit_conn_status 429;"
}
if ($lim['LIMITE_REQ_POR_SEGUNDO'] -ne '0') {
    $zonas += "`nlimit_req_zone  `$ar_limite_chave zone=ar_req:10m rate=$($lim['LIMITE_REQ_POR_SEGUNDO'])r/s;"
    $limites += "`n    limit_req  zone=ar_req burst=$($lim['LIMITE_REQ_RAJADA']) nodelay;   # LIMITE_REQ_POR_SEGUNDO / LIMITE_REQ_RAJADA"
} else { $zonas += "`n# limite de requisicoes desativado (LIMITE_REQ_POR_SEGUNDO=0)" }
if ($lim['LIMITE_CONEXOES_POR_IP'] -ne '0') {
    $zonas += "`nlimit_conn_zone `$ar_limite_chave zone=ar_conn:10m;"
    $limites += "`n    limit_conn ar_conn $($lim['LIMITE_CONEXOES_POR_IP']);   # LIMITE_CONEXOES_POR_IP"
} else { $zonas += "`n# limite de conexoes desativado (LIMITE_CONEXOES_POR_IP=0)" }
if ($lim['TEMPO_LIMITE_CLIENTE'] -ne '0') {
    $limites += "`n    client_header_timeout $($lim['TEMPO_LIMITE_CLIENTE'])s;   # TEMPO_LIMITE_CLIENTE: corta conexoes lentas"
    $limites += "`n    client_body_timeout   $($lim['TEMPO_LIMITE_CLIENTE'])s;"
}

# ---- IPs liberados e Cloudflare --------------------------------------------
$geo = "127.0.0.1 1;`n::1 1;"   # o proprio servidor (localhost em IPv6 tambem)
foreach ($ip in Get-Lista (Get-Valor 'IPS_LIBERADOS')) {
    Assert-Formato 'IPS_LIBERADOS' $ip $RX_IP
    if ($ip -ne '127.0.0.1' -and $ip -ne '::1') { $geo += "`n$ip 1;" }
}
if ($geo -eq "127.0.0.1 1;`n::1 1;" -and $painel -ne '1') { Stop-Erro 'Defina IPS_LIBERADOS (IP publico da rede interna).' }

# ---- clientes: varios municipios/empresas isolados no mesmo servidor ----------------
# Cada cliente tem rede interna propria (<C>_IPS_LIBERADOS, somada a IPS_LIBERADOS geral)
# e lista de bloqueio propria (listas/bloqueados-<C>.conf, somada a geral). As zonas do
# cliente se chamam <C>__<ZONA>; TODAS num sistema do cliente = so as zonas dele.
$clientes = @(Get-Lista (Get-Valor 'CLIENTES').ToUpper())
$cliOk = @{}
foreach ($C in $clientes) {
    Assert-Formato 'CLIENTES' $C '^[A-Z][A-Z0-9]{1,11}\z'
    if ($cliOk.ContainsKey($C)) { Stop-Erro "CLIENTES repete $C." }
    $cliOk[$C] = 1
    Assert-SemQuebra "${C}_NOME" (Get-Valor "${C}_NOME")
    foreach ($ip in Get-Lista (Get-Valor "${C}_IPS_LIBERADOS")) { Assert-Formato "${C}_IPS_LIBERADOS" $ip $RX_IP }
}

# ---- bloqueio por pais (GEOBLOQUEIO=1): so os paises de GEO_PAISES chegam aos sistemas --
$geoBloqueio = Get-Valor 'GEOBLOQUEIO' '0'; Assert-Formato 'GEOBLOQUEIO' $geoBloqueio '^[01]$'
$geoPaises = (Get-Valor 'GEO_PAISES' 'BR').ToUpper().Replace(' ', ''); Assert-Formato 'GEO_PAISES' $geoPaises '^[A-Z]{2}(,[A-Z]{2})*\z'

$realIp = '# Cloudflare desativada (USAR_CLOUDFLARE=0)'
if ((Get-Valor 'USAR_CLOUDFLARE' '0') -eq '1') {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $realIp = 'real_ip_header CF-Connecting-IP;'
    # API oficial da Cloudflare para programas (a pagina www.cloudflare.com/ips-* as vezes
    # recusa programas com 403); ate 3 tentativas
    $cf = $null
    for ($tentativaCf = 1; $tentativaCf -le 3 -and -not $cf; $tentativaCf++) {   # nao use $t: ja e a pasta dos templates ($T)
        try { $cf = ((Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'https://api.cloudflare.com/client/v4/ips').Content | ConvertFrom-Json).result } catch { Start-Sleep 3 }
    }
    $faixas = @($cf.ipv4_cidrs) + @($cf.ipv6_cidrs) | Where-Object { $_ }
    if (-not $faixas) { Stop-Erro 'Nao consegui obter as faixas de IP da Cloudflare (api.cloudflare.com/client/v4/ips). Confira a internet e tente de novo.' }
    foreach ($f in $faixas) { $realIp += "`nset_real_ip_from $f;" }
}

# ---- pagina de bloqueio -----------------------------------------------------
$rodape = ''
if (Get-Valor 'ORG_NOME')    { $rodape += "`n  <div class=`"a`">$(Get-Html (Get-Valor 'ORG_NOME'))</div>" }
if (Get-Valor 'ORG_SETOR')   { $rodape += "`n  <div class=`"b`">$(Get-Html (Get-Valor 'ORG_SETOR'))</div>" }
if (Get-Valor 'RESPONSAVEL') { $rodape += "`n  <div>Desenvolvimento e responsabilidade t&eacute;cnica:<br>$(Get-Html (Get-Valor 'RESPONSAVEL'))</div>" }
if ($rodape) { $rodape = "<footer>$rodape`n</footer>" }
$subPadrao = 'Acesso restrito aos sistemas internos da institui' + [char]0xE7 + [char]0xE3 + 'o'
$pagina = (Read-Modelo '404.html.template').
    Replace('{{TITULO}}', (Get-Html (Get-Valor 'TITULO' 'Acesso restrito'))).
    Replace('{{SUBTITULO}}', (Get-Html (Get-Valor 'SUBTITULO' $subPadrao))).
    Replace('{{RODAPE}}', $rodape)
# Sem SSI: a pagina inteira vai num "return" e o codigo/ID entram como variaveis.
# Dentro das aspas do nginx, \ ' e $ tem significado: viram entidades HTML.
$pagina = $pagina.Replace('\', '&#92;').Replace("'", '&#39;').Replace('$', '&#36;').Replace('{{AR_ID}}', '$ar_id').Replace('{{STATUS}}', '$status')
$tam = (New-Object Text.UTF8Encoding($false)).GetByteCount($pagina)
if ($tam -gt 3800) { Stop-Erro "Pagina de bloqueio grande demais ($tam bytes; max. 3800, limite do nginx). Encurte TITULO/SUBTITULO/ORG_*/RESPONSAVEL." }
$erroPaginas = (Read-Modelo 'erro-paginas.conf.template').Replace('{{PAGINA}}', $pagina)
$errosSistema = ''
if ((Get-Valor 'OCULTAR_ERROS_DO_SISTEMA' '1') -eq '1') { $errosSistema = "`n" + (Read-Modelo 'erros-sistema.conf.template') }

# ---- certificado PROVISORIO (so para o nginx subir ate o Let's Encrypt emitir) --
$openssl = $null
$c = Get-Command openssl -ErrorAction SilentlyContinue
if ($c) { $openssl = $c.Source }
if (-not $openssl) {
    foreach ($p in "$env:ProgramFiles\Git\mingw64\bin\openssl.exe", "$env:ProgramFiles\Git\usr\bin\openssl.exe") { if (Test-Path $p) { $openssl = $p; break } }
}
# Sem openssl (ex.: maquina sem Git for Windows): gera com o .NET Framework 4.7.2+
# (CertificateRequest), chave RSA 2048 exportada em PEM PKCS#1 para o nginx.
$certDotNet = @'
using System; using System.Collections.Generic; using System.Text;
using System.Security.Cryptography; using System.Security.Cryptography.X509Certificates;
public static class ArCertificado {
    static byte[] Tam(int n) {
        if (n < 128) return new byte[] { (byte)n };
        var l = new List<byte>(); while (n > 0) { l.Insert(0, (byte)(n & 255)); n >>= 8; }
        l.Insert(0, (byte)(0x80 | l.Count)); return l.ToArray();
    }
    static byte[] Inteiro(byte[] v) {
        int i = 0; while (i < v.Length - 1 && v[i] == 0) i++;
        var b = new List<byte>(); if ((v[i] & 0x80) != 0) b.Add(0);
        for (; i < v.Length; i++) b.Add(v[i]);
        var r = new List<byte> { 0x02 }; r.AddRange(Tam(b.Count)); r.AddRange(b); return r.ToArray();
    }
    static string Pem(string tipo, byte[] d) {
        string b = Convert.ToBase64String(d); var s = new StringBuilder("-----BEGIN " + tipo + "-----\n");
        for (int i = 0; i < b.Length; i += 64) s.Append(b.Substring(i, Math.Min(64, b.Length - i))).Append('\n');
        return s.Append("-----END " + tipo + "-----\n").ToString();
    }
    public static string[] Gerar(string dominio, int dias) {
        using (var rsa = new RSACryptoServiceProvider(2048)) {
            var req = new CertificateRequest("CN=" + dominio, rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            var san = new SubjectAlternativeNameBuilder(); san.AddDnsName(dominio);
            req.CertificateExtensions.Add(san.Build());
            req.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, false));
            var c = req.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(dias));
            var p = rsa.ExportParameters(true);
            var corpo = new List<byte>(); corpo.AddRange(Inteiro(new byte[] { 0 }));
            foreach (var x in new[] { p.Modulus, p.Exponent, p.D, p.P, p.Q, p.DP, p.DQ, p.InverseQ }) corpo.AddRange(Inteiro(x));
            var der = new List<byte> { 0x30 }; der.AddRange(Tam(corpo.Count)); der.AddRange(corpo);
            return new[] { Pem("CERTIFICATE", c.RawData), Pem("RSA PRIVATE KEY", der.ToArray()) };
        }
    }
}
'@
function New-AutoassinadoDotNet([string]$dom, [string]$cert, [string]$key) {
    if (-not ('ArCertificado' -as [type])) { Add-Type -TypeDefinition $certDotNet -ReferencedAssemblies System.Core, System.Security }
    $par = [ArCertificado]::Gerar($dom, 825)
    New-Item -ItemType Directory -Force (Split-Path $cert), (Split-Path $key) | Out-Null
    Write-Saida $cert $par[0] -Cru; Write-Saida $key $par[1] -Cru
}
function New-Autoassinado([string]$dom, [string]$cert, [string]$key) {
    if ((Test-Path $cert) -and (Test-Path $key) -and (Get-Item $cert).Length -gt 0) { return }
    if (-not $openssl) {
        try { New-AutoassinadoDotNet $dom $cert $key; return }
        catch { Write-Warning "openssl nao encontrado e o .NET nao gerou o certificado ($($_.Exception.Message)); crie $cert e $key manualmente."; return }
    }
    New-Item -ItemType Directory -Force (Split-Path $cert), (Split-Path $key) | Out-Null
    # PowerShell 5.1: stderr de programa nativo vira erro com 'Stop'; decide pelo codigo de saida
    $ErrorActionPreference = 'Continue'
    $saidaOpenssl = (& $openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj "/CN=$dom" -addext "subjectAltName=DNS:$dom" -keyout $key -out $cert 2>&1 | Out-String)
    $codigo = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($codigo -ne 0) { Stop-Erro "openssl: $saidaOpenssl" }
}

# ---- geracao por plataforma -------------------------------------------------
function New-Alvo([string]$alvo) {
    if ($alvo -eq 'linux') {
        $base = Join-Path $Saida 'linux'; $confDir = Get-Valor 'CONF_DIR' '/etc/nginx/acesso-restrito'
        $www = Get-Valor 'WWW_DIR' '/var/www/acesso-restrito'
        $acmeRoot = "$www/acme"; $logDir = Get-Valor 'LOG_DIR' '/var/log/nginx'
        $sslRef = "$confDir/ssl"; $sslOut = "$base\acesso-restrito\ssl"; $cfgOut = "$base\acesso-restrito"
        Write-Saida "$base\www\acme\.well-known\acme-challenge\.mantido" ''
        Write-Saida "$base\conf.d\acesso-restrito.conf" "# GERADO - inclui a proxy de acesso restrito no contexto http`ninclude $confDir/comum.conf;`ninclude $confDir/apenas-dominio.conf;`ninclude $confDir/sistemas/*.conf;`ninclude $confDir/painel/*.conf;"
    } else {
        $base = Join-Path $Saida 'windows'; $confDir = 'acesso-restrito'; $acmeRoot = 'html/acme'; $logDir = 'logs'
        $sslRef = '../ssl'; $sslOut = "$base\ssl"; $cfgOut = "$base\conf\acesso-restrito"
        Write-Saida "$base\html\acme\.well-known\acme-challenge\.mantido" ''
        Write-Saida "$base\conf\nginx.conf" (Read-Modelo 'nginx-windows.conf.template')
        foreach ($f in 'recarregar-nginx.bat', 'acesso-restrito.bat') { Copy-Item (Join-Path $PSScriptRoot "scripts\$f") "$base\$f" -Force }
    }
    if (Test-Path "$cfgOut\sistemas") { Remove-Item -Recurse -Force "$cfgOut\sistemas" }

    # clientes: rede interna e lista de bloqueio de cada um
    if (Test-Path "$cfgOut\clientes") { Remove-Item -Recurse -Force "$cfgOut\clientes" }
    $cliBloco = ''
    foreach ($C in $clientes) {
        $cm = $C.ToLower()
        $ips = "# rede interna do cliente $C (${C}_IPS_LIBERADOS) - GERADO, ajuste o .env"
        foreach ($ip in Get-Lista (Get-Valor "${C}_IPS_LIBERADOS")) { $ips += "`n$ip 1;" }
        Write-Saida "$cfgOut\clientes\$cm-ips.conf" $ips
        Write-Saida "$cfgOut\listas\bloqueados-$C.conf" (Read-Modelo 'bloqueados.conf.template')
        $cb = (Read-Modelo 'cliente.conf.template').Replace('{{CLIENTE}}', $C).Replace('{{C}}', $cm).Replace('{{NOME}}', (Get-Valor "${C}_NOME" $C)).Replace('{{CONF_DIR}}', $confDir)
        if ($cliBloco) { $cliBloco += "`n`n" }
        $cliBloco += $cb
    }
    if (-not $cliBloco) { $cliBloco = '# sem clientes (CLIENTES vazio): a rede interna e os bloqueios valem para todos os sistemas' }
    if ($geoBloqueio -eq '1') {
        $geoBloco = "# --- Bloqueio por pa" + [char]0xED + "s (GEOBLOQUEIO=1): permitidos $geoPaises; o resto n" + [char]0xE3 + "o chega aos sistemas`ngeo `$ar_pais_ok {`n    default 0;`n    include $confDir/listas/paises-permitidos.conf;   # atualizada todo dia (geo-paises)`n}"
    } else {
        $geoBloco = "# bloqueio por pa" + [char]0xED + "s desligado (GEOBLOQUEIO=0)`ngeo `$ar_pais_ok { default 1; }"
    }
    Write-Saida "$cfgOut\comum.conf" ((Read-Modelo 'comum.conf.template').Replace('{{CONF_DIR}}', $confDir).Replace('{{INSPECAO_PORTA}}', $porta).Replace('{{CLIENTES}}', $cliBloco).Replace('{{GEO}}', $geoBloco).Replace('{{LIMITES_ZONAS}}', $zonas).Replace('{{OUVINTE_ZONA}}', $ouvZona))
    Write-Saida "$cfgOut\erro-paginas.conf" $erroPaginas
    # listas iniciais (vazias): o instalador so copia se ainda nao existirem
    Write-Saida "$cfgOut\listas\zonas.conf" (Read-Modelo 'zonas.conf.template')
    Write-Saida "$cfgOut\listas\bloqueados.conf" (Read-Modelo 'bloqueados.conf.template')
    Write-Saida "$cfgOut\listas\zonas-dinamicas.conf" (Read-Modelo 'zonas-dinamicas.conf.template')
    Write-Saida "$cfgOut\listas\agentes.conf" (Read-Modelo 'agentes.conf.template')
    Write-Saida "$cfgOut\listas\paises-permitidos.conf" (Read-Modelo 'paises-permitidos.conf.template')
    Write-Saida "$cfgOut\proxy-comum.conf" (Read-Modelo 'proxy-comum.conf.template')
    Write-Saida "$cfgOut\ips-liberados.conf" $geo
    Write-Saida "$cfgOut\real-ip.conf" $realIp

    $leLista = @(); $guardas = 0; $ativos = 0; $portas = @(); $portasSis = @(); $domsSis = @()
    New-Item -ItemType Directory -Force (Join-Path $cfgOut 'sistemas') | Out-Null   # existe mesmo sem nenhum sistema
    foreach ($P in Get-Lista (Get-Valor 'SISTEMAS' 'ESUS,SAIS')) {
        Assert-Formato 'SISTEMAS' $P '^[A-Z][A-Z0-9_]*$'
        if ((Get-Valor "${P}_ATIVO" '0') -ne '1') { if ($alvo -eq 'linux') { Write-Host "  - ${P}: inativo" }; continue }
        $ativos++
        $nome = Get-Valor "${P}_NOME" $P; $dom = Get-Valor "${P}_DOMINIO"; $ups = Get-Valor "${P}_UPSTREAM"
        $modo = Get-Valor "${P}_SSL" 'letsencrypt'; Assert-SemQuebra "${P}_NOME" $nome
        Assert-Formato "${P}_DOMINIO" $dom $RX_DOM; Assert-Formato "${P}_UPSTREAM" $ups $RX_UPS; $ups = $ups.TrimEnd('/'); $domsSis += $dom
        # porta interna local (ex.: e-SUS :8080) -> bloqueada para acesso direto de fora
        $hp = $ups -replace '^https?://', ''
        $i = $hp.LastIndexOf(':')
        if ($i -ge 0 -and $hp.Substring($i + 1) -match '^\d+$') { $h = $hp.Substring(0, $i); $pt = $hp.Substring($i + 1) }
        else { $h = $hp; $pt = $(if ($ups -like 'https:*') { '443' } else { '80' }) }
        if ($h -in @('127.0.0.1', 'localhost', '[::1]')) {
            # nunca publicar as portas internas da propria proxy (o painel confiaria nos cabecalhos do cliente)
            if ($pt -in @((Get-Valor 'PAINEL_PORTA' '18091'), $ouvPorta, $porta)) {
                Stop-Erro "${P}_UPSTREAM aponta para a porta $pt, interna da proxy (painel, ouvinte ou inspecao): nao permitido."
            }
            $portas += [int]$pt
        }
        switch ($modo) {
            'autoassinado' {   # nao e mais aceito: o navegador avisaria "nao seguro" a todos
                Stop-Erro "${P}_SSL=autoassinado nao e mais aceito (o navegador mostra 'nao seguro'). Use ${P}_SSL=letsencrypt (padrao) ou ${P}_SSL=arquivo (certificado valido proprio)."
            }
            'letsencrypt' {
                if (-not $leEmail) { Stop-Erro "Defina LETSENCRYPT_EMAIL (${P}_SSL=letsencrypt)." }
                $leLista += $dom
                if ($alvo -eq 'windows') {   # nomes gerados pelo win-acme (pemfiles)
                    $cert = "$sslRef/$dom/$dom-chain.pem"; $key = "$sslRef/$dom/$dom-key.pem"
                    New-Autoassinado $dom "$sslOut\$dom\$dom-chain.pem" "$sslOut\$dom\$dom-key.pem"
                } else {
                    $cert = "$sslRef/$dom/fullchain.pem"; $key = "$sslRef/$dom/privkey.pem"
                    New-Autoassinado $dom "$sslOut\$dom\fullchain.pem" "$sslOut\$dom\privkey.pem"
                }
            }
            'arquivo' {
                $cert = Get-Valor "${P}_SSL_CERT"; $key = Get-Valor "${P}_SSL_KEY"
                if (-not $cert -or -not $key) { Stop-Erro "Defina ${P}_SSL_CERT e ${P}_SSL_KEY (modo arquivo)." }
                Assert-Formato "${P}_SSL_CERT" $cert $RX_ARQ; Assert-Formato "${P}_SSL_KEY" $key $RX_ARQ
            }
            default { Stop-Erro "${P}_SSL deve ser letsencrypt (padrao) ou arquivo." }
        }

        # cliente (isolamento) e porta externa
        $cli = (Get-Valor "${P}_CLIENTE").ToUpper()
        if ($cli) {
            if (-not $cliOk.ContainsKey($cli)) { Stop-Erro "${P}_CLIENTE=$cli nao esta em CLIENTES." }
            $bloq = '$ar_bloq_' + $cli.ToLower(); $interna = '$rede_interna_' + $cli.ToLower()
        } else { $bloq = '$ar_bloqueado'; $interna = '$rede_interna' }
        $portaSis = Get-Valor "${P}_PORTA" '443'; Assert-Formato "${P}_PORTA" $portaSis '^[1-9][0-9]{1,4}$'
        $portaUrl = ''
        if ($portaSis -ne '443') {
            if ([int]$portaSis -lt 1024 -or [int]$portaSis -gt 65535) { Stop-Erro "${P}_PORTA=${portaSis}: use 443 ou uma porta de 1024 a 65535." }
            if ($portaSis -in @($ouvPorta, $porta)) { Stop-Erro "${P}_PORTA nao pode ser $portaSis (porta interna da proxy)." }
            if ($agPadrao -and $portaSis -eq $portaAgentes) { Stop-Erro "${P}_PORTA nao pode ser $portaSis (e a PORTA_AGENTES)." }
            $portaUrl = ":$portaSis"
        }
        $portasSis += [int]$portaSis

        # tamanho maximo de um envio (upload): padrao 50m. O e-SUS PEC recusa anexo de 5 MB ou mais
        # e cada ficha do Territorio tem poucos KB; 50m sobra para importacoes (zip de fichas, CNES).
        $envio = (Get-Valor "${P}_LIMITE_ENVIO" '50m').ToLower()
        Assert-Formato "${P}_LIMITE_ENVIO" $envio '^[1-9][0-9]{0,4}[mg]$'
        if ($alvo -eq 'linux' -and $envio.EndsWith('m') -and [int]$envio.TrimEnd('m') -lt 6) {
            Write-Warning "${P}_LIMITE_ENVIO=${envio}: o e-SUS PEC aceita anexo de exame de ate 5 MB; abaixo de 6m esse envio pode falhar."
        }

        $rotas = ''
        foreach ($r in Get-Lista (Get-Valor "${P}_ROTAS_RESTRITAS")) {
            Assert-Formato "${P}_ROTAS_RESTRITAS" $r $RX_ROTA
            $r = $r.TrimEnd('/'); $rx = $r.Replace('.', '\.')
            $rotas += (Read-Modelo 'rota-restrita.conf.template').Replace('{{ROTA_REGEX}}', $rx) + "`n`n"
        }
        $guarda = ''; $inspecao = ''
        if ((Get-Valor "${P}_PROTEGER_GRAPHQL_RESET" '0') -eq '1') {
            $guardas++; if ($guardas -gt 1) { Stop-Erro 'So um sistema pode usar *_PROTEGER_GRAPHQL_RESET=1.' }
            $guarda = (Read-Modelo 'graphql-guarda.conf.template') + "`n"
            $inspecao = Read-Modelo 'servidor-inspecao.conf.template'
        }
        # Zonas de seguranca: <P>_ZONAS vazio = livre; TODAS = qualquer zona; ou lista.
        $zonas = (Get-Valor "${P}_ZONAS").ToUpper().Replace(' ', '')
        if (-not $zonas) {
            $zm = (Read-Modelo 'zonas-livre.map.template').Replace('{{P}}', $P)
        } else {
            if ($zonas -eq 'TODAS') {
                if ($cli) { $rxz = "${cli}__[A-Z0-9_]+" }                     # so as zonas do cliente
                elseif ($clientes.Count) { $rxz = '(?![A-Z0-9_]*__)[A-Z0-9_]+' }   # zonas sem cliente
                else { $rxz = '[A-Z0-9_]+' }
            } else {
                $itensZ = @()
                foreach ($z in Get-Lista $zonas) {
                    if ($cli) {
                        if ($z.Contains('__')) {
                            if ($z.Substring(0, $z.IndexOf('__')) -ne $cli) { Stop-Erro "${P}_ZONAS: a zona $z e de outro cliente (o sistema $P e do cliente $cli)." }
                        } else { $z = "${cli}__$z" }
                    } elseif ($z.Contains('__')) { Stop-Erro "${P}_ZONAS: a zona $z e de um cliente, e o sistema $P nao tem ${P}_CLIENTE." }
                    Assert-Formato "${P}_ZONAS" $z '^[A-Z][A-Z0-9_]{1,30}$'
                    $itensZ += $z
                }
                if (-not $itensZ.Count) { Stop-Erro "${P}_ZONAS invalido: '$zonas' nao contem nenhuma zona." }
                $zonas = $itensZ -join ','
                $rxz = '(?:' + ($itensZ -join '|') + ')'
            }
            $zm = (Read-Modelo 'zonas-restrito.map.template').Replace('{{P}}', $P).Replace('{{ZONAS_TEXTO}}', $zonas.Replace(',', ', ')).
                Replace('{{ZONAS}}', $zonas).Replace('{{RX}}', $rxz)
        }
        $c = (Read-Modelo 'sistema.conf.template').Replace('{{ZONAS_MAP}}', $zm).Replace('{{OUVINTE_LOC}}', $ouvLoc).Replace('{{OUVINTE_EXCECAO}}', $ouvExc).
            Replace('{{ROTAS_RESTRITAS}}', $rotas).Replace('{{GRAPHQL_GUARDA}}', $guarda).
            Replace('{{SERVIDOR_INSPECAO}}', $inspecao).Replace('{{LIMITES}}', $limites).Replace('{{ERROS_SISTEMA}}', $errosSistema).
            Replace('{{SERVIDOR_AGENTES}}', $agSrv)
        $map = [ordered]@{ ACME_ROOT = $acmeRoot; NOME = $nome; DOMINIO = $dom; UPSTREAM = $ups; SSL_CERT = $cert; SSL_KEY = $key
                           CONF_DIR = $confDir; LOG_DIR = $logDir; INSPECAO_PORTA = $porta; TLS_PROTOCOLOS = $tlsProt
                           HTTP2 = $http2; TLS_SESSION_TICKETS = $tlsTickets; TLS_EARLY_DATA = $tlsEarly; SISTEMA = $P.ToLower()
                           BLOQ = $bloq; INTERNA = $interna; PORTA_URL = $portaUrl; PORTA = $portaSis; CLIENTE = $(if ($cli) { $cli } else { '-' }); LIMITE_ENVIO = $envio }
        foreach ($k in $map.Keys) { $c = $c.Replace("{{$k}}", [string]$map[$k]) }
        Write-Saida "$cfgOut\sistemas\$($P.ToLower()).conf" $c
        if ($alvo -eq 'linux') {
            $rr = Get-Valor "${P}_ROTAS_RESTRITAS" 'nenhuma'; $gq = Get-Valor "${P}_PROTEGER_GRAPHQL_RESET" '0'
            Write-Host "  + ${P}: $nome  https://$dom$portaUrl -> $ups  (ssl=$modo, rotas restritas: $rr, graphql-reset=$gq$(if ($cli) { ", cliente: $cli" }))"
        }
    }
    # sem sistema ativo so com o painel ligado: instalacao nova, os sistemas entram pelo assistente do painel
    if ($ativos -eq 0 -and $painel -ne '1') { Stop-Erro 'Nenhum sistema ativo (defina <SISTEMA>_ATIVO=1 ou ligue o painel, PAINEL=1).' }
    # painel administrativo pelo dominio proprio (PAINEL=1 + PAINEL_DOMINIO)
    if (Test-Path "$cfgOut\painel") { Remove-Item -Recurse -Force "$cfgOut\painel" }
    Write-Saida "$cfgOut\painel-proxy.conf" (Read-Modelo 'painel-proxy.conf.template').Replace('{{CONF_DIR}}', $confDir)
    Write-Saida "$cfgOut\painel-proxy-rede.conf" (Read-Modelo 'painel-proxy-rede.conf.template').Replace('{{CONF_DIR}}', $confDir)
    Write-Saida "$cfgOut\portas-painel.conf" $(if ($painel -eq '1') { $painelPortaRede } else { '' })
    if ($painel -eq '1') {   # painel pela rede interna: HTTP no IP do servidor, so IPS_LIBERADOS
        if ([int]$painelPortaRede -in @($portasSis + $portas)) { Stop-Erro ("PAINEL_PORTA_REDE=$painelPortaRede j" + [char]0xE1 + " " + [char]0xE9 + " a porta de um sistema; use outra.") }
        $pr = (Read-Modelo 'painel-rede.conf.template').Replace('{{PORTA_REDE}}', $painelPortaRede).Replace('{{PAINEL_PORTA}}', $painelPorta).Replace('{{LOG_DIR}}', $logDir).Replace('{{CONF_DIR}}', $confDir)
        Write-Saida "$cfgOut\painel\painel-rede.conf" $pr
        if ($alvo -eq 'linux') { Write-Host "  + PAINEL (rede interna): http://<IP deste servidor>:$painelPortaRede" }
    }
    if ($painel -eq '1' -and $painelDom) {
        if ($painelDom -in $domsSis) { Stop-Erro ("PAINEL_DOMINIO=$painelDom j" + [char]0xE1 + " " + [char]0xE9 + " o dom" + [char]0xED + "nio de um sistema; use um dom" + [char]0xED + "nio s" + [char]0xF3 + " para o painel.") }
        if ($painelSsl -eq 'letsencrypt') {
            if (-not $leEmail) { Stop-Erro 'Defina LETSENCRYPT_EMAIL (PAINEL_SSL=letsencrypt).' }
            $leLista += $painelDom
            if ($alvo -eq 'windows') {
                $pcert = "$sslRef/$painelDom/$painelDom-chain.pem"; $pkey = "$sslRef/$painelDom/$painelDom-key.pem"
                New-Autoassinado $painelDom "$sslOut\$painelDom\$painelDom-chain.pem" "$sslOut\$painelDom\$painelDom-key.pem"
            } else {
                $pcert = "$sslRef/$painelDom/fullchain.pem"; $pkey = "$sslRef/$painelDom/privkey.pem"
                New-Autoassinado $painelDom "$sslOut\$painelDom\fullchain.pem" "$sslOut\$painelDom\privkey.pem"
            }
        } else {
            $pcert = Get-Valor 'PAINEL_SSL_CERT'; $pkey = Get-Valor 'PAINEL_SSL_KEY'
            if (-not $pcert -or -not $pkey) { Stop-Erro 'Defina PAINEL_SSL_CERT e PAINEL_SSL_KEY (PAINEL_SSL=arquivo).' }
            Assert-Formato 'PAINEL_SSL_CERT' $pcert $RX_ARQ; Assert-Formato 'PAINEL_SSL_KEY' $pkey $RX_ARQ
        }
        if ($painelExterno -eq '0') {
            $prest = "    # PAINEL_EXTERNO=0: s" + [char]0xF3 + " a rede interna (IPS_LIBERADOS) abre o painel`n    if (`$rede_interna = 0) { set `$ar_negar_painel 1; }"
        } elseif ($geoBloqueio -eq '1') {
            $prest = "    # PAINEL_EXTERNO=1 com bloqueio por pa" + [char]0xED + "s: de fora, s" + [char]0xF3 + " dos pa" + [char]0xED + "ses permitidos (e com 2FA)`n    set `$ar_painel_ok `"`$rede_interna`$ar_pais_ok`";`n    if (`$ar_painel_ok = `"00`") { set `$ar_negar_painel 1; }"
        } else {
            $prest = "    # PAINEL_EXTERNO=1: abre de fora tamb" + [char]0xE9 + "m (o painel exige a verifica" + [char]0xE7 + [char]0xE3 + "o em duas etapas)"
        }
        $pmap = [ordered]@{ DOMINIO = $painelDom; PAINEL_PORTA = $painelPorta; ACESSO = $(if ($painelExterno -eq '1') { 'externo' } else { 'interno' })
                            SSL_CERT = $pcert; SSL_KEY = $pkey; TLS_PROTOCOLOS = $tlsProt; TLS_SESSION_TICKETS = $tlsTickets; HTTP2 = $http2
                            LOG_DIR = $logDir; CONF_DIR = $confDir; ACME_ROOT = $acmeRoot }
        $pc = (Read-Modelo 'painel.conf.template').Replace('{{RESTRICAO}}', $prest)
        foreach ($k in $pmap.Keys) { $pc = $pc.Replace("{{$k}}", [string]$pmap[$k]) }
        Write-Saida "$cfgOut\painel\painel.conf" $pc
        $portasSis += 443
        if ($alvo -eq 'linux') { Write-Host "  + PAINEL: https://$painelDom -> 127.0.0.1:$painelPorta (acesso: $(if ($painelExterno -eq '1') { 'rede interna e de fora, com 2FA' } else { 'so rede interna' }))" }
    } elseif ($painel -eq '1' -and $alvo -eq 'linux') {
        Write-Host "  + PAINEL (de fora): sem PAINEL_DOMINIO, so pela rede interna"
    }
    # portas externas dos sistemas (443 e as altas): firewall e servidor padrao de cada uma
    $portasSis = @($portasSis | Sort-Object -Unique)
    foreach ($pi in $portasSis) {
        if ($pi -in $portas) { Stop-Erro "A porta externa $pi tambem e a porta interna de um sistema (<SISTEMA>_UPSTREAM em 127.0.0.1). Use outra." }
    }
    Write-Saida "$cfgOut\portas-sistemas.conf" ($portasSis -join "`n")
    if ($portasSis.Count -eq 0) {   # nenhum sistema publicado ainda: o nginx nao ocupa a 80 nem a 443
        Write-Saida "$cfgOut\apenas-dominio.conf" ("# nenhum sistema publicado ainda: as portas 80 e 443 ficam livres (o e-SUS segue como est" + [char]0xE1 + ").")
    } elseif ((Get-Valor 'APENAS_DOMINIO' '1') -eq '1') {
        $ad = (Read-Modelo 'apenas-dominio.conf.template').Replace('{{LOG_DIR}}', $logDir)
        foreach ($pi in $portasSis) {
            if ($pi -ne 443) { $ad += "`n`n" + (Read-Modelo 'porta-sistema-padrao.conf.template').Replace('{{PORTA}}', [string]$pi).Replace('{{LOG_DIR}}', $logDir) }
        }
        Write-Saida "$cfgOut\apenas-dominio.conf" $ad
    } else {
        Write-Saida "$cfgOut\apenas-dominio.conf" ("# APENAS_DOMINIO=0: acesso pelo IP ou por dom" + [char]0xED + "nio desconhecido segue o padr" + [char]0xE3 + "o do nginx.")
    }
    if ($agPadrao) { Write-Saida "$cfgOut\sistemas\00-porta-agentes.conf" $agPadrao.Replace('{{LOG_DIR}}', $logDir) }

    Write-Saida "$cfgOut\letsencrypt.conf" "EMAIL=$leEmail`nACME_ROOT=$acmeRoot`nSSL_DIR=$sslRef`nDOMINIOS=$($leLista -join ',')"
    if ($alvo -eq 'linux') {
        $ie = "CONF_DIR=$confDir`nWWW_DIR=$(Get-Valor 'WWW_DIR' '/var/www/acesso-restrito')`nSENTINELA_VERSAO=$sentinelaVersao`n# variavel de ambiente na hora de instalar tem prioridade sobre estes valores"
        foreach ($k in 'BLOQUEAR_ACESSO_DIRETO', 'ATUALIZACAO_AUTOMATICA', 'CONFINAR_NGINX') { $ie += "`n$k=`"`${${k}:-$(Get-Valor $k '1')}`"" }
        $ie += "`nESUS_PREPARAR=`"`${ESUS_PREPARAR:-$(Get-Valor 'ESUS_PREPARAR' 'auto')}`""
        $ie += "`nESUS_ESCUTAR_LOCAL=`"`${ESUS_ESCUTAR_LOCAL:-$(Get-Valor 'ESUS_ESCUTAR_LOCAL' '0')}`""
        $ie += "`nOUVINTE=`"`${OUVINTE:-$ouvinte}`"`nOUVINTE_PORTA=`"`${OUVINTE_PORTA:-$ouvPorta}`""
        $ie += "`nAGENTE_EXPIRA=`"`${AGENTE_EXPIRA:-$(Get-Valor 'AGENTE_EXPIRA' '1800')}`""
        $ie += "`nAUTOBLOQUEIO=`"`${AUTOBLOQUEIO:-$(Get-Valor 'AUTOBLOQUEIO' '1')}`""
        $ie += "`nAUTOBLOQUEIO_LIMITE=`"`${AUTOBLOQUEIO_LIMITE:-$(Get-Valor 'AUTOBLOQUEIO_LIMITE' '20')}`""
        $ie += "`nAUTOBLOQUEIO_HORAS=`"`${AUTOBLOQUEIO_HORAS:-$(Get-Valor 'AUTOBLOQUEIO_HORAS' '24')}`""
        $ie += "`nFIREWALL_RESTRITO=`"`${FIREWALL_RESTRITO:-$(Get-Valor 'FIREWALL_RESTRITO' '0')}`""
        $ie += "`nIPS_GESTAO=`"`${IPS_GESTAO:-$(Get-Valor 'IPS_GESTAO')}`""
        $ie += "`nPORTAS_PUBLICAS=`"`${PORTAS_PUBLICAS:-$(Get-Valor 'PORTAS_PUBLICAS' ('80,' + ($portasSis -join ',')))}`""
        $ie += "`nPORTAS_SISTEMAS=$($portasSis -join ',')"
        $ie += "`nGEOBLOQUEIO=$geoBloqueio`nGEO_PAISES=$geoPaises`nLOG_DIR=$logDir"
        $ie += "`nPAINEL=$painel`nPAINEL_PORTA=$painelPorta`nPAINEL_PORTA_REDE=$painelPortaRede`nPAINEL_DOMINIO=$painelDom`nPAINEL_EXTERNO=$painelExterno"
        $ie += "`nPAINEL_2FA=$(Get-Valor 'PAINEL_2FA' '0')`nPAINEL_SESSAO_MIN=$(Get-Valor 'PAINEL_SESSAO_MIN' '15')`nPAINEL_IPINFO_TOKEN=$(Get-Valor 'PAINEL_IPINFO_TOKEN')"
        $ie += "`nFIREWALL_PROXY_RESTRITA=`"`${FIREWALL_PROXY_RESTRITA:-$proxyRestrita}`"`nPORTA_AGENTES=`"`${PORTA_AGENTES:-$portaAgentes}`"`nINSPECAO_PORTA=$porta"
        Copy-Item (Join-Path $PSScriptRoot 'scripts\esus-preparar.sh') "$base\esus-preparar.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\sais-preparar.sh') "$base\sais-preparar.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\sentinela-backup.py') "$base\sentinela-backup.py" -Force
        foreach ($f in 'ouvinte.py', 'redes-confiaveis.sh', 'geo-paises.py') { Copy-Item (Join-Path $PSScriptRoot "scripts\$f") "$cfgOut\$f" -Force }
        Write-Saida "$base\instalar.env" $ie
        Copy-Item (Join-Path $PSScriptRoot 'scripts\pos-atualizacao.sh') "$cfgOut\pos-atualizacao.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\nginx-confinamento.conf') "$cfgOut\nginx-confinamento.conf" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\instalar.sh') "$base\instalar.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\verificar-requisitos.sh') "$base\verificar-requisitos.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\letsencrypt.sh') "$cfgOut\letsencrypt.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\verificar-nginx.sh') "$cfgOut\verificar-nginx.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\instalar-nginx-oficial.sh') "$base\instalar-nginx-oficial.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\reverter.sh') "$base\reverter.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\desinstalar.sh') "$base\desinstalar.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\restaurar.sh') "$base\restaurar.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\acesso-restrito-backup.sh') "$base\acesso-restrito-backup.sh" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\acesso-restrito-ferramenta.sh') "$base\acesso-restrito-ferramenta.sh" -Force
    } else {
        Copy-Item (Join-Path $PSScriptRoot 'scripts\letsencrypt.ps1') "$base\letsencrypt.ps1" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\verificar-nginx.ps1') "$base\verificar-nginx.ps1" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\atualizar-nginx.ps1') "$base\atualizar-nginx.ps1" -Force
        Copy-Item (Join-Path $PSScriptRoot 'scripts\assinatura-pgp.ps1') "$base\assinatura-pgp.ps1" -Force
    }
    Copy-Item (Join-Path $PSScriptRoot 'versoes-seguras.conf') "$cfgOut\versoes-seguras.conf" -Force
    $portas = @($portas | Sort-Object -Unique)
    Write-Saida "$cfgOut\portas-internas.conf" ($portas -join "`n")
    if ($alvo -eq 'linux') {
        if (Test-Path "$cfgOut\firewall.nft") { Remove-Item "$cfgOut\firewall.nft" -Force }
        if ($portas) {
            Write-Saida "$cfgOut\firewall.nft" ((Read-Modelo 'firewall.nft.template').Replace('{{PORTAS}}', ($portas -join ', ')))
        }
        Copy-Item (Join-Path $PSScriptRoot 'scripts\acesso-restrito-firewall.service') "$cfgOut\acesso-restrito-firewall.service" -Force
    } else {
        Copy-Item (Join-Path $PSScriptRoot 'scripts\proteger-portas.ps1') "$base\proteger-portas.ps1" -Force
        foreach ($f in 'instalar.ps1', 'reverter.ps1', 'acesso-restrito-backup.ps1', 'acesso-restrito.ps1', 'ouvinte.ps1', 'redes-confiaveis.ps1', 'configurador.ps1', 'geo-paises.ps1') { Copy-Item (Join-Path $PSScriptRoot "scripts\$f") "$base\$f" -Force }
    }
}

Write-Host 'Sistemas:'
New-Alvo 'linux'
New-Alvo 'windows'
Write-Host "Gerado em $Saida"
Write-Host 'IPs da rede interna:'
$geo -split "`n" | ForEach-Object { Write-Host "  $_" }
