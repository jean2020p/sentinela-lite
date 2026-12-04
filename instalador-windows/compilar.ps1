# Compila o instalador Windows (um unico .exe com tudo embutido) em releases\.
# Requer: so o Inno Setup 6 (ISCC.exe). A assinatura do nginx e conferida pelo proprio .NET.
# Uso:  powershell -ExecutionPolicy Bypass -File instalador-windows\compilar.ps1 [-NginxVersao 1.30.8]
# Nada e executado do que e baixado: nginx, NSSM e win-acme so sao baixados, conferidos
# (assinatura PGP / SHA-256 fixado) e empacotados. O instalador final nao baixa NADA.
param([string]$NginxVersao = '', [string]$Iscc = '')
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$aqui = $PSScriptRoot
$raiz = Split-Path $aqui -Parent
$build = Join-Path $aqui 'build'
$cache = Join-Path $build 'cache'
$stage = Join-Path $build 'stage'
$rel = Join-Path $raiz 'releases'
$versao = (Get-Content (Join-Path $raiz 'VERSION') -TotalCount 1).Trim()
# NSSM 2.24 (nssm.cc, dominio publico): hashes conferidos e fixados
# O nssm.cc fica fora do ar com frequencia (503): se falhar, usa a copia do Internet
# Archive. O SHA-256 fixado abaixo garante que e o MESMO arquivo, venha de onde vier.
$nssmUrl = @('https://nssm.cc/release/nssm-2.24.zip', 'https://web.archive.org/web/2024id_/https://nssm.cc/release/nssm-2.24.zip')
$nssmZipSha = '727d1e42275c605e0f04aba98095c38a8e1e46def453cdffce42869428aa6743'
$nssmExeSha = 'f689ee9af94b00e9e3f0bb072b34caaf207f32dcb4f5782fc9ca351df9a06c97'
# win-acme (Apache 2.0): emite e renova o certificado Let's Encrypt. Inclui o runtime .NET.
# SHA-256 publicado pelo GitHub na release, fixado aqui.
$wacsVersao = '2.4.1.2444'
$wacsUrl = 'https://github.com/win-acme/win-acme/releases/download/v2.4.1/win-acme.v2.4.1.2444.x64.pluggable.zip'
$wacsZipSha = '2faa095ea5264191a219b6935d56e59e2ef6153ab651d919e009ecfe72371630'
# Python oficial "embeddable" (PSF License): roda o painel administrativo, sem instalar Python
# no servidor. SHA-256 publicado pelo python.org (api/v2/downloads/release_file), fixado aqui.
$pyVersao = '3.14.10'
$pyUrl = "https://www.python.org/ftp/python/$pyVersao/python-$pyVersao-embed-amd64.zip"
$pyZipSha = '90905e64a840557d8c1bc4f5b74db3d7ee85e3ffb217611cac1c7813acea4159'
# Chaves PGP de quem assina o nginx (nginx.org/en/pgp_keys.html), FIXADAS pela impressao
# digital (chave principal e subchaves). Uma chave que nao esteja aqui NAO e empacotada,
# e a assinatura do nginx precisa vir de uma destas. Se o nginx.org trocar de chave, a
# compilacao para: confira a chave nova por outro canal e acrescente aqui.
$nginxChavesFixadas = @(
    '43387825DDB1BB97EC36BA5D007C8D7C15D87369', '0AB1A7CA1283FF69D0E5F483E79FE70A6F23EB22',   # arut
    '8540A6F18833A80E9C1653A42FD21310B49F6B46',                                               # nginx signing key
    'D6786CE303D9A9022998DC6CC8464D549AF75C0A', '7AB27B82D2C1EEA3402128EFBFC914095852E0BE',   # pluknet
    'AC50DD4E7CD5D51FD00D1F4C4DB15B66AA75322B', 'EDE19D5E087F79A4050D212140900255A017D14F',   # sai
    '7338973069ED3F443F4D37DFA64FD5B17ADB39A8', '207882C1C3FBEFC96DCD822D02C1EAAF4ADC0B9A',   # sb
    '13C82A63B603576156E30A4EA0EA981B66B0D967', 'D7CBD7C1A25E5D31EB5D28BCEC67AEFF1281B785'    # thresh
)

function Write-Etapa([string]$m) { Write-Host "`n== $m" }
function Get-Sha([string]$f) { (Get-FileHash $f -Algorithm SHA256).Hash.ToLower() }
function Get-Arquivo([string[]]$urls, [string]$destino) {   # ate 3 tentativas por endereco, na ordem
    if (Test-Path $destino) { return }
    foreach ($u in $urls) {
        for ($tentativa = 1; $tentativa -le 3; $tentativa++) {
            try { Invoke-WebRequest -UseBasicParsing $u -OutFile $destino -TimeoutSec 300; return }
            catch {
                Remove-Item $destino -Force -ErrorAction SilentlyContinue
                Write-Host "  download falhou ($u, tentativa $tentativa): $($_.Exception.Message)"
                Start-Sleep ($tentativa * 5)
            }
        }
    }
    throw "Nao foi possivel baixar $([IO.Path]::GetFileName($destino)) de: $($urls -join ', ')"
}

