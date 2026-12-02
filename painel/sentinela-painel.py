#!/usr/bin/env python3
"""Painel administrativo do Sentinela Lite. Uso: sentinela-painel.py <comando> (veja: ajuda)."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sentinela.cli import principal  # noqa: E402

if __name__ == "__main__":
    sys.exit(principal())
