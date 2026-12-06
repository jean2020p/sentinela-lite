# Faixas de IP por pais (Sentinela Lite, Windows): baixa as listas OFICIAIS dos cinco registros
# regionais da internet (LACNIC, ARIN, RIPE NCC, APNIC, AFRINIC; atualizadas todo dia, sem token)
# e grava, na pasta das listas (mesmo resultado do geo-paises.py do Linux):
#   paises-permitidos.conf  faixas dos paises permitidos (GEO_PAISES), formato do nginx ("<faixa> 1;")
#   paises.db               todas as faixas com o pais ("4|6 <inicio> <fim> <PAIS>"), para o painel
# Se algum download falha, nada e trocado. Sem lista anterior, os permitidos liberam TODOS (falha
# aberta). Depois de trocar, roda "nginx -t" e recarrega; se o nginx recusar, volta o anterior.
# Uso: geo-paises.ps1 -Listas <pasta> [-Paises BR,PT] [-Fonte <pasta>] [-SemRecarregar] [-Nginx <pasta do nginx>]
param([Parameter(Mandatory = $true)][string]$Listas, [string]$Paises = 'BR', [string]$Fonte = '', [switch]$SemRecarregar,
      [string]$Nginx = '')
$ErrorActionPreference = 'Stop'
if (-not $Nginx) { $Nginx = $PSScriptRoot }   # instalado na pasta do nginx (junto do nginx.exe)
$utf8 = New-Object Text.UTF8Encoding($false)
$fontes = [ordered]@{
    lacnic  = 'https://ftp.lacnic.net/pub/stats/lacnic/delegated-lacnic-extended-latest'
    arin    = 'https://ftp.arin.net/pub/stats/arin/delegated-arin-extended-latest'
    ripencc = 'https://ftp.ripe.net/pub/stats/ripencc/delegated-ripencc-extended-latest'
    apnic   = 'https://ftp.apnic.net/stats/apnic/delegated-apnic-extended-latest'
    afrinic = 'https://ftp.afrinic.net/pub/stats/afrinic/delegated-afrinic-extended-latest'
}
$liberaTudo = "# Sem a lista de paises ainda: NINGUEM e bloqueado por pais (falha aberta).`n0.0.0.0/0 1;`n::/0 1;`n"
$redesLocais = @('10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '100.64.0.0/10', '127.0.0.1/32', '169.254.0.0/16', '::1/128', 'fc00::/7', 'fe80::/10')

# leitura, juncao e faixas CIDR em C# (rapido; o PowerShell 5.1 levaria minutos)
Add-Type -ReferencedAssemblies System.Numerics -TypeDefinition @'
using System; using System.Collections.Generic; using System.Net; using System.Numerics;
public class ArFaixa { public int V; public BigInteger A, B; public string Cc; }
public static class ArGeo {
    static BigInteger Num(IPAddress ip) { var b = ip.GetAddressBytes(); Array.Reverse(b); var c = new byte[b.Length + 1]; Array.Copy(b, c, b.Length); return new BigInteger(c); }
    static IPAddress Ip(BigInteger n, int v) {
        int t = v == 4 ? 4 : 16; var b = n.ToByteArray(); var r = new byte[t];
        for (int i = 0; i < t && i < b.Length; i++) r[t - 1 - i] = b[i];
        return new IPAddress(r);
    }
    public static List<ArFaixa> Ler(string texto) {
        var s = new List<ArFaixa>();
        foreach (var l in texto.Split('\n')) {
            if (l.Length == 0 || l[0] == '#') continue;
            var p = l.TrimEnd('\r').Split('|');
            if (p.Length < 7 || (p[2] != "ipv4" && p[2] != "ipv6") || (p[6] != "allocated" && p[6] != "assigned")) continue;
            var cc = p[1].ToUpperInvariant();
            if (cc.Length != 2 || !char.IsLetter(cc[0]) || !char.IsLetter(cc[1])) continue;
            IPAddress ip; if (!IPAddress.TryParse(p[3], out ip)) continue;
            try {
                var a = Num(ip);
                if (p[2] == "ipv4") { s.Add(new ArFaixa { V = 4, A = a, B = a + BigInteger.Parse(p[4]) - 1, Cc = cc }); }
                else {
                    int n = int.Parse(p[4]); var tam = BigInteger.One << (128 - n);
                    var ini = a - (a % tam); s.Add(new ArFaixa { V = 6, A = ini, B = ini + tam - 1, Cc = cc });
                }
            } catch { }
        }
        return s;
    }
    public static List<ArFaixa> Juntar(List<ArFaixa> f) {
        f.Sort((x, y) => x.V != y.V ? x.V.CompareTo(y.V) : x.A != y.A ? x.A.CompareTo(y.A) : x.B != y.B ? x.B.CompareTo(y.B) : string.CompareOrdinal(x.Cc, y.Cc));
        var s = new List<ArFaixa>();
        foreach (var x in f) {
            if (s.Count > 0) { var u = s[s.Count - 1]; if (u.V == x.V && u.Cc == x.Cc && u.B + 1 >= x.A) { if (x.B > u.B) u.B = x.B; continue; } }
            s.Add(new ArFaixa { V = x.V, A = x.A, B = x.B, Cc = x.Cc });
        }
        return s;
    }
    public static List<string> Cidr(ArFaixa f) {
        var s = new List<string>(); int bits = f.V == 4 ? 32 : 128; var a = f.A;
        while (a <= f.B) {
            int k = 0;
            while (k < bits) {
                var tam = BigInteger.One << (k + 1);
                if (a % tam != 0 || a + tam - 1 > f.B) break;
                k++;
            }
            s.Add(Ip(a, f.V).ToString() + "/" + (bits - k));
            a += BigInteger.One << k;
        }
        return s;
    }
}
'@

$lista = @($Paises.ToUpper() -split '[,;\s]+' | Where-Object { $_ } | Sort-Object -Unique)
if (-not $lista.Count -or @($lista | Where-Object { $_ -notmatch '^[A-Z]{2}$' }).Count) { Write-Host 'ERRO: GEO_PAISES invalido (use codigos de 2 letras, ex.: BR ou BR,PT)'; exit 2 }
$perm = Join-Path $Listas 'paises-permitidos.conf'; $db = Join-Path $Listas 'paises.db'
# o nginx roda como LocalService: precisa ler a lista (o arquivo novo herdaria so administradores)
function Set-AclLista([string]$caminho) {
    try { & icacls $caminho /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' '*S-1-5-19:R' | Out-Null } catch { }
}
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $todas = New-Object 'System.Collections.Generic.List[ArFaixa]'
    foreach ($nome in $fontes.Keys) {
        if ($Fonte) { $arq = Join-Path $Fonte $nome; $texto = $(if (Test-Path $arq) { [IO.File]::ReadAllText($arq) } else { '' }) }
        else {
            $texto = $null
            for ($t = 1; $t -le 3 -and -not $texto; $t++) {
                try { $wc = New-Object Net.WebClient; $wc.Headers.Add('User-Agent', 'sentinela-lite-geo/1.2'); $texto = $wc.DownloadString($fontes[$nome]) } catch { Start-Sleep (5 * $t) }
            }
            if (-not $texto) { throw "nao consegui baixar $($fontes[$nome])" }
        }
        $itens = [ArGeo]::Ler($texto)
        if (-not $Fonte -and $itens.Count -lt 1000) { throw "lista do $nome veio incompleta ($($itens.Count) faixas)" }
        $todas.AddRange($itens)
    }
} catch {
    if (-not (Test-Path $perm)) { [IO.File]::WriteAllText($perm, $liberaTudo, $utf8); Set-AclLista $perm }
    Write-Host "ERRO: $($_.Exception.Message). Nada foi trocado (continua a lista anterior)."; exit 1
}
$faixas = [ArGeo]::Juntar($todas)
$agora = Get-Date -Format 'dd/MM/yyyy HH:mm'
$sb = New-Object Text.StringBuilder
[void]$sb.Append("# Sentinela Lite: faixas de IP por pais ($($faixas.Count) faixas, registros regionais, $agora)`n")
foreach ($f in $faixas) { [void]$sb.Append("$($f.V) $($f.A) $($f.B) $($f.Cc)`n") }
[IO.File]::WriteAllText("$db.novo", $sb.ToString(), $utf8); Move-Item "$db.novo" $db -Force
$permitidas = @($faixas | Where-Object { $_.Cc -in $lista })
if ($permitidas.Count) {
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append("# Paises permitidos: $($lista -join ', ') ($agora). GERADO todo dia; nao edite.`n")
    foreach ($f in $permitidas) { foreach ($c in [ArGeo]::Cidr($f)) { [void]$sb.Append("$c 1;`n") } }
    [void]$sb.Append("# redes locais/privadas nunca sao bloqueadas por pais`n")
    foreach ($r in $redesLocais) { [void]$sb.Append("$r 1;`n") }
    $textoPerm = $sb.ToString()
} else { $textoPerm = "# Nenhuma faixa encontrada para $($lista -join ', '): ninguem e bloqueado por pais.`n" + $liberaTudo }
$antigo = $(if (Test-Path $perm) { [IO.File]::ReadAllText($perm) } else { '' })
$corpo = { param($t) (($t -split "`n") | Where-Object { $_ -and -not $_.StartsWith('#') }) -join "`n" }
if ((& $corpo $antigo) -eq (& $corpo $textoPerm)) { Write-Host "OK: lista de paises sem mudanca ($($permitidas.Count) faixas de $($lista -join ', '))."; exit 0 }
if (Test-Path $perm) { Copy-Item $perm "$perm.anterior" -Force }
[IO.File]::WriteAllText("$perm.novo", $textoPerm, $utf8); Move-Item "$perm.novo" $perm -Force
Set-AclLista $perm
if (-not $SemRecarregar -and (Test-Path (Join-Path $Nginx 'nginx.exe'))) {
    Push-Location $Nginx
    try {
        $ErrorActionPreference = 'Continue'
        & .\nginx.exe -t *> $null
        if ($LASTEXITCODE -ne 0) {
            if (Test-Path "$perm.anterior") { Move-Item "$perm.anterior" $perm -Force; Set-AclLista $perm }
            Write-Host 'ERRO: o nginx recusou a lista nova; a anterior voltou.'; exit 1
        }
        $tarefa = Get-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar' -ErrorAction SilentlyContinue
        if ($tarefa) { Start-ScheduledTask -TaskName 'nginx-acesso-restrito-recarregar' } else { & .\nginx.exe -s reload *> $null }
    } finally { Pop-Location }
}
Write-Host "OK: lista de paises atualizada ($($permitidas.Count) faixas de $($lista -join ', '); $($faixas.Count) no total)."
exit 0
