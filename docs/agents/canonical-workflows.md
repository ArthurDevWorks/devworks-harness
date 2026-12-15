# Workflows canônicos

Os workflows do DEVWORKS Harness são `init`, `plan`, `task-builder`,
`ai-context` e `prd-builder`. A fonte canônica é `skills/<nome>/SKILL.md`;
adaptadores de plataforma somente escolhem o local de descoberta e não duplicam
a lógica.

| Workflow | Entrada | Saída contratada |
|---|---|---|
| `prd-builder` | PRD completo (auditado nas 8 dimensões) | bootstrap da stack, estrutura de seeds, `AGENTS.md`, `CLAUDE.md`, `DESIGN.md`, `docs/agents/*`, `config/coding-style-profile.md` e `.spec/` |
| `init` | contexto e decisões do projeto | `.spec/init/*` |
| `plan` | uma necessidade ou especificação | `.spec/features/<slug>/SPEC.md` e `PLAN.md` |
| `task-builder` | uma fase aprovada do plano | `.spec/features/<slug>/phases/<NN>-<nome>/PHASES.md` |
| `ai-context` | código e configuração existentes | `AGENTS.md`, `CLAUDE.md`, `docs/agents/*` |

`PLAN.md` define as releases; `task-builder` detalha cada uma em seu
`PHASES.md`, usando `## Phase N: <título>`. Um arquivo executa uma fase; o
diretório `.spec/features/<slug>` executa todos os `phases/*/PHASES.md` em
ordem no mesmo run. O Ralph é a autoridade para execução, gates e estado;
a skill `prd-builder` também pode criar a estrutura inicial da aplicação após a auditoria do PRD.

## Perfil universal de engenharia

O arquivo `config/coding-style-profile.md` distribui preferências universais de
legibilidade e escopo para todas as engines. Antes de planejar ou implementar,
o agente identifica stack, versão, ferramentas, documentação oficial e padrões
locais. O perfil não substitui regras do projeto nem transforma preferências
declaradas em convenções observadas sem evidência.

## Instalação

O instalador valida a presença e a versão publicada pela CLI escolhida. A
autenticação permanece uma exigência da própria CLI, sem armazenar tokens no
repositório. Ele confere os cinco Skills antes de criar qualquer cópia. No
escopo `project`, também instala o runtime em `scripts/`, incluindo
`harness.sh` para configuração e retomada, o dashboard, os
adaptadores e a política de modelos, registrando as engines habilitadas em
`config/harness.json` (aceita `--platform codex,antigravity` ou `all`).

```bash
scripts/install-platform.sh --platform codex --scope project --root /caminho/do/projeto
scripts/install-platform.sh --platform opencode --scope project --root /caminho/do/projeto
scripts/install-platform.sh --platform antigravity --scope project --root /caminho/do/projeto
scripts/install-platform.sh --platform claude --scope project --root /caminho/do/projeto
scripts/install-platform.sh --platform codex,antigravity --scope project --root /caminho/do/projeto
```

Para Claude Code, o plugin e os comandos existentes continuam suportados. Rode
`scripts/check-skill-drift.sh` antes de distribuir uma nova versão do harness.

## Escolha de engine e fila de prioridade

`scripts/harness.sh configure` (ou o painel Ralph Web) salva as filas de
prioridade (`priority_queue`, `verify_queue`), modelos e limites em
`config/harness.json`. Sem flags de execução direta, `scripts/ralph.sh` abre o
painel Ralph Web por padrão para selecionar engines, modelos e fases (`--phases`).
Em modo headless (`--headless`, `--engine` ou `--model-queue`), flags e variáveis
de ambiente têm prioridade sobre a configuração salva.
