# skill-windows-disk-cleaner

[English](README.md) | Português

Um plugin do Claude Code com uma skill, `windows-disk-cleaner`: ela analisa e libera espaço em disco no **Windows 11**
com segurança.

Nada é apagado sem esta sequência: **levantamento, relatório de risco, estimativa de ganho, a sua confirmação
explícita**. Toda ação é registrada num log de auditoria.

## Sumário

- [Como funciona](#como-funciona)
- [Requisitos](#requisitos)
- [Instalação](#instalação)
- [Como usar](#como-usar)
- [O que ela limpa](#o-que-ela-limpa)
- [Caches de desenvolvimento](#caches-de-desenvolvimento)
- [Sobras na pasta do perfil](#sobras-na-pasta-do-perfil)
- [Pastas escolhidas e git](#pastas-escolhidas-e-git)
- [Docker Desktop e WSL](#docker-desktop-e-wsl)
- [Atualizar e desinstalar](#atualizar-e-desinstalar)
- [Nome antigo: windows-disk-cleaner](#nome-antigo-windows-disk-cleaner)
- [Limites](#limites)
- [Privacidade e segurança](#privacidade-e-segurança)
- [Referência dos scripts](#referência-dos-scripts)
- [Problemas comuns](#problemas-comuns)
- [Desenvolver e testar](#desenvolver-e-testar)
- [Licença](#licença)

## Como funciona

1. **Diagnóstico e análise** (`Invoke-DiskAnalysis.ps1`, só leitura): monta `plan.json`, `report.md` e `audit.csv`.
2. **Relatório**: itens agrupados em Seguro / Atenção / Crítico (Safe / Attention / Critical no plano), com Id,
   tamanho e notas, mais a parte só informativa "Pastas grandes não cobertas". Itens críticos são sempre recusados.
3. **Autorização**: você aprova Ids exatos. Lixeira, dumps de falha, pastas escolhidas, pastas pessoais, arquivos
   soltos na raiz do perfil e tudo marcado como "trabalho será perdido" sempre precisam de aprovação individual pelo
   nome.
4. **Estimativa e confirmação** (`Invoke-DiskCleanup.ps1` sem `-Confirmed` não muda nada): mostra o ganho esperado;
   você confirma.
5. **Execução** (`-Confirmed`): apaga só os itens aprovados, em paralelo (um trabalhador por pasta de primeiro
   nível). Itens de cache de desenvolvimento rodam o comando de limpeza da própria ferramenta.
6. **Relatório final**: espaço liberado por item, arquivos pulados e por quê, espaço livre do disco antes e depois.

Saída de toda execução: `%LOCALAPPDATA%\WindowsDiskCleaner\runs\<data-hora>\` (`plan.json`, `report.md`,
`audit.csv`, `result.json`). Execuções com mais de 7 dias são oferecidas para limpeza pelo item `SELF-RUNS`.

**Estimativas precisas.** O levantamento conta só o que a limpeza pode apagar de verdade. Arquivos somente leitura e
de sistema nunca são alterados pela limpeza, então o levantamento os deixa fora do tamanho e os lista como pulados
(`Read-only/system attribute (not altered)`), junto com os arquivos mais novos que o limite de idade. A estimativa
fica perto do ganho real; arquivos presos por um programa aberto ainda podem diminuir o ganho.

**Quem enche o `%TEMP%`.** Para o temp do Windows (`SYS-TEMP`) e o `%TEMP%` de cada usuário (`USR-TEMP`), a nota
mostra as 5 maiores subpastas e quantos arquivos (e bytes) são mais novos que 24 h. Muitos arquivos novos significam
que um programa ainda escreve ali todo dia: a nota diz o nome da pasta para você achar o programa. Esses arquivos
novos são mantidos e passam a poder ser apagados um dia depois.

## Requisitos

| Precisa de | Para quê |
| --- | --- |
| Windows 11 | a skill usa caminhos e ferramentas do Windows |
| PowerShell 7 (`pwsh`) | roda os scripts de análise e limpeza |
| [Claude Code](https://claude.com/claude-code) | roda a skill |
| Terminal de administrador (recomendado) | sem ele, pastas do sistema e perfis de outros usuários são puladas (avisadas, nunca forçadas); a compactação de discos do Docker/WSL e o `Get-VHD` precisam dele |
| `git` no PATH (opcional) | confere se pastas escolhidas têm trabalho git não salvo; sem ele, uma pasta git é tratada como "trabalho será perdido" |
| `uv`, `npm`, `go`, `pnpm` (opcional) | cada item de cache nativo só aparece quando a ferramenta está no PATH |
| Pester 5 (só para rodar os testes) | suíte de testes em `tests/` |

Instale o PowerShell 7 se `pwsh -v` falhar:

```powershell
winget install Microsoft.PowerShell
```

## Instalação

**Opção A: dentro do Claude Code** (digite na caixa de mensagem):

```
/plugin marketplace add lukeware-hub/skill-windows-disk-cleaner
/plugin install skill-windows-disk-cleaner@skill-windows-disk-cleaner
```

**Opção B: pelo terminal:**

```
claude plugin marketplace add lukeware-hub/skill-windows-disk-cleaner
claude plugin install skill-windows-disk-cleaner@skill-windows-disk-cleaner
```

**Opção C: peça ao Claude.** Diga: "instala o plugin skill-windows-disk-cleaner do marketplace
lukeware-hub/skill-windows-disk-cleaner". O Claude roda os comandos da opção B.

Depois **abra uma sessão nova do Claude Code** (ou reinicie o app) para a skill carregar. Para conferir, rode
`claude plugin list`: deve aparecer `skill-windows-disk-cleaner@skill-windows-disk-cleaner`, ativo.

## Como usar

Digite o comando, ou só peça com palavras simples ("limpar disco", "C: cheio", "o que posso apagar?"). O comando é
`/skill-windows-disk-cleaner:windows-disk-cleaner` seguido de uma destas partes:

| Parte do comando | O que faz |
| --- | --- |
| `help` | Mostra a ajuda. Não executa nada. |
| `analisar` | Levantamento e relatório só de leitura. Pode levar vários minutos. |
| `limpar seguros` | Estimativa de todos os itens Seguros, depois pede confirmação. |
| `limpar 1,6,8` | Mesmo fluxo para os Ids escolhidos do relatório. |
| `simular 1,6,8` | Simulação: lista o que seria apagado. Não apaga nada. |
| `detalhar 6` | Explica um item (caminho, tamanho, risco, maiores subpastas). |
| `pasta D:\builds` | Levanta só as pastas indicadas (com checagem de git). |
| `status` | Andamento de um levantamento em curso ou da última execução. |
| `relatório` | Mostra de novo o último relatório e o resultado da limpeza. |

A skill fala o idioma da sua sessão (o texto embutido dela é pt-BR). Toda resposta mostra os fatos em tabelas de
linguagem simples, para quem não é técnico entender.

## O que ela limpa

- Arquivos temporários (do Windows e de todo perfil de usuário), sobras do Windows Update, relatórios de erro, dumps
  de falha, logs antigos
- Lixeira
- Caches de navegadores e apps (Chrome, Edge, Brave, Firefox, Teams, Discord, VS Code)
- Caches de desenvolvimento: npm, npx, pip, yarn, NuGet, pnpm, navegadores do Playwright, Cypress, Gradle e (pelo
  comando de cada ferramenta) uv, npm, cache de build do Go, cache de módulos do Go, store do pnpm
- Sobras na pasta do seu perfil: cópias temporárias órfãs de `.claude.json` e arquivos soltos antigos deixados por
  agentes e scripts
- Lixo do Windows (regra de não causar impacto, só itens novos): logs antigos de instalação, atualização e depuração
  do Windows, pastas temporárias de serviços do Windows, cache da Área de Trabalho Remota, sobras de solucionadores
  de problemas e de gravação de disco, cache e temp web de apps da Loja, e o item nativo da Limpeza de Disco
  `Active Setup Temp Folders` ("Arquivos temporários de instalação": sobras em `msdownld.tmp` de instaladores que
  não estão mais rodando)
- Os logs de execuções antigas da própria skill
- Pastas que você indicar, incluindo repositórios git e worktrees (conferidas antes: proteção, links simbólicos,
  programas em uso, serviços, trabalho git não salvo)
- Docker Desktop: containers parados, imagens sem uso e cache de build (só o contexto local `desktop-linux`), mais
  clusters locais k3d/kind parados há muito tempo
- Distros WSL2: cache do apt, arquivos antigos do journal, arquivos antigos de `/tmp`
- Discos virtuais do Docker e do WSL (`.vhdx`): compactados para o espaço liberado por dentro voltar ao Windows

Ela também **informa, sem mexer**, as pastas grandes que nenhum item cobre (por exemplo `.cache`, `.claude`) e o
limite de tamanho do disco de dados do Docker. Cada item recebe uma classe de risco: **Seguro**, **Atenção** ou
**Crítico**.

## Caches de desenvolvimento

| Chave | O quê | Como é limpo | Depois de limpar |
| --- | --- | --- | --- |
| `DEV-UV` | cache de pacotes do uv (`uv cache dir`) | `uv cache clean` | o próximo `uv sync`/instalação baixa os pacotes de novo |
| `DEV-NPMCACHE` | `_cacache` do npm (`npm config get cache`) | `npm cache clean --force` | instalações offline precisam de rede |
| `DEV-GOBUILD` | cache de build do Go (`go env GOCACHE`) | `go clean -cache` | o próximo build recompila tudo |
| `DEV-GOMOD` | cache de módulos do Go (`go env GOMODCACHE`) | `go clean -modcache` (os arquivos são somente leitura, então só o Go consegue remover) | o próximo build baixa os módulos de novo |
| `DEV-PNPMSTORE` | store de conteúdo do pnpm (`pnpm store path`) | `pnpm store prune` | remove só pacotes que nenhum projeto usa |
| `USR-NPM` | `npm-cache\_cacache` | apagar arquivos | plano B quando o `npm` não está no PATH; fica de fora quando o `DEV-NPMCACHE` existe, para o cache não ser contado duas vezes |
| `USR-NPX` | `npm-cache\_npx` (mais de 24 h) | apagar arquivos | o próximo `npx` baixa de novo |
| `USR-NPMLOGS` | `npm-cache\_logs` (mais de 24 h) | apagar arquivos | nada |
| `USR-PIP`, `USR-YARN`, `USR-NUGET`, `USR-PNPM` | caches do pip, do Yarn v1, HTTP do NuGet e de metadados do pnpm | apagar arquivos | os pacotes são baixados de novo |
| `USR-PLAYWRIGHT` | navegadores do `ms-playwright` | apagar arquivos | `npx playwright install` baixa de novo |
| `USR-CYPRESS` | binários em `Cypress\Cache` | apagar arquivos | o próximo `npm install` / `npx cypress install` baixa de novo |
| `USR-GRADLE` | `.gradle\caches` | apagar arquivos | o próximo build baixa as dependências de novo; rode `gradle --stop` antes |

Itens nativos (`DEV-*`, método `NativeCommand`) só são oferecidos para o usuário que roda o levantamento, só quando a
ferramenta está no PATH e a pasta de cache existe e não está vazia. O levantamento mede a pasta só lendo; a limpeza
mede de novo depois do comando para informar o ganho real. O comando e os argumentos vêm sempre do catálogo, nunca do
`plan.json`. Em `-DryRun` o comando é mostrado, nunca executado. Um comando ainda rodando depois de 1 hora é avisado
como erro; o processo não é encerrado. O `DEV-NPMCACHE` mede só o `_cacache`, porque é só isso que o
`npm cache clean --force` esvazia; `_npx` e `_logs` são os itens separados `USR-NPX` e `USR-NPMLOGS`.

## Sobras na pasta do perfil

A raiz do perfil tem dados pessoais, então a skill normalmente nunca apaga ali. Dois itens estreitos são a exceção.
Eles olham só **arquivos soltos direto na raiz do perfil** (nunca subpastas), só por padrão de nome, e todo nome
passa também por uma lista fixa de proteção.

| Chave | Risco | Pega | Idade |
| --- | --- | --- | --- |
| `USR-ATOMICTMP` | Seguro | `.claude.json.tmp.*`, `.claude.json.*.tmp` (cópias temporárias órfãs que o Claude Code deixa ao salvar o `.claude.json`) | mais de 24 h |
| `USR-ROOTSCRATCH` | Atenção, aprovação individual | `*.txt`, `*.log`, `*.out`, `*.err`, `*.tsv`, `*.sha`, `*.tar`, `.claude.json.bak*`, `.claude.json.backup-*` | mais de 7 dias |

Nunca pega, seja qual for a idade: `.claude.json`, `.claude.json.backup`, `.gitconfig`, `.npmrc`, `.wslconfig`,
históricos de shell, `.viminfo`, `skills-lock.json`, `AGENTS.md`, `CLAUDE.md`, qualquer `*.md`, `*.patch`, `*.diff`,
hives do registro (`NTUSER*`) e arquivos ocultos de sistema. O relatório lista pelo nome os arquivos do
`USR-ROOTSCRATCH` para você decidir.

## Pastas escolhidas e git

`pasta <caminho>` (ou `-CustomPath`) confere cada pasta antes de oferecer: listas de proteção, links simbólicos e
junções, tipos de arquivo, programas em uso e serviços do Windows que usam a pasta. Pastas escolhidas sempre precisam
de aprovação individual.

Quando a pasta é um **repositório git ou worktree**, o levantamento também lê o estado do git (só leitura):

- mudanças não commitadas (`git status --porcelain`)
- commits em **qualquer** branch local que nenhum remoto tem
- commits só num HEAD solto (detached)
- entradas de stash
- se existe um remoto
- worktrees ligados fora da pasta que quebrariam

Num **worktree**, as branches e o stash ficam no repositório pai, que é mantido, então só mudanças não commitadas e
commits só do HEAD solto contam como perda. Num **repositório**, todos os itens acima contam. Se o git não existe ou
o estado dele não pode ser lido, a pasta é tratada como perda.

Se algo fosse perdido, a nota começa com **`WORK WILL BE LOST:`**, o item do plano recebe `GitRisk = 'Loss'`, a
estimativa imprime `GIT_LOSS=<ids>`, e ele só pode ser aprovado sozinho, pelo nome, nunca em lote. Uma pasta limpa
cujos commits todos existem num remoto recebe `GitRisk = 'None'` e a nota diz que dá para clonar de novo.
Repositórios aninhados em qualquer profundidade também são conferidos, e a nota resume quantos perderiam trabalho.
Arquivos ignorados pelo git que nenhum remoto tem (como `.env` ou um banco local) contam como perda; os que se
regeneram, como `node_modules`, não. Logo antes de apagar, a limpeza lê o estado do git de novo (`GitRecheck` no
`audit.csv`).

Quando um item git aprovado é apagado:

- Arquivos somente leitura **dentro da pasta `.git`** dessa pasta e de cada repositório aninhado nela têm o atributo
  de somente leitura tirado logo antes de apagar, para não sobrar resíduo. Cada um é registrado como `ClearReadOnly`
  no `audit.csv`. É o único lugar em que a skill muda um atributo: nunca em arquivos de sistema, nunca fora da pasta
  aprovada, e só nos repositórios que a análise listou (a limpeza recusa o item se eles mudaram).
- Subpastas vazias são removidas de baixo para cima (registrado como `RemoveEmptyDir`), e a própria pasta se ela
  ficar vazia, a menos que seja uma pasta pessoal (como Documentos ou Downloads) ou um local protegido.
- Num worktree, só a pasta de metadados dele no repositório pai é removida, para o git esquecer o worktree apagado.
  Outros worktrees (por exemplo um num drive desconectado) nunca são tocados, e um worktree travado é deixado em
  paz.

### Pastas grandes não cobertas (só informação)

No fim do levantamento, o relatório lista toda pasta de pelo menos 1 GB direto em cada perfil, em `AppData\Local` e
em `AppData\Roaming` que nenhum item cobre, com o tamanho (as suas pastas de dados, como Documentos, Imagens,
Downloads, Área de Trabalho, OneDrive, `source` e `repos`, nunca são medidas nem listadas) e uma dica para nomes
conhecidos. Essas linhas não têm Id e nunca são apagadas. Pule essa etapa, que pode ser lenta, com
`-SkipBigFolders`.

## Docker Desktop e WSL

Limpar dentro do Docker ou de uma distro WSL libera espaço **só dentro do disco virtual dele**. O Windows recebe esse
espaço de volta quando o item de compactação correspondente roda, então aprove os dois juntos.

| Item | O que acontece |
| --- | --- |
| Containers parados | removidos um a um com `docker rm`; containers e volumes de clusters são mantidos |
| Imagens sem uso | `docker image prune -a`; imagens usadas por algum container são mantidas |
| Cache de build | `docker builder prune -a`; o próximo build fica mais lento |
| Kubernetes local | clusters k3d/kind: rodando ou parados há menos de 30 dias são protegidos; os mais antigos podem ser apagados pela CLI própria depois da aprovação pelo nome; Kubernetes do Docker Desktop e minikube só são informados |
| Volumes | listados com o tamanho; **nunca apagados** |
| Lixo de sistema do WSL | `apt-get clean`, journal com mais de 7 dias, arquivos de `/tmp` com mais de 24 h; pastas pessoais nunca são tocadas |
| Compactação | para o Docker Desktop pela CLI dele, roda `wsl --shutdown`, depois `Optimize-VHD` (plano B `diskpart compact vdisk`); se há containers ou distros rodando, pausa e pergunta antes; precisa de terminal de administrador |
| Limite de tamanho do disco (`DOCKER-DISKCAP`) | só informação: tipo, tamanho máximo e tamanho do arquivo `docker_data.vhdx`, e como o limite funciona no seu backend |

Segurança: os comandos do Docker usam sempre o contexto local `desktop-linux` e recusam contextos remotos (ssh/tcp).
Por padrão o levantamento só mede motores que já estão rodando; ele só inicia o Docker Desktop ou uma distro parada
com `-InspectContainers`, depois que você concordar. Não inicie o Docker quando o C: está quase cheio: o disco
virtual dele cresce.

### Tamanho do disco de dados do Docker

Com o **backend WSL 2** (o padrão), o `docker_data.vhdx` é um disco dinâmico com máximo de 1 TB, e nada limita abaixo
disso:

- O limite de disco do Docker Desktop (`DiskSizeMiB`) vale **só para o backend Hyper-V**. No WSL 2 a página de
  Recursos diz que os limites são gerenciados pelo Windows e não mostra limite de disco.
- O `defaultVhdSize` de `[wsl2]` no `.wslconfig` **não** vale para o `docker_data.vhdx`. Verificado no Docker Desktop
  4.100.1 com WSL 2.7.10: um disco recriado com `defaultVhdSize=100GB` continuou com máximo de 1024 GB.
- Editar o `settings-store.json` na mão não resolve: no Docker Desktop 4.98 o valor foi rejeitado (`converting
  DiskSizeMiB from type float64 to expected int type`).

O arquivo só cresce com o uso. Mantenha pequeno com os itens de prune do Docker mais o `DOCKER-COMPACT`, com
regularidade. O backend Hyper-V respeita o `DiskSizeMiB`, mas perde o suporte a GPU do WSL 2. A skill nunca edita o
`.wslconfig` nem o `settings-store.json`. Um reset completo (Docker Desktop > Troubleshoot > Clean / Purge data)
apaga todas as imagens, containers e **volumes**; a skill nunca faz isso, você faz por conta própria se quiser.

## Atualizar e desinstalar

Atualizar (depois abra uma sessão nova):

```
claude plugin marketplace update skill-windows-disk-cleaner
claude plugin update skill-windows-disk-cleaner@skill-windows-disk-cleaner
```

Desinstalar:

```
claude plugin uninstall skill-windows-disk-cleaner@skill-windows-disk-cleaner
claude plugin marketplace remove skill-windows-disk-cleaner
```

## Nome antigo: windows-disk-cleaner

Até a versão 0.4.0 este plugin se chamava `windows-disk-cleaner`. Se você instalou com esse nome, tire a instalação
antiga e instale de novo com os comandos acima:

```
claude plugin uninstall windows-disk-cleaner@windows-disk-cleaner
claude plugin marketplace remove windows-disk-cleaner
```

A skill é a mesma; só o nome do plugin mudou, então agora ela aparece como
`skill-windows-disk-cleaner:windows-disk-cleaner`. Se você tinha uma cópia manual em `~/.claude/skills`, apague para a
skill não carregar duas vezes.

## Limites

- Só Windows 11. Precisa do PowerShell 7.
- Sem terminal de administrador, pastas do sistema e perfis de outros usuários são puladas (avisadas, nunca
  forçadas).
- Arquivos em uso, somente leitura e sem acesso são pulados, nunca forçados, então o ganho real pode ser menor que a
  estimativa.
- Limitação conhecida do `CM-SETUPTMP`: o diário do registro é por usuário (`%LOCALAPPDATA%`), enquanto o bloqueio e
  os valores do registro valem para a máquina toda, então outra conta de administrador não o vê.
- Não oferecido pela regra de não causar impacto: o item da Limpeza de Disco `Windows Upgrade Log Files`.

As [notas de release](https://github.com/lukeware-hub/skill-windows-disk-cleaner/releases) e o `CHANGELOG.md` dizem o
que mudou em cada versão.

## Privacidade e segurança

- Nunca são apagados: `C:\Windows` (exceto Temp, downloads do Update, dumps, logs antigos e as pastas restritas de
  lixo do Windows abaixo), Program Files, boot e recuperação, hives do registro, `pagefile.sys`, `hiberfil.sys`,
  credenciais, `.ssh`, `.gnupg`, configurações de CLIs de nuvem e dados pessoais sem aprovação.
- A raiz do perfil só é tocada por `USR-ATOMICTMP` e `USR-ROOTSCRATCH`: arquivos soltos, padrões de nome fixos, lista
  de proteção fixa, sem subpastas.
- Links simbólicos e junções nunca são seguidos nem apagados.
- Cada arquivo é conferido logo antes de apagar. Um arquivo fora da raiz aprovada aborta a execução inteira.
- Arquivos em uso, somente leitura e sem acesso são pulados, nunca forçados. Uma exceção estreita: arquivos somente
  leitura dentro da pasta `.git` de um item git que você aprovou pelo nome (registrado como `ClearReadOnly`). Sem
  troca de dono, sem parar serviços, sem encerrar processos (só uma compactação de disco virtual aprovada para o
  Docker Desktop com calma e roda `wsl --shutdown`).
- Temporários só se tiverem mais de 24 h, downloads do Windows Update com mais de 10 dias, logs com mais de 30 dias,
  arquivos soltos da raiz do perfil e logs de execuções antigas com mais de 7 dias.
- As pastas de lixo do Windows têm padrões restritos: pastas temporárias de serviços (`ServiceProfiles\LocalService`
  / `NetworkService` e `config\systemprofile` `AppData\Local\Temp`, arquivos com mais de 24 h), nove subpastas de
  `Windows\Logs` e `Panther` (`*.log *.etl *.txt`, mais `*.cab` em `Logs`, com mais de 30 dias; `*.xml` do Panther
  nunca), `setupapi.*.log` rotacionados direto em `Windows\INF` e `*.log *.bak` direto em `Windows\Debug` (mais de 30
  dias), e em cada perfil só `Packages\*\AC\INetCache`, `AC\Temp` e `TempState` de apps da Loja que não são do
  sistema (arquivos com mais de 24 h; pastas mantidas). Os mesmos limites valem para pastas escolhidas.
- O registro nunca é editado, com uma exceção: uma execução aprovada do `CM-SETUPTMP` (só administrador) escreve
  `StateFlags0651` no item aprovado da Limpeza de Disco, anota o valor anterior antes e sempre restaura depois (uma
  execução interrompida no meio é restaurada pela próxima, a partir do diário). Ela se recusa a rodar se outro item
  já tem esse valor ou se alguma chave de item não puder ser lida. Se uma execução for recusada ou a análise mostrar
  `CM-JOURNAL` (uma execução inacabada), `Invoke-DiskCleanup.ps1 -RecoverCleanMgr` (administrador; primeiro o plano,
  depois `-Confirmed -ExpectSource <RECOVERY_SOURCE> -ExpectActions <RECOVERY_PLAN>` com os valores que o plano
  imprimiu) restaura os valores do diário ou, sem diário utilizável, remove só valores `StateFlags0651` do tipo DWORD
  2 e mantém qualquer outro. Um diário inutilizável é renomeado para `<diário>.unusable-<data-hora>`, nunca apagado.
- Componentes do Windows usam só ferramentas nativas: `Clear-RecycleBin`, `Delete-DeliveryOptimizationCache`,
  `DISM /StartComponentCleanup` (nunca `/ResetBase`), `cleanmgr /sagerun`. Caches de desenvolvimento com comando de
  limpeza próprio usam esse comando.
- Tudo o que perderia trabalho git não salvo é marcado com `WORK WILL BE LOST:` e precisa de aprovação pelo nome.
- Toda execução grava um log de auditoria (`audit.csv`) na pasta de dados locais do seu usuário. Nada é enviado para
  fora.

## Referência dos scripts

Chame sempre por `pwsh -NoProfile -Command "& '<script>' ..."`: o `pwsh -File` não entende listas como
`-CustomPath a,b` ou `-Approve 1,2,3`.

`Invoke-DiskAnalysis.ps1` (só leitura):

| Parâmetro | O que faz |
| --- | --- |
| `-CustomPath <caminhos>` | analisa também estas pastas (com checagem de git) |
| `-SkipBuiltIn` | só as pastas escolhidas |
| `-AnalyzeComponentStore` | mede o component store com o DISM (lento, administrador) |
| `-SkipContainers` | pula Docker Desktop e WSL |
| `-InspectContainers` | inicia o Docker Desktop / distros paradas para medir (não apaga nada) |
| `-SkipBigFolders` | pula a parte "Pastas grandes não cobertas" |
| `-OutDir <pasta>` | grava a execução aqui em vez de `%LOCALAPPDATA%\WindowsDiskCleaner\runs\<data-hora>` |

`Invoke-DiskCleanup.ps1`:

| Parâmetro | O que faz |
| --- | --- |
| `-PlanPath <plan.json>` | plano da análise (obrigatório) |
| `-Approve <ids>` | Ids dos itens a limpar |
| `-ApproveAllSafe` | todo item embutido Seguro; pastas escolhidas e itens que pedem aprovação individual nunca entram |
| `-DryRun` | lista o que aconteceria, não muda nada |
| `-Confirmed` | apaga de verdade; só depois que você confirmou a estimativa mostrada |
| `-ThrottleLimit <n>` | trabalhadores em paralelo para itens de arquivos (padrão: número de CPUs) |
| `-MaxUnexpectedErrors <n>` | aborta depois desse número de erros inesperados (padrão 20) |
| `-AllowShutdown` | deixa uma compactação parar containers / distros em execução (só depois que você concordar) |

Campos de cada item do plano: `GitRisk` (`None`/`Loss`), `GitKind` (`Repo`/`Worktree`/`Submodule`/vazio),
`GitParent`, `IndividualApproval`, `RootFilesOnly`, `Exclude`, `ExcludeDirs`, `FileList`. Itens `NativeCommand`
também têm `Tool`, `Command`, `MeasurePath`; o `DOCKER-DISKCAP` tem `VhdType`, `VhdMaxBytes`. Topo do plano:
`BigFolders` (só informação, fora de `Items`, sem Id). Saída da estimativa: `GIT_LOSS=<ids>`.

Ações do `audit.csv`: `ClearReadOnly` (`Done`/`WouldClear`), `RemoveEmptyDir`, `RemoveWorktreeAdmin`
(`Done`/`Skipped`/`Error`/`WouldRun`), `NativeCommand: <cmd>`, `GitRecheck`, `RegistrySet`, `RegistryRestore`;
resultados `Superseded` e `InfoOnly`.

Para acrescentar alvos de limpeza, edite `skills/windows-disk-cleaner/scripts/DiskCleaner.Targets.ps1`. Um alvo
`Files` precisa apontar para dentro da lista permitida ou para fora de toda raiz protegida, senão a análise o
reclassifica como Crítico. Um alvo `NativeCommand` precisa de `Tool`, `PathArgs` e `CleanArgs` (e `MeasureSub` quando
o comando esvazia só uma subpasta).

## Problemas comuns

- **A skill não aparece**: abra uma sessão nova e confira `claude plugin list`.
- **`pwsh` não encontrado**: instale o PowerShell 7 (veja Requisitos) e abra um terminal novo.
- **Pastas do sistema ou de outros usuários puladas**: rode o Claude Code num terminal elevado (administrador).
- **Levantamento lento**: `%TEMP%` ou caches enormes levam minutos; espere o aviso de conclusão. Use
  `-SkipBigFolders` para pular a lista de pastas grandes.
- **Ganho real menor que a estimativa**: arquivos em uso, ou escritos entre o levantamento e a limpeza, são pulados.
- **O `%TEMP%` enche de novo todo dia**: leia a nota do `USR-TEMP`; ela diz a subpasta com mais arquivos novos.
- **Falta um item de cache de desenvolvimento**: a ferramenta não está no PATH do usuário que roda o levantamento, ou
  o cache está vazio.
- **Uma pasta git diz `WORK WILL BE LOST:`**: faça commit, push ou stash e push do trabalho listado antes, ou
  aprove pelo nome sabendo que ele será perdido.
- **O disco do Docker mantém o máximo de 1 TB**: esperado no WSL 2, veja
  [Tamanho do disco de dados do Docker](#tamanho-do-disco-de-dados-do-docker).

## Desenvolver e testar

A suíte usa Pester 5 e só cria e apaga arquivos nas próprias pastas temporárias.

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck   # uma vez
pwsh -NoProfile -File .\tests\Run-Tests.ps1
pwsh -NoProfile -File .\tests\Run-Tests.ps1 -PesterVersion 5.7.1   # escolher um Pester
claude plugin validate .
```

O `Run-Tests.ps1` sai com código diferente de zero quando um teste falha. Roda no Pester 5 e 6 (243 testes na 0.4.0).
Os testes cobrem a camada de proteção (raízes críticas, ancestrais, raízes pessoais, lista permitida, junções, nomes
reservados), a regra de nomes da raiz do perfil e a lista de proteção, a exclusão de somente leitura nas estimativas,
a classificação do git (sujo, não enviado em outra branch, sem remoto, worktrees), o tratamento de somente leitura
do `.git` e a remoção de pastas vazias presa à pasta aprovada, e a descoberta de ferramentas nativas.

Estrutura:

```
.claude-plugin/        manifestos do plugin e do marketplace
skills/windows-disk-cleaner/
  SKILL.md             instruções da skill
  scripts/             análise, limpeza, camada de segurança, catálogo de alvos, módulo Docker/WSL
tests/                 suíte Pester 5 e Run-Tests.ps1
CHANGELOG.md           histórico de versões
```

## Licença

[MIT](LICENSE)
