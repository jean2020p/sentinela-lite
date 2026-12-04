"""Auditoria: tabela só de inserção (triggers recusam UPDATE e DELETE dentro da retenção).
Cada linha guarda o hash da anterior; apagar ou alterar uma linha quebra a cadeia, e
conferir() aponta onde. Nada de senha, token ou CPF inteiro nos detalhes."""
import hashlib
import json

from . import hora

GENESIS = "0" * 64


def _hash(anterior, quando, usuario, ip, acao, alvo, detalhes, resultado, id_req):
    base = json.dumps([anterior, quando, usuario, ip, acao, alvo, detalhes, resultado, id_req],
                      ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(base.encode("utf-8")).hexdigest()


def registrar(banco, acao, resultado, usuario="", ip="", alvo="", detalhes=None, id_req=""):
    det = json.dumps(detalhes or {}, ensure_ascii=False, sort_keys=True, separators=(",", ":"))[:4000]
    quando = int(hora.agora())
    with banco.trava_escrita:
        c = banco.con()
        c.execute("BEGIN IMMEDIATE")
        try:
            r = c.execute("SELECT hash FROM auditoria ORDER BY id DESC LIMIT 1").fetchone()
            anterior = r[0] if r else GENESIS
            h = _hash(anterior, quando, usuario, ip, acao, alvo, det, resultado, id_req)
            c.execute("INSERT INTO auditoria(quando, usuario, ip, acao, alvo, detalhes, resultado, id_requisicao, hash_anterior, hash)"
                      " VALUES (?,?,?,?,?,?,?,?,?,?)", (quando, usuario, ip, acao, alvo, det, resultado, id_req, anterior, h))
            c.execute("COMMIT")
        except Exception:
            c.execute("ROLLBACK")
            raise


def conferir(banco):
    """(ok, mensagem). Confere a cadeia inteira (linhas apagadas pela retenção no começo
    são aceitas: a primeira linha que sobrou vale como início)."""
    anterior = None
    n = 0
    for r in banco.todos("SELECT * FROM auditoria ORDER BY id"):
        n += 1
        if anterior is not None and r["hash_anterior"] != anterior:
            return False, f"cadeia da auditoria quebrada antes do registro {r['id']} (registro apagado ou alterado)"
        calc = _hash(r["hash_anterior"], r["quando"], r["usuario"], r["ip"], r["acao"], r["alvo"], r["detalhes"],
                     r["resultado"], r["id_requisicao"])
        if calc != r["hash"]:
            return False, f"registro {r['id']} da auditoria foi alterado"
        anterior = r["hash"]
    return True, f"auditoria íntegra ({n} registros)"
