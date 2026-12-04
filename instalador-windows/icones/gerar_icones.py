"""Gera os ícones do instalador, do desinstalador, do agente e do restaurador (Windows).

Uso:  python instalador-windows/icones/gerar_icones.py   (requer Pillow)
Saída: instalador.ico, desinstalador.ico, agente.ico e restaurador.ico nesta pasta (16 a 256 px).
Desenho próprio e simples (escudo), livre como o resto do projeto.
"""
from pathlib import Path
from PIL import Image, ImageDraw

AQUI = Path(__file__).resolve().parent
TAMANHOS = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]


def escudo(cor_fundo, cor_borda, simbolo):
    n = 1024  # desenha grande e reduz (bordas suaves)
    im = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    contorno = [(512, 70), (880, 200), (860, 560), (512, 950), (164, 560), (144, 200)]
    d.polygon(contorno, fill=cor_borda)
    interno = [(512, 140), (812, 250), (796, 548), (512, 870), (228, 548), (212, 250)]
    d.polygon(interno, fill=cor_fundo)
    branco = (255, 255, 255, 255)
    if simbolo == "cadeado":
        d.rounded_rectangle([352, 470, 672, 720], radius=40, fill=branco)
        d.arc([392, 300, 632, 560], start=180, end=360, fill=branco, width=58)
        d.line([(421, 430), (421, 480)], fill=branco, width=58)
        d.line([(603, 430), (603, 480)], fill=branco, width=58)
        d.ellipse([482, 548, 542, 608], fill=cor_fundo)
        d.rectangle([497, 590, 527, 660], fill=cor_fundo)
    elif simbolo == "seta":   # agente: envia o IP para a maquina principal
        d.polygon([(512, 300), (690, 520), (580, 520), (580, 720), (444, 720), (444, 520), (334, 520)], fill=branco)
    elif simbolo == "voltar":   # restaurador: seta circular (volta a um backup)
        d.arc([332, 330, 692, 690], start=200, end=500, fill=branco, width=72)
        d.polygon([(300, 380), (440, 360), (360, 500)], fill=branco)
    else:  # "x"
        d.line([(380, 360), (644, 660)], fill=branco, width=90)
        d.line([(644, 360), (380, 660)], fill=branco, width=90)
    return im


def main():
    azul, azul_escuro = (37, 99, 235, 255), (23, 37, 84, 255)
    cinza, cinza_escuro = (100, 116, 139, 255), (30, 41, 59, 255)
    escudo(azul, azul_escuro, "cadeado").save(AQUI / "instalador.ico", sizes=TAMANHOS)
    escudo(cinza, cinza_escuro, "x").save(AQUI / "desinstalador.ico", sizes=TAMANHOS)
    escudo((22, 163, 74, 255), (20, 83, 45, 255), "seta").save(AQUI / "agente.ico", sizes=TAMANHOS)
    escudo((217, 119, 6, 255), (120, 53, 15, 255), "voltar").save(AQUI / "restaurador.ico", sizes=TAMANHOS)
    print("ícones gerados em", AQUI)


if __name__ == "__main__":
    main()
