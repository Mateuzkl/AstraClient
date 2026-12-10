---
name: build-and-cleanup
description: Aplique a política do projeto ao encerrar builds, testes, auditorias, extrações, empacotamentos e publicações no Windows ou Linux.
---

# Build e limpeza

## Política obrigatória de limpeza

Siga a [política de build e limpeza](../../../docs/BUILD_AND_CLEANUP_POLICY.md) no Windows e nas VPS Linux.
Inventarie os temporários e processos da tarefa, encerre os testes e remova
os intermediários descartáveis, inclusive após falhas. Preserve os arquivos
preexistentes, dados de produção, fontes, entregas finais e rollback. Antes
de encerrar, verifique a entrega, confira o espaço recuperado e registre
caminho, tamanho e motivo de qualquer temporário retido.
