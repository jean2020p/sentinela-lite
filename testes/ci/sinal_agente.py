#!/usr/bin/env python3
"""Envia um sinal de agente da UBS (assinado ou adulterado) para testar o ouvinte.

Mesmo protocolo do agente: HMAC-SHA256(token, "POST\\n/__ar/sinal\\n" + sha256(corpo) +
"\\n" + ts + "\\n" + unidade), cabeçalhos X-AR-Unidade / X-AR-Ts / X-AR-Assinatura.

Uso: python sinal_agente.py <url-base> <unidade> <token> <caso> [origem]
  caso: valido | assinatura-errada | corpo-adulterado | horario-velho | replay | token-errado | outra-maquina
        | ip-diferente (assina um IP e envia de outro) | horario-repetido (nonce novo, mesmo horário)
        | valido-versao (sinal válido com "versao": "1.2.0")
        | teste | teste-token-errado | teste-outra-maquina | teste-com-sinal (assinatura de /__ar/sinal
          enviada para /__ar/teste: precisa ser recusada) -> imprime "<código> <vínculo>"
  origem: endereço de saída (ex.: 127.0.0.2, simula quem está fora)
Imprime o código HTTP (no "replay", o do SEGUNDO envio do mesmo sinal).
"""
import hashlib
import hmac
import http.client
import json
import os
import ssl
import sys
import time
import urllib.parse

base, unidade, token, caso = sys.argv[1:5]
origem = sys.argv[5] if len(sys.argv) > 5 else None
u = urllib.parse.urlparse(base)


ultimo = {}


def enviar(corpo: bytes, ts: str, assinatura: str, rota: str = '/__ar/sinal') -> int:
    ctx = ssl._create_unverified_context()   # teste com certificado de teste
    # o domínio de teste aponta para 127.0.0.1 no arquivo hosts (os testes cuidam disso)
    con = http.client.HTTPSConnection(u.hostname, u.port or 443, context=ctx, timeout=15,
                                      source_address=(origem, 0) if origem else None)
    con.request('POST', rota, body=corpo, headers={
        'Host': u.hostname, 'Content-Type': 'application/json',
        'X-AR-Unidade': unidade, 'X-AR-Ts': ts, 'X-AR-Assinatura': assinatura})
    r = con.getresponse(); ultimo['corpo'] = r.read(); con.close()
    return r.status


def assinar(chave_hex: str, corpo: bytes, ts: str, rota: str = '/__ar/sinal') -> str:
    msg = f'POST\n{rota}\n{hashlib.sha256(corpo).hexdigest()}\n{ts}\n{unidade}'.encode()
    return hmac.new(bytes.fromhex(chave_hex), msg, hashlib.sha256).hexdigest()


corpo = json.dumps({'unidade': unidade, 'ip': origem or '127.0.0.1', 'nonce': os.urandom(16).hex(),
                    'maquina': 'a' * 32, 'nome': 'TESTE-CI', 'placa': 'sem serial confiavel'},
                   separators=(',', ':')).encode()
ts = str(int(time.time()))
if caso == 'valido':
    print(enviar(corpo, ts, assinar(token, corpo, ts)))
elif caso == 'assinatura-errada':
    print(enviar(corpo, ts, '0' * 64))
elif caso == 'corpo-adulterado':
    print(enviar(corpo.replace(b'TESTE-CI', b'INVASOR!'), ts, assinar(token, corpo, ts)))
elif caso == 'horario-velho':
    velho = str(int(time.time()) - 3600)
    print(enviar(corpo, velho, assinar(token, corpo, velho)))
elif caso == 'token-errado':
    print(enviar(corpo, ts, assinar('f' * 64, corpo, ts)))
elif caso == 'replay':
    a = assinar(token, corpo, ts)
    enviar(corpo, ts, a)
    print(enviar(corpo, ts, a))
elif caso == 'ip-diferente':
    c = corpo.replace(json.dumps(origem or '127.0.0.1').encode(), b'"203.0.113.99"')
    print(enviar(c, ts, assinar(token, c, ts)))
elif caso == 'outra-maquina':   # token copiado para outro computador (a unidade já está vinculada)
    c = corpo.replace(b'"' + b'a' * 32 + b'"', b'"' + b'b' * 32 + b'"')
    print(enviar(c, ts, assinar(token, c, ts)))
elif caso == 'horario-repetido':   # sinal legítimo, e outro com nonce novo e o MESMO horário
    enviar(corpo, ts, assinar(token, corpo, ts))
    c = corpo.replace(json.loads(corpo)['nonce'].encode(), os.urandom(16).hex().encode())
    print(enviar(c, ts, assinar(token, c, ts)))
elif caso == 'valido-versao':
    c = corpo[:-1] + b',"versao":"1.2.0"}'
    print(enviar(c, ts, assinar(token, c, ts)))
elif caso.startswith('teste'):
    T = '/__ar/teste'
    c = corpo
    if caso == 'teste-outra-maquina':
        c = corpo.replace(b'"' + b'a' * 32 + b'"', b'"' + b'b' * 32 + b'"')
    chave = 'f' * 64 if caso == 'teste-token-errado' else token
    sig = assinar(chave, c, ts, '/__ar/sinal' if caso == 'teste-com-sinal' else T)
    cod = enviar(c, ts, sig, T)
    vinc = '-'
    if cod == 200:
        try: vinc = json.loads(ultimo['corpo']).get('vinculo', '?')
        except ValueError: vinc = '?'
    print(cod, vinc)
else:
    sys.exit(f'caso desconhecido: {caso}')
