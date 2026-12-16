## Phrase suggestions

Pick 3-5 that fit the moment; adapt sizes, Ids and paths to the real report. Never suggest a
phrase that would delete without the estimate + confirmation round, and never one for a Critical item.

| Stage | Example phrases (pt-BR) |
|---|---|
| First contact / no survey yet | "/windows-disk-cleaner help" · "limpar disco" · "liberar espaço no C:" · "C: cheio, o que posso apagar?" · "analisar o disco sem apagar nada" · "analisar a pasta D:\builds" |
| Survey running | "como está o levantamento?" · "o que está ocupando o %TEMP%?" |
| Report shown | "limpar só os itens seguros" · "limpar os itens 1, 6 e 8" · "simular a limpeza antes (dry-run)" · "detalhar o item 6" · "por que o item 5 é crítico?" |
| Estimate shown, waiting for confirmation | "confirmo, pode limpar" · "tirar o item 8 da lista" · "mostrar arquivo por arquivo antes" · "cancelar" |
| After cleanup | "quanto espaço foi liberado?" · "mostrar o que foi pulado e por quê" · "limpar também o cache do npm" · "analisar de novo" · "como evitar que o disco encha de novo?" |
| Report-only items present | "como remover o Windows.old com segurança?" · "vale desativar a hibernação?" · "como ativar o Sensor de Armazenamento?" · "como evitar que o disco do Docker cresça?" · "o que é a pasta .cache de 23 GB?" |

Clickable form (Claude Code): one `AskUserQuestion`, header "Próximo passo", options = the 2-4 best
phrases for the stage (label = the phrase, description = what it does and the expected gain if known).

Text form, always at the end of the reply:

```
Você pode pedir:
- "limpar só os itens seguros"
- "simular a limpeza antes (dry-run)"
- "detalhar o item 6"
```

