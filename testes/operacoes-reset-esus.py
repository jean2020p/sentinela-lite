#!/usr/bin/env python3
"""Confere se a proxy cobre as operações GraphQL do fluxo /reset de uma versão do e-SUS PEC.

Uso:  python3 testes/operacoes-reset-esus.py <instalador .jar | pec-bundle.jar>
  ex: python3 testes/operacoes-reset-esus.py eSUS-AB-PEC-5.6.5-Linux64.jar

Lê (sem executar nada) o frontend embutido, lista os campos GraphQL ligados a
administrador/contra-chave/reset e compara com a lista bloqueada em
templates/comum.conf.template. Saída 0 = tudo coberto; 1 = há campo novo sem bloqueio.
"""
import io, os, re, sys, zipfile

PALAVRAS = re.compile(r"(?i)(contrachave|resetadmin|novoadmin|administrador|admininstalacao|chavebycpf)")
# campos que contêm as palavras acima mas não fazem parte do fluxo de troca/reset
IGNORAR = {"isAdministradorMunicipal", "administradorMunicipal"}


def abrir_frontend(caminho):
    z = zipfile.ZipFile(caminho)
    nomes = z.namelist()
    bundle = next((n for n in nomes if n.endswith("pec-bundle.jar")), None)
    if bundle:
        z = zipfile.ZipFile(io.BytesIO(z.read(bundle)))
        nomes = z.namelist()
    fe = next((n for n in nomes if re.search(r"frontend-[\d.]+\.jar$", n)), None)
    if not fe:
        sys.exit("frontend-*.jar não encontrado no arquivo informado.")
    f = zipfile.ZipFile(io.BytesIO(z.read(fe)))
    js = "".join(f.read(n).decode("utf8", "replace") for n in f.namelist() if re.search(r"static/js/.*\.js$", n))
    return fe, js


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    fe, js = abrir_frontend(sys.argv[1])
    # operação GraphQL -> primeiro campo do corpo
    campos = set()
    for m in re.finditer(r"(?:query|mutation)\s+\w+\s*(?:\([^)]*\))?\s*\{(?:\\n|\s)+(\w+)", js):
        if PALAVRAS.search(m.group(1)) and m.group(1) not in IGNORAR:
            campos.add(m.group(1))
    tpl = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "templates", "comum.conf.template")
    regex = re.search(r'"~\(\?i\)\(\?:([^)]*)\)" 1;', open(tpl, encoding="utf8").read())
    bloqueados = set(regex.group(1).split("|")) if regex else set()
    tem_rota = 'path:"/reset"' in js
    print(f"Frontend: {fe}   rota /reset presente: {tem_rota}")
    faltando = 0
    for c in sorted(campos):
        ok = any(b.lower() in c.lower() for b in bloqueados)
        faltando += not ok
        print(f"  [{'coberto ' if ok else 'FALTANDO'}] {c}")
    if faltando:
        print(f"\n{faltando} campo(s) sem bloqueio: avalie e acrescente ao map de templates/comum.conf.template.")
    sys.exit(1 if faltando else 0)


if __name__ == "__main__":
    main()
