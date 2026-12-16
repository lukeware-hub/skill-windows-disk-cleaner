# Help text (`/windows-disk-cleaner help`)

Show this as-is (translate if the session language is not pt-BR), then add the usual next-step
suggestions. If a survey is running or a plan exists, add one line saying so (run folder, age).

```
Windows Disk Cleaner - comandos

Nada é apagado sem: levantamento -> estimativa de ganho -> sua confirmação.

/windows-disk-cleaner help
    Mostra esta ajuda. Não executa nada.

/windows-disk-cleaner analisar            (ou sem argumento)
    Levantamento só leitura: discos, temporários do Windows e de todos os usuários
    (com as subpastas que mais ocupam o %TEMP%), Windows Update, relatórios de erro,
    crash dumps, logs antigos, Lixeira, caches de navegadores, apps e ferramentas de dev
    (uv, npm, Go, pnpm, Playwright, Cypress, Gradle), lixo do Windows (logs antigos,
    temporários de serviços, cache dos apps da Loja), sobras na raiz do perfil e os logs
    antigos desta skill. Gera relatório com Id, tamanho e risco (Seguro / Atenção /
    Crítico) de cada item, mais uma lista só informativa de pastas grandes que nenhum
    item cobre. Pode levar vários minutos.

/windows-disk-cleaner limpar seguros
    Calcula quanto os itens Seguros vão liberar e pede confirmação. Só apaga depois do "sim".
    Lixeira, crash dumps, pastas personalizadas e pastas pessoais nunca entram aqui.

/windows-disk-cleaner limpar 1,6,8
    Mesmo fluxo, só para os Ids escolhidos do relatório. Itens Críticos são sempre recusados.

/windows-disk-cleaner simular 1,6,8
    Dry-run: mostra arquivo por arquivo o que seria apagado. Não apaga nada.

/windows-disk-cleaner detalhar 6
    Explica um item: caminho, tamanho, quantidade de arquivos, risco, impacto e
    subpastas que mais ocupam. Só leitura.

/windows-disk-cleaner pasta D:\builds, E:\tmp
    Analisa só essas pastas: existência, tipos de arquivo, programas/serviços que usam,
    risco e espaço recuperável. Em repositórios git (ou pastas com repositórios dentro)
    mostra alterações não commitadas, commits não enviados, stash e remoto; se algo
    se perderia, avisa "WORK WILL BE LOST". Exclusão só com aprovação item a item.

/windows-disk-cleaner status
    Andamento do levantamento/limpeza em execução, ou a última execução.

/windows-disk-cleaner relatório
    Mostra de novo o último relatório e o resultado da última limpeza.

/windows-disk-cleaner recuperar cleanmgr
    Mostra o que seria desfeito após uma limpeza do Disk Cleanup interrompida e só
    desfaz depois do seu "sim".

Também funciona em linguagem natural: "limpar disco", "liberar espaço", "C: cheio",
"o que posso apagar?", "analisar a pasta D:\builds".

Nunca apagados: C:\Windows (exceto Temp/Update/dumps/logs e as pastas de lixo listadas),
Program Files, boot e recuperação, pagefile/hiberfil, credenciais, .ssh e dados pessoais
sem aprovação. O registro nunca é editado, exceto o valor StateFlags0651 do Disk Cleanup
(sempre restaurado; o valor anterior fica num diário, então até uma execução interrompida é
desfeita na próxima, ou por "recuperar cleanmgr"). Itens novos do Windows nunca apagam nada que afete o Windows ou um app.
Nunca editados: configurações do Docker Desktop e o .wslconfig.
Logs de auditoria: %LOCALAPPDATA%\WindowsDiskCleaner\runs\<data>\
```

All file operations go through the scripts in `scripts/`. Do not improvise `Remove-Item -Recurse`,
`del /s`, `rd /s` or similar against system or user folders - the scripts carry the protection list,
the symlink/junction guard and the audit log; ad-hoc commands bypass all of that.