# ---- ferramentas ----------------------------------------------------------------
if (-not $Iscc) {
    foreach ($c in (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'), "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") {
        if (Test-Path $c) { $Iscc = $c; break }
    }
}
if (-not $Iscc) { throw 'ISCC.exe (Inno Setup 6) nao encontrado. Instale o Inno Setup 6 ou use -Iscc C:\caminho\ISCC.exe' }
. (Join-Path $raiz 'scripts\assinatura-pgp.ps1')   # verificador PGP proprio (sem gpg)
New-Item -ItemType Directory -Force $cache, $rel | Out-Null

# ---- nginx oficial (ultima stable) + assinatura PGP ---------------------------------
Write-Etapa 'nginx oficial'
if (-not $NginxVersao) {
    $pag = (Invoke-WebRequest -UseBasicParsing 'https://nginx.org/en/download.html').Content
    $i = $pag.IndexOf('Stable version')
    if ($i -lt 0 -or $pag.Substring($i) -notmatch 'nginx/Windows-(\d+\.\d+\.\d+)') { throw 'versao stable nao encontrada em nginx.org' }
    $NginxVersao = $Matches[1]
}
Write-Host "versao: $NginxVersao"
$zip = Join-Path $cache "nginx-$NginxVersao.zip"
Get-Arquivo "https://nginx.org/download/nginx-$NginxVersao.zip" $zip
Get-Arquivo "https://nginx.org/download/nginx-$NginxVersao.zip.asc" "$zip.asc"
$chavesDir = Join-Path $build 'chaves-nginx'; if (Test-Path $chavesDir) { Remove-Item $chavesDir -Recurse -Force }
New-Item -ItemType Directory $chavesDir | Out-Null
$chavesPag = (Invoke-WebRequest -UseBasicParsing 'https://nginx.org/en/pgp_keys.html').Content
foreach ($k in @([regex]::Matches($chavesPag, 'href="(/keys/[^"]+\.key)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)) {
    Get-Arquivo "https://nginx.org$k" (Join-Path $chavesDir ([IO.Path]::GetFileName($k)))
}
foreach ($f in @(Get-ChildItem (Join-Path $chavesDir '*.key'))) {   # so as chaves fixadas
    $fps = @([ArPgp]::Chaves([IO.File]::ReadAllText($f.FullName)) | ForEach-Object { [ArPgp]::Hex($_.Fingerprint) })
    $novas = @($fps | Where-Object { $_ -notin $nginxChavesFixadas })
    if ($novas.Count -gt 0 -or $fps.Count -eq 0) {
        Write-Host "  AVISO: $($f.Name) tem chave fora da lista fixada ($($novas -join ', ')): NAO sera usada nem empacotada"
        Remove-Item $f.FullName -Force
    }
}
$r = Test-ArAssinatura $zip "$zip.asc" @(Get-ChildItem (Join-Path $chavesDir '*.key') | ForEach-Object FullName)
if (-not $r.Ok) { Remove-Item $zip, "$zip.asc" -Force; throw "ASSINATURA INVALIDA do nginx-$NginxVersao.zip: $($r.Detalhe) (se o nginx.org trocou de chave, confira e acrescente em `$nginxChavesFixadas)" }
Write-Host "assinatura PGP: OK ($($r.Detalhe))"

# ---- NSSM com hash fixado ---------------------------------------------------------
Write-Etapa 'NSSM 2.24'
$nz = Join-Path $cache 'nssm-2.24.zip'
Get-Arquivo $nssmUrl $nz
if ((Get-Sha $nz) -ne $nssmZipSha) { Remove-Item $nz -Force; throw 'SHA-256 do nssm-2.24.zip nao confere' }
Write-Host 'SHA-256: OK'

# ---- win-acme (Let's Encrypt) com hash fixado ---------------------------------------
Write-Etapa "win-acme $wacsVersao"
$wz = Join-Path $cache "win-acme.v$wacsVersao.x64.pluggable.zip"
Get-Arquivo $wacsUrl $wz
if ((Get-Sha $wz) -ne $wacsZipSha) { Remove-Item $wz -Force; throw 'SHA-256 do win-acme nao confere' }
Write-Host 'SHA-256: OK'

# ---- Python embutido (painel administrativo) com hash fixado -------------------------
Write-Etapa "Python $pyVersao (embeddable)"
$pz = Join-Path $cache "python-$pyVersao-embed-amd64.zip"
Get-Arquivo $pyUrl $pz
if ((Get-Sha $pz) -ne $pyZipSha) { Remove-Item $pz -Force; throw "SHA-256 do python-$pyVersao-embed-amd64.zip nao confere" }
Write-Host 'SHA-256: OK'

# ---- staging --------------------------------------------------------------------
Write-Etapa 'montando o pacote'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
$tmp = Join-Path $build 'extrair'; if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
Expand-Archive $zip -DestinationPath $tmp
New-Item -ItemType Directory $stage | Out-Null
Move-Item (Join-Path $tmp "nginx-$NginxVersao") (Join-Path $stage 'nginx')
Expand-Archive $nz -DestinationPath $tmp
Copy-Item (Join-Path $tmp 'nssm-2.24\win64\nssm.exe') (Join-Path $stage 'nssm.exe')
Expand-Archive $wz -DestinationPath (Join-Path $stage 'nginx\win-acme')   # vai para {app}\win-acme
Expand-Archive $pz -DestinationPath (Join-Path $stage 'python')            # vai para {app}\python
Copy-Item $chavesDir (Join-Path $stage 'nginx') -Recurse   # vai para {app}\chaves-nginx (atualizacao automatica)
Remove-Item $tmp -Recurse -Force
if ((Get-Sha (Join-Path $stage 'nssm.exe')) -ne $nssmExeSha) { throw 'SHA-256 do nssm.exe nao confere' }
$proxy = Join-Path $stage 'proxy'; New-Item -ItemType Directory $proxy | Out-Null
foreach ($i in 'gerar.ps1', 'gerar.sh', 'templates', 'scripts', 'testes', 'painel', 'versoes-seguras.conf', '.env.example', 'README.md', 'docs', 'LICENSE', 'VERSION') {
    Copy-Item (Join-Path $raiz $i) $proxy -Recurse
}
Get-ChildItem (Join-Path $proxy 'painel') -Recurse -Directory -Filter '__pycache__' | Remove-Item -Recurse -Force
# a lista local de versoes seguras precisa aceitar o nginx empacotado
$vs = Get-Content (Join-Path $raiz 'versoes-seguras.conf') | Where-Object { $_ -match '^NGINX_MINIMO_STABLE=' }
$min = ($vs -split '=')[1].Trim()
if ([version]$NginxVersao -lt [version]$min) { throw "nginx $NginxVersao abaixo do minimo seguro ($min) de versoes-seguras.conf" }

# ---- compila: desinstalador primeiro (vai embutido no instalador) ---------------------
Write-Etapa 'compilando o desinstalador'
& $Iscc /Q "/DMyAppVersion=$versao" "/DOutDir=$rel" (Join-Path $aqui 'desinstalador.iss')
if ($LASTEXITCODE -ne 0) { throw 'ISCC falhou no desinstalador' }
Write-Etapa 'compilando o restaurador de backup'   # vai embutido no instalador e sai tambem avulso
& $Iscc /Q "/DMyAppVersion=$versao" "/DOutDir=$rel" (Join-Path $aqui 'restaurador.iss')
if ($LASTEXITCODE -ne 0) { throw 'ISCC falhou no restaurador' }
$restaurador = Join-Path $rel "sentinela-lite-restaurar-backup_v${versao}_Windows.exe"
Copy-Item (Join-Path $rel 'nginx-acesso-restrito-restaurar.exe') $restaurador -Force
[IO.File]::WriteAllText("$restaurador.sha256", "$(Get-Sha $restaurador)  $(Split-Path $restaurador -Leaf)`n")
Write-Etapa 'compilando o instalador'
& $Iscc /Q "/DMyAppVersion=$versao" "/DNginxVersao=$NginxVersao" "/DStage=$stage" "/DOutDir=$rel" (Join-Path $aqui 'nginx-acesso-restrito.iss')
if ($LASTEXITCODE -ne 0) { throw 'ISCC falhou no instalador' }

Write-Etapa 'compilando o agente da UBS'
& $Iscc /Q "/DMyAppVersion=$versao" "/DOutDir=$rel" (Join-Path $aqui 'agente-ubs.iss')
if ($LASTEXITCODE -ne 0) { throw 'ISCC falhou no agente da UBS' }
$agente = Join-Path $rel "sentinela-lite-agente_setup_v${versao}_Windows.exe"
[IO.File]::WriteAllText("$agente.sha256", "$(Get-Sha $agente)  $(Split-Path $agente -Leaf)`n")

$exe = Join-Path $rel "sentinela-lite_setup_v${versao}_Windows.exe"
$sha = Get-Sha $exe
[IO.File]::WriteAllText("$exe.sha256", "$sha  $(Split-Path $exe -Leaf)`n")
Write-Host "Agente da UBS: $agente"
Write-Host "Restaurador de backup: $restaurador"
Write-Etapa 'pronto'
Write-Host "$exe"
Write-Host "nginx $NginxVersao | NSSM 2.24 | Python $pyVersao | versao do projeto $versao"
Write-Host "SHA-256: $sha"
