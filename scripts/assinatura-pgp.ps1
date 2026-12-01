# Confere assinaturas OpenPGP (RSA) do nginx SEM gpg: so .NET, que ja vem no Windows.
# Usado pelo atualizar-nginx.ps1 (atualizacao automatica) e pelo compilar.ps1 (build).
#   . .\assinatura-pgp.ps1
#   $r = Test-ArAssinatura -Arquivo nginx.zip -Assinatura nginx.zip.asc -Chaves (Get-ChildItem chaves-nginx\*.key).FullName
#   if ($r.Ok) { ... }   # $r.Detalhe diz a chave usada ou o motivo da recusa
# Formato (RFC 4880): assinatura v4 de documento binario (tipo 0x00), RSA (algo 1),
# hash SHA-256/384/512; a chave e achada pelo fingerprint/keyid do emissor.
if (-not ('ArPgp' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;

public class ArPgpChave { public byte[] Fingerprint; public byte[] N; public byte[] E; }

public static class ArPgp {
    public static byte[] DesArmar(string texto) {
        var linhas = texto.Replace("\r", "").Split('\n');
        var sb = new StringBuilder(); bool corpo = false, cabecalho = false;
        foreach (var l in linhas) {
            if (l.StartsWith("-----BEGIN PGP")) { cabecalho = true; continue; }
            if (l.StartsWith("-----END PGP")) break;
            if (cabecalho) { if (l.Trim().Length == 0) { cabecalho = false; corpo = true; } continue; }
            if (corpo) { if (l.StartsWith("=") && l.Length <= 5) break; sb.Append(l.Trim()); }
        }
        if (sb.Length == 0) throw new Exception("arquivo PGP sem conteudo armado");
        return Convert.FromBase64String(sb.ToString());
    }

    // devolve (tag, corpo) de cada pacote
    public static List<KeyValuePair<int, byte[]>> Pacotes(byte[] d) {
        var r = new List<KeyValuePair<int, byte[]>>(); int i = 0;
        while (i < d.Length) {
            int h = d[i++]; if ((h & 0x80) == 0) throw new Exception("pacote PGP invalido");
            int tag; long len;
            if ((h & 0x40) != 0) {             // formato novo
                tag = h & 0x3F; int o = d[i++];
                if (o < 192) len = o;
                else if (o < 224) len = ((o - 192) << 8) + d[i++] + 192;
                else if (o == 255) { len = ((long)d[i] << 24) | ((long)d[i + 1] << 16) | ((long)d[i + 2] << 8) | d[i + 3]; i += 4; }
                else throw new Exception("comprimento parcial nao suportado");
            } else {                           // formato antigo
                tag = (h >> 2) & 0x0F; int lt = h & 3;
                if (lt == 0) len = d[i++];
                else if (lt == 1) { len = (d[i] << 8) | d[i + 1]; i += 2; }
                else if (lt == 2) { len = ((long)d[i] << 24) | ((long)d[i + 1] << 16) | ((long)d[i + 2] << 8) | d[i + 3]; i += 4; }
                else len = d.Length - i;
            }
            var corpo = new byte[len]; Array.Copy(d, i, corpo, 0, len); i += (int)len;
            r.Add(new KeyValuePair<int, byte[]>(tag, corpo));
        }
        return r;
    }

    static byte[] Mpi(byte[] b, ref int i) {
        int bits = (b[i] << 8) | b[i + 1]; i += 2; int n = (bits + 7) / 8;
        var r = new byte[n]; Array.Copy(b, i, r, 0, n); i += n; return r;
    }

    public static List<ArPgpChave> Chaves(string armado) {
        var r = new List<ArPgpChave>();
        foreach (var p in Pacotes(DesArmar(armado))) {
            if (p.Key != 6 && p.Key != 14) continue;   // chave publica e subchave
            var c = p.Value; if (c[0] != 4 || c[5] != 1) continue;   // v4, RSA
            int i = 6; var k = new ArPgpChave(); k.N = Mpi(c, ref i); k.E = Mpi(c, ref i);
            var pre = new byte[3 + c.Length]; pre[0] = 0x99; pre[1] = (byte)(c.Length >> 8); pre[2] = (byte)c.Length;
            Array.Copy(c, 0, pre, 3, c.Length);
            using (var sha1 = SHA1.Create()) k.Fingerprint = sha1.ComputeHash(pre);
            r.Add(k);
        }
        return r;
    }

    static bool Termina(byte[] fp, byte[] id) {   // keyid = ultimos 8 bytes do fingerprint
        if (id.Length > fp.Length) return false;
        for (int j = 0; j < id.Length; j++) if (fp[fp.Length - id.Length + j] != id[j]) return false;
        return true;
    }

    public static string Hex(byte[] b) { var s = new StringBuilder(); foreach (var x in b) s.Append(x.ToString("X2")); return s.ToString(); }

    // devolve "" se valida; senao, o motivo
    public static string Verificar(string arquivo, string assinaturaArmada, List<ArPgpChave> chaves, out string chaveUsada) {
        chaveUsada = "";
        byte[] s = null; foreach (var p in Pacotes(DesArmar(assinaturaArmada))) if (p.Key == 2) { s = p.Value; break; }
        if (s == null) return "assinatura sem pacote de assinatura";
        if (s[0] != 4) return "versao de assinatura nao suportada: " + s[0];
        if (s[1] != 0x00) return "tipo de assinatura inesperado (esperado: documento binario)";
        if (s[2] != 1) return "algoritmo nao suportado (esperado RSA): " + s[2];
        string nomeHash; HashAlgorithm h;
        switch (s[3]) {
            case 8: nomeHash = "SHA256"; h = SHA256.Create(); break;
            case 9: nomeHash = "SHA384"; h = SHA384.Create(); break;
            case 10: nomeHash = "SHA512"; h = SHA512.Create(); break;
            default: return "hash nao aceito (aceitos: SHA-256/384/512): " + s[3];
        }
        int hashedLen = (s[4] << 8) | s[5];
        int fimHashed = 6 + hashedLen;
        int unhashedLen = (s[fimHashed] << 8) | s[fimHashed + 1];
        // emissor: fingerprint (subpacote 33) ou keyid (16), nos dois blocos de subpacotes
        byte[] emissor = null;
        foreach (var faixa in new[] { new[] { 6, fimHashed }, new[] { fimHashed + 2, fimHashed + 2 + unhashedLen } }) {
            int i = faixa[0];
            while (i < faixa[1]) {
                int l = s[i++]; if (l >= 192 && l < 255) { l = ((l - 192) << 8) + s[i++] + 192; } else if (l == 255) { l = (s[i] << 24) | (s[i + 1] << 16) | (s[i + 2] << 8) | s[i + 3]; i += 4; }
                int t = s[i] & 0x7F; var v = new byte[l - 1]; Array.Copy(s, i + 1, v, 0, l - 1);
                if (t == 33 && v.Length == 21) { var f = new byte[20]; Array.Copy(v, 1, f, 0, 20); emissor = f; }
                else if (t == 16 && emissor == null) emissor = v;
                i += l;
            }
        }
        if (emissor == null) return "assinatura sem identificacao do emissor";
        int pos = fimHashed + 2 + unhashedLen;
        int esq16 = (s[pos] << 8) | s[pos + 1]; pos += 2;
        var sig = Mpi(s, ref pos);
        // hash = arquivo || s[0..fimHashed) || 04 FF || comprimento(4 bytes)
        using (var fs = File.OpenRead(arquivo)) {
            var buf = new byte[1 << 16]; int n;
            while ((n = fs.Read(buf, 0, buf.Length)) > 0) h.TransformBlock(buf, 0, n, null, 0);
        }
        h.TransformBlock(s, 0, fimHashed, null, 0);
        var trailer = new byte[] { 4, 0xFF, (byte)(fimHashed >> 24), (byte)(fimHashed >> 16), (byte)(fimHashed >> 8), (byte)fimHashed };
        h.TransformFinalBlock(trailer, 0, trailer.Length);
        var resumo = h.Hash;
        if (((resumo[0] << 8) | resumo[1]) != esq16) return "o arquivo nao corresponde a assinatura (resumo diferente)";
        foreach (var k in chaves) {
            if (!Termina(k.Fingerprint, emissor)) continue;
            var sigCompleta = new byte[k.N.Length];
            if (sig.Length > sigCompleta.Length) return "assinatura maior que a chave";
            Array.Copy(sig, 0, sigCompleta, sigCompleta.Length - sig.Length, sig.Length);
            using (var rsa = new RSACryptoServiceProvider()) {
                var par = new RSAParameters(); par.Modulus = k.N; par.Exponent = k.E; rsa.ImportParameters(par);
                if (rsa.VerifyHash(resumo, CryptoConfig.MapNameToOID(nomeHash), sigCompleta)) { chaveUsada = Hex(k.Fingerprint); return ""; }
                return "assinatura INVALIDA para a chave " + Hex(k.Fingerprint);
            }
        }
        return "chave do emissor (" + Hex(emissor) + ") nao esta entre as chaves conhecidas";
    }
}
'@
}

function Test-ArAssinatura([string]$Arquivo, [string]$Assinatura, [string[]]$Chaves) {
    try {
        $lista = New-Object 'System.Collections.Generic.List[ArPgpChave]'
        foreach ($c in $Chaves) { foreach ($k in [ArPgp]::Chaves([IO.File]::ReadAllText($c))) { $lista.Add($k) } }
        if ($lista.Count -eq 0) { return @{ Ok = $false; Detalhe = 'nenhuma chave RSA valida encontrada' } }
        $usada = ''
        $motivo = [ArPgp]::Verificar($Arquivo, [IO.File]::ReadAllText($Assinatura), $lista, [ref]$usada)
        if ($motivo -eq '') { return @{ Ok = $true; Detalhe = "assinatura valida (chave $usada)" } }
        return @{ Ok = $false; Detalhe = $motivo }
    } catch { return @{ Ok = $false; Detalhe = "erro ao conferir: $($_.Exception.Message)" } }
}
