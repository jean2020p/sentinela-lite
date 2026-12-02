"""QR Code em SVG, montado no servidor (sem JavaScript). A matriz vem do codificador da
segno (terceiros/segno, BSD); aqui só se desenha: um único <path> com um retângulo por
trecho escuro de cada linha, borda de 4 módulos (o mínimo da norma)."""
from .terceiros.segno import encoder


def svg(texto, modulo=6, borda=4):
    c = encoder.encode(texto, error="m", micro=False)
    m = c.matrix
    tam = len(m) + 2 * borda
    partes = []
    for y, linha in enumerate(m):
        x = 0
        while x < len(linha):
            if linha[x]:
                ini = x
                while x < len(linha) and linha[x]:
                    x += 1
                partes.append(f"M{ini + borda},{y + borda}h{x - ini}v1h-{x - ini}z")
            else:
                x += 1
    px = tam * modulo
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {tam} {tam}" width="{px}" height="{px}" '
            f'role="img" aria-label="QR Code para o aplicativo autenticador" shape-rendering="crispEdges">'
            f'<rect width="{tam}" height="{tam}" fill="#fff"/><path fill="#000" d="{"".join(partes)}"/></svg>')
