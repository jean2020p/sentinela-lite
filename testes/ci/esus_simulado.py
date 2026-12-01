#!/usr/bin/env python3
"""e-SUS PEC simulado para os testes automáticos (só biblioteca padrão; Linux e Windows).

Responde como o PEC nos pontos que a proxy olha:
  GET  /               200  página inicial
  GET  /reset          200  "TELA DE RESET DO E-SUS" (se chegar aqui de fora, a proxy falhou)
  POST /api/graphql    200  ecoa o tamanho do corpo recebido
  GET  /erro500        500  (testa o erro genérico da proxy)
  GET  /redireciona    302  com corpo (a proxy deve devolver sem corpo)
  qualquer outro       200

Uso: python esus_simulado.py [porta=8080] [endereço=127.0.0.1]
"""
import http.server
import json
import sys


class Simulado(http.server.BaseHTTPRequestHandler):
    server_version = 'PEC-Simulado'

    def _resposta(self, codigo, corpo, tipo='text/html; charset=utf-8', extras=None):
        dados = corpo.encode('utf-8')
        self.send_response(codigo)
        self.send_header('Content-Type', tipo)
        self.send_header('Content-Length', str(len(dados)))
        for k, v in (extras or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(dados)

    def do_GET(self):
        caminho = self.path.split('?')[0].lower()
        if caminho.startswith('/reset'):
            return self._resposta(200, '<h1>TELA DE RESET DO E-SUS</h1>')
        if caminho == '/erro500':
            return self._resposta(500, '<h1>Erro interno do PEC (stack trace secreto)</h1>')
        if caminho == '/redireciona':
            return self._resposta(302, '<a href="/">corpo do redirecionamento</a>', extras={'Location': '/'})
        if caminho.startswith('/api/graphql'):
            return self._resposta(200, json.dumps({'data': {'via': 'GET'}}), 'application/json')
        return self._resposta(200, '<h1>e-SUS PEC simulado</h1>')

    do_HEAD = do_GET

    def do_POST(self):
        tamanho = int(self.headers.get('Content-Length') or 0)
        corpo = self.rfile.read(tamanho) if tamanho else b''
        if self.path.split('?')[0].lower().startswith('/api/graphql'):
            return self._resposta(200, json.dumps({'data': {'recebido': len(corpo)}}), 'application/json')
        return self._resposta(200, '<h1>POST recebido</h1>')

    def log_message(self, *args):
        pass


if __name__ == '__main__':
    porta = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
    endereco = sys.argv[2] if len(sys.argv) > 2 else '127.0.0.1'
    http.server.ThreadingHTTPServer((endereco, porta), Simulado).serve_forever()
