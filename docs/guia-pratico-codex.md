# Guia prático do DEVWORKS Harness com Codex

Neste guia você instala o Harness em um projeto, usa as cinco skills no Codex e executa uma fase aprovada pelo Ralph. O exemplo de manutenção acompanha um filtro de inscrições até a revisão do código.

**Onde digitar** — Execute os blocos `bash` no terminal. Cole os blocos que começam com `$` na conversa do Codex. O Ralph é o executor do Harness e usa o Codex como engine de implementação e verificação.

## 1. Escolha por onde começar

| Sua situação | Sequência recomendada |
|---|---|
| Portal existente, documentação ausente ou desatualizada | `$ai-context` → `$plan` → `$task-builder` → Ralph |
| Projeto já documentado, nova funcionalidade ou correção | `$plan` → `$task-builder` → Ralph |
| Ideia nova, regras ainda em discussão | `$init` → `$plan` → `$task-builder` → Ralph |
| Projeto novo com documento de requisitos (PRD) completo | `$prd-builder` → revisar o plano do MVP → `$task-builder` → Ralph |

Você pode parar depois de qualquer etapa para revisar os arquivos. Para apenas documentar um portal, basta usar `$ai-context`.

## 2. Instale o Harness no projeto

### Prepare o terminal

Use Git, Python 3, Bash 4 ou superior e a CLI do Codex. O Ralph usa arrays associativos do Bash. No macOS, se aparecer Bash 3, instale uma versão atual com `brew install bash` e coloque `$(brew --prefix)/bin` no início do `PATH`.

```bash
git --version
python3 --version
bash --version
codex --version
```

