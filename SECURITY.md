# Política de segurança

Este projeto protege instalações do e-SUS PEC em produção. Uma forma de contornar a proteção, divulgada antes da correção, deixa municípios expostos.

## Como relatar uma falha

- **Não abra issue pública** nem PR com os detalhes da falha.
- Use o **relato privado do GitHub**: aba **Security** do repositório → **Report a vulnerability**.
- Descreva: versão do projeto (commit), versão do nginx e do e-SUS, configuração relevante (sem dados reais) e os passos para reproduzir.

Você recebe resposta assim que possível. Depois da correção publicada, o relato pode ser divulgado com o crédito a quem encontrou, se quiser.

## O que está no escopo

- Contornar o bloqueio do `/reset` ou das operações GraphQL de reset vindo de fora da rede liberada.
- Respostas que revelem informação interna (versões, caminhos, qual proteção está em uso).
- Falhas nos scripts de instalação, atualização e verificação (`instalar.sh`, `atualizar-nginx.ps1`, `verificar-nginx.*`, `pos-atualizacao.sh`).

## Fora do escopo

- Vulnerabilidades do próprio **nginx**: relate ao nginx ([nginx.org/en/security_advisories.html](https://nginx.org/en/security_advisories.html)). O projeto acompanha os avisos e atualiza sozinho.
- Vulnerabilidades do **e-SUS PEC**: relate ao Ministério da Saúde.

## Versões suportadas

Só a versão mais recente da branch `main`. Mantenha também o nginx atualizado (`ATUALIZACAO_AUTOMATICA=1`, padrão).
