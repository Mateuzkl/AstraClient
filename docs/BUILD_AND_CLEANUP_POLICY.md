# Política de build e limpeza

Esta política é obrigatória no Windows e nas VPS Linux para compilação,
testes, auditoria, extração, empacotamento e publicação. Vale desde a
preparação até o encerramento, inclusive quando uma etapa falhar ou for
interrompida.

## Fluxo

Analisar → corrigir → compilar → testar → publicar → limpar → verificar.
Execute as etapas pertinentes à tarefa. Limpeza e verificação são etapas
de encerramento mesmo quando o trabalho parar antes da publicação.

1. Antes de gerar arquivos, registre o espaço livre nos volumes envolvidos
   e identifique o que já existia. Use caminhos de trabalho específicos da
   tarefa. Registre os caminhos absolutos dos temporários criados, bem como
   as instâncias, processos e bancos de teste iniciados.
2. Valide os resultados pelos fluxos normais do projeto. Após publicar,
   verifique os artefatos no destino e preserve o material de rollback.
3. No encerramento, inclusive em caso de erro, pare somente os processos e
   instâncias de teste registrados. Verifique que terminaram e que nenhum
   serviço de produção ou trabalho de outro operador foi afetado.
4. Confira cada caminho absoluto antes de remover. Apague somente
   temporários da tarefa que já cumpriram sua função. Verifique o estado
   do Git e preserve alterações legítimas antes de remover uma worktree
   ou clone. Use a remoção normal do Git para worktrees, sem forçar.
5. Confira o espaço em disco depois da limpeza e valide novamente os
   artefatos finais aplicáveis, com hashes ou o teste de funcionamento
   apropriado. Verifique que as saídas finais e os dados protegidos
   continuam presentes. Se o build falhou, registre a falha e confira
   a release anterior quando a tarefa tiver tocado em sua distribuição.
6. Informe o espaço recuperado por ambiente e o que foi validado.
   Para qualquer temporário retido, registre caminho, tamanho e motivo,
   inclusive quando o motivo for manter evidência de falha ou aguardar
   um desbloqueio. Distinga o tamanho removido da variação do espaço
   livre quando houver atividade concorrente.

## Temporários elegíveis

Pastas de staging e extração, builds de teste, arquivos `.obj` e `.o`,
`CMakeCache.txt`, `CMakeFiles`, intermediários do MSBuild, caches
descartáveis do vcpkg, worktrees e clones criados para a tarefa,
arquivos ZIP intermediários, instâncias do TFS e bancos descartáveis de
teste, scripts auxiliares temporários, saídas descartáveis de profiling,
pacotes intermediários do Auto Update e processos de teste.

Um caminho ou nome parecido com um temporário não comprova sua origem.
Resolva e valide o caminho dentro da área de trabalho atribuída. Evite
coringas, travessia por links simbólicos ou junctions e limpeza global
de cache. No Windows, use a mesma shell para conferir e remover os alvos.
No Linux, confirme o host e a raiz de staging antes da remoção. Para banco
ou instância de teste, confira a identidade registrada e a separação
da produção.

## Preservação obrigatória

Preserve source C++, datapack e Lua, assets oficiais, configurações,
banco de produção, binários finais Release, DLL final, launcher oficial,
Eldpack final, manifestos e objetos necessários ao Auto Update, chaves e
certificados, backups de rollback, relatórios técnicos, `AGENTS.md`,
Agent Skills e alterações legítimas do usuário. Arquivos preexistentes
exigem autorização específica para remoção, mesmo que sejam intermediários.

A tarefa só termina após remover os temporários descartáveis ou documentar
o motivo da retenção, conferir o espaço em disco e validar a preservação
das entregas aplicáveis.
