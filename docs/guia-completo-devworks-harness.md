# Guia Completo do DEVWORKS Harness

Este guia acompanha uma mudança do pedido inicial até a revisão do código. O exemplo usa o Codex para adicionar um filtro à listagem de inscrições do SmartEventos. As seções de instalação e execução também cobrem Claude Code, OpenCode e Antigravity.

[Instalação](#instalacao) · [Cinco skills](#skills) · [Execução e retomada](#execucao) · [Diagnóstico](#diagnostico)

Materiais de consulta rápida — [Guia prático do Codex](guia-pratico-codex.md) · [Resumo em PDF](guia-completo-devworks-harness.pdf) · [Ralph com quatro engines](guia-ralph-quatro-engines.md)

## 1. Escolha o fluxo do projeto

**Onde digitar** — Execute os blocos `bash` no terminal. Cole os blocos que começam com `$` na conversa do Codex. O Ralph é o executor do Harness e usa o Codex como engine de implementação e verificação.

| Sua situação | Sequência recomendada |
|---|---|
| Portal existente, documentação ausente ou desatualizada | `$ai-context` → `$plan` → `$task-builder` → Ralph |
| Projeto já documentado, nova funcionalidade ou correção | `$plan` → `$task-builder` → Ralph |
| Ideia nova, regras ainda em discussão | `$init` → `$plan` → `$task-builder` → Ralph |
| Projeto novo com documento de requisitos (PRD) completo | `$prd-builder` → revisar o plano do MVP → `$task-builder` → Ralph |

Você pode parar depois de qualquer etapa para revisar os arquivos. Para apenas documentar um portal, basta usar `$ai-context`.

### O que cada etapa entrega

| Componente | Papel principal | Artefatos gerados |
|---|---|---|
| **prd-builder** | Audita o PRD, solicita ajustes se houver falhas, cria bootstrap da stack + seeds de teste e estrutura agêntica completa. | `AGENTS.md`, `CLAUDE.md`, `DESIGN.md`, `docs/agents/*`, `config/coding-style-profile.md`, seeds e `.spec/` |
| **ai-context** | Documenta o código e contexto reais já existentes (sem usar `.spec/` como fonte). | `AGENTS.md`, `CLAUDE.md`, `docs/agents/*` |
| **init** | Especifica um projeto novo a partir de requisitos e decisões de arquitetura. | `.spec/init/*` |
| **plan** | Transforma o PRD ou demanda em fases maiores (releases), requisitos e critérios de aceite. | `.spec/features/<slug>/SPEC.md` e `PLAN.md` |
| **task-builder** | Detalha uma fase aprovada do plano em tarefas ordenadas, pequenas e verificáveis. | `.spec/features/<slug>/phases/<NN>-<nome>/PHASES.md` |
| **Ralph** | Executa as fases de forma autônoma, validando cada uma em quatro gates mecânicos. | Código alterado, histórico de runs e logs |
| **Desenvolvedor** | Revisa o diff acumulado, executa validações manuais e faz o commit no Git. | Checkpoint estável entre fases |

> **Invariante central:** O Ralph nunca executa `git commit`, `git add` ou `git reset`. Todo commit é manual e representa uma decisão humana.

---

## 2. Pré-requisitos e Segurança

```bash
git --version
python3 --version
bash --version
codex --version
```

Se faltar a CLI e você já tiver Node.js com npm, execute `npm install -g @openai/codex`. Confira a sessão com `codex login status`. Se estiver desconectado, execute `codex login` e conclua a autenticação. Consulte o [guia oficial do Codex CLI](https://developers.openai.com/codex/cli/).

- **Git:** Repositório inicializado em branch de trabalho dedicada.
- **Bash 4+:** Necessário para arrays associativos usados pelo Ralph e pela suíte de testes.
- **Python 3:** Usado para registrar as engines no instalador e necessário para o servidor do Ralph Web (`http://127.0.0.1:7331`).
- **Pelo menos uma CLI de engine instalada e autenticada:**
  - Codex (`codex`)
  - Claude Code (`claude`)
  - OpenCode (`opencode`)
  - Antigravity (`agy`)
- **Implementação com Codex** — O Ralph usa `danger-full-access` e `approval_policy="never"`. Execute em ambiente isolado e sem credenciais de produção. A verificação independente usa `read-only`.
- **Segredos e tokens:** Nunca armazene senhas, tokens ou chaves em arquivos de fase ou no repositório. As CLIs utilizam seus próprios mecanismos oficiais de autenticação no sistema.

---

<a id="instalacao"></a>

## 3. Instalação e Atualização

### 3.1 Defina a origem e o destino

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

### 3.2 Confira antes de copiar

```bash
"$HARNESS/scripts/install-platform.sh" --platform codex --scope project --root "$PROJETO" --check
```

Confira se os destinos exibidos ficam dentro de `PROJETO`. O `--check` verifica a CLI e mostra os caminhos sem instalar. Ele não testa o login nem detecta conflitos com arquivos personalizados.

**Antes de instalar**, preserve alterações locais. O instalador pode sobrescrever skills, scripts e `config/coding-style-profile.md`. Também redefine a lista de engines em `config/harness.json`. Em projetos com várias engines, o comando abaixo deixa somente o Codex habilitado.

```bash
"$HARNESS/scripts/install-platform.sh" --platform codex --scope project --root "$PROJETO"
```

### 3.3 Valide a instalação

```bash
cd "$PROJETO" && pwd
find .agents/skills -name SKILL.md | sort
python3 -m json.tool config/harness.json
scripts/ralph.sh --help
git status --short
```

Confira as cinco pastas em `.agents/skills/` e a lista `"engines": ["codex"]`. Em uma instalação nova, mantenha os modelos em branco e as filas vazias para usar o padrão da CLI. Se já havia configuração, confira também `models.priority_queue` e `models.verify_queue` para evitar rotas de outras engines.

O escopo `project` inclui o Ralph e o painel web. A opção `--scope user` deste instalador copia somente as skills para `~/.codex/skills/` quando usada sem `--root`. Para seguir o guia, use `project`.

### 3.4 Outras engines

Escolha uma instalação de acordo com as CLIs autenticadas. Cada chamada redefine a lista de engines. Para manter várias, informe todas na mesma chamada.

| Engine | Executável | Pasta das skills no projeto |
|---|---|---|
| Codex | `codex` | `.agents/skills/` |
| Claude Code | `claude` | `.claude/skills/` |
| OpenCode | `opencode` | `.opencode/skills/` |
| Antigravity | `agy` | `.agents/skills/` |

```bash
# Exemplo com duas engines
"$HARNESS/scripts/install-platform.sh" --platform codex,antigravity --scope project --root "$PROJETO"

# Alternativa para todas as CLIs detectadas
"$HARNESS/scripts/install-platform.sh" --platform all --scope project --root "$PROJETO"
```

### 3.5 Atualize uma instalação existente

Para um projeto com várias engines, omita `--platform codex` nos dois comandos para aproveitar a seleção salva em `config/harness.json`.

O atualizador usa a versão disponível na pasta `HARNESS`. Confira essa cópia primeiro. No mesmo terminal em que definiu as variáveis, valide os destinos, revise personalizações e só então execute a atualização.

```bash
"$HARNESS/scripts/update-platform.sh" --platform codex --root "$PROJETO" --check
"$HARNESS/scripts/update-platform.sh" --platform codex --root "$PROJETO"
git -C "$PROJETO" status --short
```

Repita a validação da seção 3.3 e reabra o Codex. Para consultar as instruções completas de cada skill, veja [ai-context](../skills/ai-context/SKILL.md), [init](../skills/init/SKILL.md), [prd-builder](../skills/prd-builder/SKILL.md), [plan](../skills/plan/SKILL.md) e [task-builder](../skills/task-builder/SKILL.md).

<a id="skills"></a>

## 4. Como usar cada skill no Codex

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

<a id="execucao"></a>

## 5. Execução com Ralph

Escolha o painel ou o terminal para iniciar a fase. Evite abrir duas execuções para o mesmo projeto.

### 5.1 Painel Ralph Web

Ao rodar sem argumentos de execução direta, o Ralph abre a interface interativa no navegador:

```bash
cd /caminho/do/projeto
./scripts/ralph.sh
```

Acesse **`http://127.0.0.1:7331`**. No painel web você pode:
1. **Configurar prioridade de modelos:** Adicionar engines e modelos em ordem preferencial para failover automático.
2. **Definir verificador (Gate 3):** Configurar fila ou modelo para a auditoria de código.
3. **Selecionar fases:** Filtrar fases pendentes, selecionar todas ou marcar fases específicas via checkboxes.
4. **Disparar o run:** Iniciar a execução e acompanhar o fluxo por fase e tarefa.
5. **Logs ao vivo:** Visualizar o output das sessões em tempo real com auto-scroll.
6. **Encerrar execução:** Interromper o run a qualquer momento com o botão **"Encerrar Ralph"** (`/api/v1/runs/current/stop`), preservando o estado e alterações locais com segurança.

### 5.2 Modo Headless (Terminal)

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

**Para executar todas as fases**, somente depois de revisar e aprovar todos os arquivos, use o diretório da mudança. O Ralph percorre os arquivos em ordem e para na primeira falha por padrão.

```bash
scripts/ralph.sh --headless --engine codex .spec/features/filtro-inscricoes
```

### 5.3 Configure e retome uma execução

O assistente `scripts/harness.sh configure` salva modelos, filas e limites em `config/harness.json`. Para retomar uma execução interrompida, corrija a causa e use a mesma entrada. Se a execução começou pelo diretório, passe novamente o diretório.

```bash
scripts/harness.sh resume --engine codex "$FASE"
```

O Ralph aproveita o progresso das fases concluídas para a mesma entrada. Uma fase interrompida pode começar de novo. Confira o que já mudou antes da retomada e repita as opções específicas de teste, se usadas.

| Objetivo | Opção | Efeito sobre o progresso |
|---|---|---|
| Rodar com a configuração salva | `scripts/harness.sh run "$FASE"` | Aproveita o progresso salvo |
| Refazer fases selecionadas | `--phases 1,3` | Limpa a conclusão das fases 1 e 3 |
| Refazer da terceira fase em diante | `--from 3` | Preserva o progresso anterior à fase 3 |
| Continuar após falha | `--keep-going` | Permite avançar com trabalho parcial na árvore |

Essas opções mantêm as alterações no disco. Revise as dependências antes de pular fases.

### 5.4 Revise a entrega

O Ralph verifica o término da sessão, observa as alterações, executa a suíte quando configurada ou detectada e solicita uma revisão independente por tarefa. Confira no log do Gate 2 qual comando realmente rodou. Se o Gate 2 foi pulado, registre a pendência e execute os testes adequados.

```bash
git status --short
git diff --stat
git diff --check
git diff
```

Revise também os arquivos novos listados pelo Git. No exemplo do filtro, valide em ambiente de teste a listagem inicial, a seleção por situação, a paginação e a limpeza do filtro. Confira as permissões e a exportação antes do commit manual.

## 6. Fila de prioridade de engines e modelos

Use `--model-queue` para definir a ordem de implementação e `--verify-queue` para definir a de revisão. As opções persistentes ficam em `models.priority_queue` e `models.verify_queue` no arquivo `config/harness.json`.

O exemplo requer Codex e Claude Code autenticados. Substitua os identificadores pelos modelos disponíveis em cada CLI. Use essa opção apenas se o projeto puder ser processado pelos dois provedores.

```bash
scripts/ralph.sh --model-queue "codex:MODELO_CODEX,claude:MODELO_CLAUDE" --verify-queue "codex:MODELO_CODEX" "$FASE"
```

### Comportamento em Limite de Cota (Rate Limit / 429)
Quando o provedor ou engine em uso esgota sua cota ou atinge limite de requisições:
1. O Ralph detecta a mensagem de limite no log da sessão.
2. **Não consome ciclo de correção da fase.**
3. Avança automaticamente para o próximo item da fila (trocando inclusive de engine se necessário).
4. Continua a execução da mesma fase com a nova engine/modelo.
5. Se todas as engines da fila estiverem esgotadas, aguarda o horário de liberação informado pelo provedor ou usa o intervalo padrão quando o horário é desconhecido. O Ralph interrompe a execução ao exceder o limite de esperas.

---

## 7. Os Quatro Gates Mecânicos

O Ralph avalia quatro pontos. G1 é diagnóstico. G2 fica desativado se nenhum comando de teste for resolvido e G3 pode ser desligado com `--no-verify`. Confira no log quais verificações foram executadas.

```text
[ Sessão da Fase ] ──► G0 ──► G1 ──► G2 ──► G3 ──► [ Fase Concluída ]
                         │      │      │      │
                         └──────┴──────┴──────┴──► [ Ciclo de Correção ]
```

1. **G0 — Término da CLI:** Confere se o processo concluiu com sucesso real. Para Codex, exige `turn.completed` sem `turn.failed`; para OpenCode, exige `step_finish` e ausência de eventos de erro; para Antigravity, exige `result.status: SUCCESS`; para Claude, exige evento `result` sem `is_error=true`.
2. **G1 — Mutação de código:** Avalia se a sessão alterou arquivos na árvore. Funciona como sinal diagnóstico: uma fase já implementada anteriormente pode não gerar alterações e ainda assim ser aprovada pelos gates subsequentes.
3. **G2 — Suíte de testes:** O Ralph executa o comando de testes do projeto fora do contexto da sessão do agente. Detecta automaticamente Docker/Sail, Composer, NPM, Pytest ou utiliza o informado em `--test-cmd`.
4. **G3 — Auditoria independente por task:** Uma sessão separada, executada em modo estritamente **somente leitura** (no Codex, sandbox `read-only`), inspeciona o código-fonte gerado e confere cada critério de aceite com `TASK <n>: DONE` ou `TASK <n>: INCOMPLETE`. O veredito do Gate 3 tem autoridade máxima sobre qualquer declaração do implementador.

Se uma verificação ativa e bloqueante reprovar, um ciclo de correção é aberto com uma nova sessão e o log exato da causa da falha.

---

## 8. Perfil Universal de Engenharia (`config/coding-style-profile.md`)

Injetado automaticamente em todas as sessões do Ralph para orientar as IAs quanto a:
- Legibilidade e clareza de código sobre brevidade excessiva.
- Consulta obrigatória à documentação oficial das versões de ferramentas detectadas no projeto.
- Respeito estrito aos padrões observados na base de código existente antes de propor novas convenções.

---

## 9. Observabilidade e Diagnóstico

### Monitoramento TUI no Terminal

```bash
# Executar o monitor em outro terminal:
./scripts/ralph-watch.sh /caminho/do/projeto

# Ou rodar o Ralph com painel embutido:
./scripts/ralph.sh --engine opencode --dashboard .spec/features/minha-feature
```

### Estrutura de Arquivos em `.phases/`

- `.phases/current`: Aponta para o `run-id` atualmente selecionado.
- `.phases/runs/<run-id>/logs/`: Logs de saída de cada ciclo de implementação e verificação.
- `.phases/runs/<run-id>/prompts/`: Prompts auto-contidos gerados para cada sessão.
- `.phases/runs/<run-id>/state/run.tsv`: Estado consolidado da execução, fases e gates.
- `.phases/runs/<run-id>/state/live.tsv`: Estado em tempo real das tasks da fase ativa.
- `.phases/progress/<hash>.progress`: Registro de fases concluídas por hash do documento de entrada.
- `.phases/.ralph.lock/`: Trava de processo para evitar execuções concorrentes acidentais.

---

<a id="diagnostico"></a>

## 10. Guia de Diagnóstico Rápido

### Instalação e preparação da fase

| Situação | Como resolver |
|---|---|
| `codex` não encontrado | Confira `command -v codex` e o `PATH` no terminal que executa o instalador. |
| Skill ausente no Codex | Confira a raiz, `.agents/skills/<nome>/SKILL.md` e reabra a sessão. |
| Erro com `declare -A` | Verifique `/usr/bin/env bash --version` e priorize o Bash atual no `PATH`. |
| Ralph rejeitou o arquivo | Peça ao `$task-builder` que valide o formato do `PHASES.md` da fase. |

### Execução e verificação

| Problema | Possível causa | Ação recomendada |
|---|---|---|
| `CLI não encontrado` | Executável ausente do `PATH` | Instale e faça login na CLI. Para Antigravity, o comando no terminal é `agy`. |
| Falha no G0 com OpenCode | Sessão interrompida ou evento de erro | Consulte o log da fase em `.phases/runs/.../logs/` e verifique se há evento `type: error`. |
| Falha no G0 com Antigravity | Status não bem-sucedido | O log da sessão deve registrar `result.status: SUCCESS`. Erros de quota disparam failover se houver fila. |
| Testes passaram mas G3 reprovou | Requisitos ausentes no código | Inspecione `*.verify-*.log`. A auditoria verifica a entrega concreta dos itens do `PHASES.md`, não apenas a ausência de quebra de testes. |
| Quota excedida | Limite de requisições ou créditos | Configure `--model-queue` ou salve uma fila multi-engine em `config/harness.json`. |
| Execução travada | Processo bloqueado por rede ou dependência | No Ralph Web, clique em **Encerrar Ralph**. No terminal, envie `SIGINT` (`Ctrl+C`). |

---

## 11. Validação do Próprio Harness

Para desenvolvedores e mantenedores do harness:

```bash
scripts/test-ralph.sh                        # Suíte de testes funcionais
scripts/check-shell.sh                       # Validação sintática bash
scripts/check-init-drift.sh                  # Alinhamento de redação entre prompts
scripts/check-skill-drift.sh                 # Sincronia entre Skills e adaptadores
python3 -m unittest tests/test_dashboard.py  # Testes unitários do dashboard web
git diff --check                             # Checagem de formatação e whitespace
```