Se faltar a CLI e você já tiver Node.js com npm, execute `npm install -g @openai/codex`. Confira a sessão com `codex login status`. Se estiver desconectado, execute `codex login` e conclua a autenticação. Consulte o [guia oficial do Codex CLI](https://developers.openai.com/codex/cli/).

### Defina a origem e o destino

**HARNESS** é a pasta que contém o instalador. **PROJETO** é o repositório que receberá as skills e onde o código será alterado. Ajuste os caminhos e mantenha o mesmo terminal aberto.

Se ainda não tiver o Harness, clone-o uma vez na pasta onde guarda seus projetos.

```bash
git clone https://github.com/ArthurDevWorks/devworks-harness.git
```

Exemplo para o MAMP, usando um nome fictício para o portal.

```bash
HARNESS="/Applications/MAMP/htdocs/devworks-harness"
PROJETO="/Applications/MAMP/htdocs/meu-portal"
```

Somente para um projeto novo, crie a pasta e inicialize o Git com `git init "$PROJETO"`. Para um projeto existente, use a raiz do repositório.

```bash
git -C "$PROJETO" rev-parse --show-toplevel
git -C "$PROJETO" status --short --branch
ls "$HARNESS"/skills/*/SKILL.md
```

Confirme a raiz e as cinco skills da seção 1. Se faltar `prd-builder`, confira a versão da origem antes de continuar.

### Confira antes de copiar

```bash
"$HARNESS/scripts/install-platform.sh" --platform codex --scope project --root "$PROJETO" --check
```

Confira se os destinos exibidos ficam dentro de `PROJETO`. O `--check` verifica a CLI e mostra os caminhos sem instalar. Ele não testa o login nem detecta conflitos com arquivos personalizados.

**Antes de instalar**, preserve alterações locais. O instalador pode sobrescrever skills, scripts e `config/coding-style-profile.md`. Também redefine a lista de engines em `config/harness.json`. Em projetos com várias engines, o comando abaixo deixa somente o Codex habilitado.

```bash
"$HARNESS/scripts/install-platform.sh" --platform codex --scope project --root "$PROJETO"
```

### Valide a instalação

```bash
cd "$PROJETO" && pwd
find .agents/skills -name SKILL.md | sort
python3 -m json.tool config/harness.json
scripts/ralph.sh --help
git status --short
```

Confira as cinco pastas em `.agents/skills/` e a lista `"engines": ["codex"]`. Em uma instalação nova, mantenha os modelos em branco e as filas vazias para usar o padrão da CLI. Se já havia configuração, confira também `models.priority_queue` e `models.verify_queue` para evitar rotas de outras engines.

O escopo `project` inclui o Ralph e o painel web. A opção `--scope user` deste instalador copia somente as skills para `~/.codex/skills/` quando usada sem `--root`. Para seguir o guia, use `project`.

## 3. Use as skills no Codex

Abra o Codex na raiz do projeto.

```bash
cd "$PROJETO" && codex
```

Na CLI, digite `/skills` para conferir a lista ou `$` para selecionar uma skill. Se a sessão já estava aberta durante a instalação, reabra-a na pasta do projeto. Veja também a [documentação de skills do Codex](https://developers.openai.com/codex/skills/).

### `$ai-context` — documentar um projeto existente

Use quando precisar entender o que o sistema já faz. A skill consulta o código, os testes e as configurações disponíveis. Ela escreve apenas documentação e preserva arquivos manuais por padrão.

```text
$ai-context Documente este portal Joomla a partir do código atual.
Identifique como o SmartEventos lista inscrições, verifica permissões
e aplica filtros. Cite os arquivos que comprovam cada regra.
Preserve documentos manuais e informe o que não conseguiu confirmar.
```

**Revise** `AGENTS.md`, `CLAUDE.md` e os documentos de `docs/agents/`, especialmente `domain_rules.md` e `architecture.md`. Confira a lista de arquivos ignorados. Use `$ai-context --adopt` apenas se quiser incorporar documentos manuais à documentação gerenciada pela skill.

### `$init` — organizar uma ideia antes de desenvolver

Use quando ainda estiver decidindo o que entra na primeira versão. A skill propõe a estrutura de dados e as fases sem criar a aplicação, executar migrations ou fazer commits.

```text
$init Quero um sistema de reservas de salas. Associados consultam
horários e reservam uma sala. A administração pode cancelar reservas.
O MVP deve impedir conflitos de horário. Pagamentos ficam para depois.
Registre as dúvidas sobre permissões e cancelamento antes de fechar o MVP.
```

**Revise** os quatro arquivos em `.spec/init/`.

| Arquivo | O que conferir |
|---|---|
| `project-description.md` | Objetivo, fluxos e dúvidas abertas |
| `user-stories.md` | Quem faz cada ação e como validar o resultado |
| `database-schema.md` | Relações e restrições propostas em DBML |
| `project-phases.md` | Ordem das entregas e limites do MVP |

Para transformar a primeira entrega em um plano de implementação, use este pedido no Codex.

```text
$plan Use os documentos de .spec/init/ para planejar a primeira entrega
de reservas. Use o slug reservas-mvp e mantenha pagamentos fora do escopo.
```

### `$prd-builder` — iniciar um projeto novo com PRD

Use em um repositório inicial com o PRD disponível. **Esta skill pode criar código, instalar dependências e preparar dados de teste.** Se quiser apenas organizar requisitos, use `$init`.

O PRD precisa definir escopo do MVP, perfis e permissões, tecnologias e versões, dados e integridade, fluxos e erros, interface, dados fictícios de teste e critérios verificáveis. Para integrações, indique como simular os serviços.

```text
$prd-builder Leia docs/prd.md e audite as oito dimensões do PRD.
Se houver bloqueios, pare e liste os ajustes necessários.
Se estiver aprovado, prepare o projeto com a stack definida, preserve
os arquivos do Harness e use apenas dados sintéticos em ambiente local.
```

**Se houver bloqueios**, corrija o PRD e repita o pedido. **Se a auditoria passar**, confira a estrutura da aplicação, os dados de teste, `AGENTS.md`, `CLAUDE.md`, `DESIGN.md`, `docs/agents/`, `config/coding-style-profile.md` e `.spec/init/`.

A skill já gera `.spec/features/mvp/SPEC.md` e `PLAN.md`. Se esses documentos estiverem aprovados, siga com `$task-builder` usando o slug `mvp`. Use `$plan` se precisar ajustar o plano.

### `$plan` — definir uma mudança e seus critérios de aceite

Informe o comportamento esperado, o que deve ser preservado e um nome curto para a pasta da mudança (slug). Neste exemplo, o slug é `filtro-inscricoes`.

```text
$plan No administrador do SmartEventos, planeje um filtro de inscrições
por situação. Use o slug filtro-inscricoes. Descubra no código quais
situações existem. Sem seleção, preserve a listagem atual. Com seleção,
mostre apenas inscrições da situação escolhida e mantenha o filtro ao
paginar. Preserve permissões e exportação. Não altere o código.
```

**Revise** `.spec/features/filtro-inscricoes/SPEC.md` para conferir as regras e `PLAN.md` para conferir fases, dependências, testes e reversão. Se o plano incluir mudanças indevidas, peça uma correção antes de aprovar.

```text
$plan Revise o plano de filtro-inscricoes. Retire qualquer mudança
na exportação e inclua um teste para limpar o filtro.
```

### `$task-builder` — preparar uma fase para o Ralph

Depois de aprovar o plano, indique a pasta e o número exato da fase. Para o exemplo, considere que o filtro ficou na fase 1.

```text
$task-builder Aprovei o PLAN.md de .spec/features/filtro-inscricoes/.
Detalhe somente a fase 1. Apresente as tarefas, os arquivos afetados,
os riscos e os comandos de teste. Registre validações que exigem acesso
real ao portal como pendências manuais separadas. Não inicie o Ralph.
```

**Revise** o arquivo `phases/01-<nome-da-fase>/PHASES.md` dentro da pasta da mudança. Cada tarefa deve indicar arquivos, alteração, requisito coberto, aceite, testes e risco. Confira se há uma única seção `## Phase 1: ...` e tarefas no formato `- [ ] **Task:**`.

Se a decomposição estiver correta, aprove-a na conversa. Para outra fase, repita o pedido com o número correspondente. Preserve os arquivos anteriores.

## 4. Execute a fase aprovada

> **Atenção ao acesso do Ralph.** Na implementação, o [adaptador Codex](../scripts/engines/codex.sh) usa `danger-full-access` e `approval_policy="never"`. A verificação independente usa `read-only`. Execute em ambiente isolado, com dados fictícios e sem credenciais de produção. Uma branch ajuda a revisar o código, mas não protege bancos, arquivos externos ou serviços.

Em outro terminal na raiz do projeto, confira a branch e localize o arquivo gerado.

```bash
git status --short --branch
find .spec/features/filtro-inscricoes/phases -name PHASES.md | sort
```

Substitua o caminho abaixo pelo resultado real da fase aprovada. Leia as tarefas e confira os comandos de teste antes de executar.

```bash
FASE=".spec/features/filtro-inscricoes/phases/01-filtro/PHASES.md"
cat "$FASE"
```

**Pelo terminal**, rode uma fase com o Codex.

```bash
scripts/ralph.sh --headless --engine codex "$FASE"
```

Se o projeto tiver um comando próprio de testes, passe-o na mesma execução com `--test-cmd`. O exemplo pressupõe que `composer test` já esteja configurado em ambiente de teste.

```bash
scripts/ralph.sh --headless --engine codex --test-cmd "composer test" "$FASE"
```

**Pelo painel**, execute `scripts/ralph.sh` sem argumentos, selecione Codex, confira a fase e inicie. Escolha uma única forma de execução. Para acompanhar uma execução já iniciada, use `scripts/ralph-watch.sh .` em outro terminal na raiz.

**Para executar todas as fases**, somente depois de revisar e aprovar todos os arquivos, use o diretório da mudança. O Ralph percorre os arquivos em ordem e para na primeira falha por padrão.

```bash
scripts/ralph.sh --headless --engine codex .spec/features/filtro-inscricoes
```

## 5. Confira o resultado e retome se necessário

O Ralph verifica o término da sessão, observa as alterações, executa a suíte quando configurada ou detectada e solicita uma revisão independente por tarefa. Confira no log do Gate 2 qual comando realmente rodou. Se o Gate 2 foi pulado, registre a pendência e execute os testes adequados.

```bash
git status --short
git diff --stat
git diff --check
git diff
```

Revise também os arquivos novos listados pelo Git. No exemplo do filtro, valide em ambiente de teste a listagem inicial, a seleção por situação, a paginação e a limpeza do filtro. Confira as permissões e a exportação antes do commit manual.

| Situação | Como resolver |
|---|---|
| `codex` não encontrado | Confira `command -v codex` e o `PATH` no terminal que executa o instalador. |
| Skill ausente no Codex | Confira a raiz, `.agents/skills/<nome>/SKILL.md` e reabra a sessão. |
| Erro com `declare -A` | Verifique `/usr/bin/env bash --version` e priorize o Bash atual no `PATH`. |
| Ralph rejeitou o arquivo | Peça ao `$task-builder` que valide o formato do `PHASES.md` da fase. |
| Execução interrompida | Consulte `.phases/`, corrija a causa e repita o comando com a mesma entrada para aproveitar o progresso salvo. |
| Precisa refazer uma fase concluída | Use `--phases 1` para reexecutar a fase 1. Essa opção limpa o progresso da seleção e não desfaz alterações no código. |

## 6. Atualize um projeto já instalado

O atualizador usa a versão disponível na pasta `HARNESS`. Confira essa cópia primeiro. No mesmo terminal em que definiu as variáveis, valide os destinos, revise personalizações e só então execute a atualização.

```bash
"$HARNESS/scripts/update-platform.sh" --platform codex --root "$PROJETO" --check
"$HARNESS/scripts/update-platform.sh" --platform codex --root "$PROJETO"
git -C "$PROJETO" status --short
```

Repita a validação da seção 2 e reabra o Codex. Para consultar as instruções completas de cada skill, veja [ai-context](../skills/ai-context/SKILL.md), [init](../skills/init/SKILL.md), [prd-builder](../skills/prd-builder/SKILL.md), [plan](../skills/plan/SKILL.md) e [task-builder](../skills/task-builder/SKILL.md).
