---
name: prd-builder
description: Audita um PRD, solicita ajustes quando houver falhas ou lacunas e inicializa o ambiente completo de um novo projeto (bootstrap agnóstico de stack, seeds determinísticos de teste para o MVP, AGENTS.md, CLAUDE.md, DESIGN.md, docs/agents/*, config/coding-style-profile.md e .spec/).
---

# Construir Ambiente e Especificação a partir de um PRD

Transforme um PRD validado na fundação completa e padronizada de um novo
repositório — com bootstrap da stack definida no PRD, estrutura inicial de
**seeds sintéticos de teste**, toda a **estrutura agêntica padrão** (`AGENTS.md`,
`CLAUDE.md`, `DESIGN.md`, `docs/agents/*`, `config/coding-style-profile.md`) e
plano de MVP em `.spec/` pronto para execução com `task-builder` e Ralph /
DEVWORKS Hub.

## Regras inegociáveis

1. **Fail-Closed no PRD:** se o PRD tiver qualquer falha, contradição ou
   lacuna que exija adivinhar escopo, stack, dados ou comportamento, **PARE**
   antes de criar arquivos e solicite os ajustes objetivos à pessoa usuária.
2. **100% agnóstico de stack:** nunca assuma React, Vue, Laravel, Python ou
   qualquer tecnologia que não esteja definida no PRD. Siga exatamente a stack,
   versões, ferramentas e ecossistema aprovados no PRD.
3. **Documentação oficial primeiro:** ao inicializar dependências e configurar a
   stack escolhida, consulte a documentação oficial da versão definida; se não
   estiver acessível, registre a limitação explicitamente.
4. **Segurança e LGPD:** nunca crie ou leia `.env` com segredos reais, nunca
   insira tokens/chaves no código e nunca utilize dados pessoais reais nos seeds
   (somente dados sintéticos claramente fictícios).
5. **Sem commits automáticos:** nunca execute `git commit`, `git add` destrutivo
   ou `git reset`. As alterações ficam na árvore de trabalho para revisão humana.

## Entradas

- Caminho para arquivo de PRD (ex.: `docs/prd.md`) ou texto completo do PRD.
- Diretório alvo do projeto (vazio ou apenas com repositório inicial/PRD).

Se nenhum PRD for fornecido ou o arquivo estiver vazio, pare imediatamente e
solicite o PRD antes de continuar.

---

## Fase 0 — Auditoria Bloqueante do PRD (Obrigatória)

Antes de criar qualquer arquivo ou rodar bootstrap, leia o PRD inteiro e audite
as **8 dimensões** abaixo. Classifique cada falha encontrada como
**BLOQUEANTE** (impede arquitetura, modelo de dados, segurança, seeds ou
testabilidade) ou **RECOMENDAÇÃO** (melhoria não bloqueante).

| Dimensão | O que deve estar completo e sem falhas |
|---|---|
| `D1` Visão & Corte de MVP | Objetivo claro do produto, problema resolvido, escopo fechado do MVP e lista explícita do que está fora do escopo inicial. |
| `D2` Personas, Papéis & Permissões | Atores do sistema, estratégia de autenticação e matriz mínima de acesso (quem pode ver/criar/editar/aprovar/excluir o quê). |
| `D3` Stack & Arquitetura | Stack definida sem ambiguidade: frontend (ex.: Vue, Nuxt, React, Next.js, Blade, Livewire ou API-only), backend, banco de dados, runtime, lint/formatador e framework de testes. |
| `D4` Modelo de Dados & Integridade | Entidades centrais, campos-chave, relacionamentos, regras de unicidade/estado e requisitos de privacidade/LGPD quando houver dados pessoais. |
| `D5` Fluxos Funcionais & Bordas | Jornadas principais ponta a ponta com fluxo feliz, validações, erros esperados e regras de negócio sem contradições. |
| `D6` Design System & Experiência | Identidade visual, tokens de cor/tipografia/componentes, responsividade e acessibilidade — ou decisão explícita do PRD autorizando gerar um tema base clean documentado em `DESIGN.md` (para projetos puramente backend/CLI, declarar explicitamente que não há UI). |
| `D7` Dados de Teste & Seeds do MVP | Massa mínima de dados e perfis de teste necessários para exercitar os fluxos principais imediatamente após concluir o MVP. |
| `D8` Consistência & Testabilidade | Ausência de contradições entre seções, ausência de critérios subjetivos ("rápido", "bonito", "intuitivo", "etc.") e definição de sandbox/mock para integrações externas. |

### Regra de Parada na Fase 0

Se existir **1 ou mais falhas BLOQUEANTES**:

- **NÃO crie** arquivos de bootstrap, `AGENTS.md`, `DESIGN.md`, seeds ou `.spec/`.
- Responda exclusivamente com o **Relatório de Auditoria do PRD** no formato
  abaixo e aguarde os ajustes/respostas:

```markdown
## Auditoria do PRD — Status: REPROVADO (Ajustes Necessários)

### Falhas Bloqueantes
- **FALHA-01 [D<n>]**: <descrição objetiva da falha ou contradição>
  - **Impacto:** <o que não pode ser decidido ou gerado com segurança>
  - **Ajuste solicitado:** <pergunta direta ou sugestão concreta para completar o PRD>

### Melhorias Recomendadas (não bloqueantes)
- <sugestão objetiva, se houver>

> Corrija o PRD (ou responda aos itens acima confirmando a atualização) para liberar a criação do ambiente.
```

Só avance para a Fase 1 quando todas as dimensões estiverem sem falhas
bloqueantes.

---

## Fase 1 — Bootstrap do Ambiente & Infraestrutura de Seeds

Com o PRD aprovado, prepare a base executável respeitando estritamente a stack
escolhida:

1. **Repositório & Higiene Base**
   - Se o diretório não for um repositório Git, inicialize com `git init`.
   - Crie ou complete `.gitignore` adequado à stack (ignorando `.env`,
     dependências instaladas, caches, builds, bancos locais e `.phases/`).
   - Crie `.env.example` contendo **apenas nomes de chaves** e valores de
     exemplo seguros/fictícios (nunca crie segredos reais).
   - Crie `.editorconfig` coerente com as convenções da stack.
   - Preserve o PRD aprovado em `docs/prd.md` (se veio apenas por texto ou se
     ainda não estiver versionado no projeto).

2. **Scaffold da Stack, Lint, Formatação e Testes**
   - Inicialize a estrutura base da stack definida no PRD (ex.: Laravel,
     Vue/Nuxt, React/Next.js, Python/FastAPI, Node/Express/Fastify etc.) usando
     ferramentas oficiais ou manifestos limpos (`composer.json`, `package.json`,
     `pyproject.toml`, etc.) e configurando explicitamente linter, formatador e
     runner de testes determinísticos.
   - Mantenha escopo de bootstrap: crie a base funcional, healthcheck/smoke test
     inicial e layout mínimo, sem implementar regras inteiras de negócio do MVP
     que pertencem às fases seguintes.

3. **Infraestrutura Inicial de Seeds do MVP (Obrigatória)**
   - Crie a estrutura de seeds no padrão nativo da stack (ex.:
     `database/seeders/` + `DatabaseSeeder` em Laravel; `prisma/seed.ts` ou
     `src/db/seed.*` em Node/TS; `scripts/seed.py` ou módulo `seed` em Python).
   - O seeder inicial já deve nascer estruturado para ser:
     - **Determinístico e idempotente** (executar duas vezes seguidas não duplica
       registros nem quebra por chave única).
     - **Baseado em dados sintéticos** (emails `@example.test`, nomes fictícios,
       senhas de desenvolvimento documentadas apenas para ambiente local).
     - **Cobertura completa por papel/estado:** prepare fixtures/fábricas ou
       estrutura modular para semear usuários de cada perfil do PRD e dados
       mínimos de domínio conforme as entidades forem criadas nas fases do MVP.
   - Exponha um comando único e claro de seed e reset para o ambiente de
     desenvolvimento (ex.: `composer seed` / `php artisan db:seed`, `npm run seed`,
     `python scripts/seed.py` ou `scripts/seed.sh`) e valide que o comando de
     lint/teste inicial roda com sucesso.

---

## Fase 2 — Estrutura Agêntica Obrigatória (Padrões do Usuário)

Todo repositório criado por este workflow DEVE conter os artefatos abaixo na
raiz e em `docs/agents/` e `config/`:

### 1. `config/coding-style-profile.md`

Crie ou copie o perfil universal de engenharia garantindo os padrões:
- Escopo mínimo e preservação de contratos não relacionados;
- Legibilidade do fluxo: condições curtas (dividir `if`s independentes sem
  mudar ordem ou efeitos), indentação consistente com o formatador do projeto,
  separação clara de etapas com linhas em branco (consulta → transformação →
  decisão → efeito → retorno), retornos antecipados e evitar `break`/`continue`
  quando houver alternativa mais clara;
- Funções com responsabilidade real (sem funções-ponte triviais que apenas
  repassam chamada), preparação de objetos/argumentos antes da chamada e breve
  descrição no formato idiomático da linguagem para cada nova função/método;
- Alinhamento limpo de mapas/atribuições quando compatível com o formatador;
- Descoberta obrigatória de padrões do projeto e documentação oficial antes de
  implementar.

### 2. `AGENTS.md` (Raiz do Repositório)

Siga o contrato estrutural compatível com `ai-context` (usando títulos exatos):
- Linha 1: `# AGENTS.md`
- `## Sections` (índice das 6 seções)
- `## 1. Build, Lint, Test and Coverage`: tabela `Command | Purpose` com
  comandos reais observados no projeto, incluindo obrigatoriamente o comando de
  **seed** e **reset + seed** para testes do MVP.
- `## 2. Code Style & Project Conventions`: convenções reais da stack + referência
  explícita a `config/coding-style-profile.md`, `DESIGN.md` e
  `docs/agents/coding_guidelines.md`.
- `## 3. Agent Communication & Behavioral Guidelines`: regras objetivas +
  subseção literal `### Never in this repository` proibindo ler `.env`, expor
  segredos/PII, usar dados reais em seeds, inventar arquivos/APIs, desviar de
  `DESIGN.md` ou executar commits automáticos.
- `## 4. Setup, Troubleshooting and Tips`: pré-requisitos, passos de setup local,
  execução do seed inicial e tabela de credenciais sintéticas de desenvolvimento
  (quando aplicável).
- `## 5. References`: tabela `Doc | Purpose` apontando para arquivos reais
  (`README.md`, `DESIGN.md`, `docs/prd.md`, `config/coding-style-profile.md`,
  `.spec/features/mvp/PLAN.md`).
- `## 6. Agent Documentation`: tabela obrigatória `| File | Content |`
  listando todos os **8 arquivos** de `docs/agents/*.md`.
- Última linha do corpo canônico literal: `_End of AGENTS.md_`.

### 3. `CLAUDE.md` (Raiz do Repositório)

Redirecionamento enxuto (≤ 400 bytes) apontando para `AGENTS.md`:

```markdown
# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with
code in this repository.

See [AGENTS.md](AGENTS.md) for project conventions, commands, design rules, and references.
```

### 4. `DESIGN.md` (Raiz do Repositório)

Documento normativo que garante consistência visual e de UX em todo o MVP (para
APIs/CLIs sem interface gráfica, documente explicitamente o escopo headless e
padrões de payload/CLI):
- **Visão & Princípios de Interface**: tom visual, densidade, clareza e diretrizes
  do produto conforme o PRD.
- **Tokens de Cor & Temas**: paleta semântica (`background`, `surface`,
  `surface-elevated`, `text-primary`, `text-muted`, `border`, `primary`,
  `secondary`, `success`, `warning`, `error`, `info`), contraste mínimo WCAG AA e
  regras de light/dark mode se previstas no PRD.
- **Tipografia**: famílias de fonte, escala tipográfica, pesos e `line-height`.
- **Layout, Grid, Espaçamento & Responsividade**: escala de espaçamento, raios
  de borda, sombras e breakpoints (`mobile`, `tablet`, `desktop`).
- **Catálogo de Componentes & Estados Obrigatórios**: botões, inputs, selects,
  tabelas/listas, cards, modais/drawers, badges, toasts e navegação — exigindo
  implementação explícita dos estados `default`, `hover`, `focus-visible`,
  `disabled`, `loading`, `empty` e `error`.
- **Acessibilidade & Convenções da Camada de UI**: navegação por teclado,
  labels/landmarks semânticos, confirmação para ações destrutivas e mapeamento
  para a tecnologia de UI escolhida no PRD (ex.: Vue + Tailwind/PrimeVue/Vuetify,
  React + Tailwind/shadcn, Blade/Livewire etc.).

### 5. `docs/agents/*.md` (8 Documentos Obrigatórios)

Gere todos os 8 arquivos abaixo, distinguindo claramente o que já está
**OBSERVED** no bootstrap inicial do que é **TO BE** especificado pelo PRD, e
terminando cada arquivo com `## Related documents` linkando pelo menos 2 pares
reais em `docs/agents/`:

1. `docs/agents/project_overview.md` — propósito, personas, corte de MVP e não-objetivos.
2. `docs/agents/architecture.md` — topologia, camadas, diretórios e fronteiras de módulos.
3. `docs/agents/tech_stack.md` — linguagem, framework, banco, versões, lint, testes e build.
4. `docs/agents/coding_guidelines.md` — regras de estilo, `config/coding-style-profile.md` e alinhamento com `DESIGN.md`.
5. `docs/agents/domain_rules.md` — regras de negócio do PRD, estados válidos e invariantes.
6. `docs/agents/api_contracts.md` — contratos de rotas/endpoints, autenticação, payloads e erros padrão.
7. `docs/agents/data_model.md` — entidades, relações, restrições e **catálogo completo de seeds do MVP**.
8. `docs/agents/dependencies.md` — pacotes, serviços de infraestrutura e integrações/mocks locais.

---

## Fase 3 — Artefatos `.spec/` e Plano do MVP com Seeds Finais

Gere a trilha completa de planejamento sem implementar as features de negócio:

1. **Contexto Inicial em `.spec/init/`**:
   - `.spec/init/project-description.md` (`# <Projeto> — Project Description`, `## Overview`, `### Key Concepts`, `## Tech Stack`, `## Core Workflows`)
   - `.spec/init/user-stories.md` (`### US-N.N: <título>`, `As a / I want to / So that`, critérios testáveis e prioridade)
   - `.spec/init/database-schema.md` (esquema completo em bloco ` ```dbml ` + seção de seeds sintéticos)
   - `.spec/init/project-phases.md` (releases `## Phase N: <título>` com última fase dedicada à consolidação dos seeds e validação E2E do MVP)

2. **Especificação e Plano do MVP em `.spec/features/mvp/`**:
   - `.spec/features/mvp/SPEC.md` (`# SPEC: MVP <Projeto>`, `## RIGID` exigindo obediência a `AGENTS.md`, `DESIGN.md`, `config/coding-style-profile.md` e seeds idempotentes; `## TO BE` com critérios binários e rastreáveis ao PRD).
   - `.spec/features/mvp/PLAN.md` (`# Implementation Plan`, `## Tasks`), com fases pequenas e independentes (3 a 5 entregas cada):
     - **Phase 1**: Migrations iniciais, configuração base e autenticação/permissões (se aplicável no PRD).
     - **Phases 2..K**: Módulos e fluxos centrais do MVP em ordem de dependência (dados/domínio antes de UI/integrações), sempre referenciando `DESIGN.md` nas fases com interface.
     - **Phase Final (Obrigatória) — Seeds Completos & Prontidão de Teste do MVP**:
       - Implementar/atualizar todos os seeders com massa completa e realista de dados sintéticos cobrindo todas as entidades, relacionamentos, perfis e estados do MVP;
       - Garantir que o comando único de seed/reset documentado no `AGENTS.md` execute com idempotência (2 execuções seguidas sem erro ou duplicidade);
       - Validar smoke tests dos fluxos principais com os dados semeados e registrar credenciais/contas sintéticas de teste no `README.md` / `AGENTS.md`.

---

## Fase 4 — Validação Mecânica Obrigatória (Self-Checks)

Antes de encerrar, execute as checagens abaixo no repositório criado. Se qualquer
checagem falhar, corrija antes de reportar conclusão:

```sh
test -s AGENTS.md && test -s CLAUDE.md && test -s DESIGN.md && test -s config/coding-style-profile.md
head -1 AGENTS.md | grep -Fxq '# AGENTS.md'
grep -Fq '## 1. Build, Lint, Test and Coverage' AGENTS.md
grep -Fq '## 2. Code Style & Project Conventions' AGENTS.md
grep -Fq '## 3. Agent Communication & Behavioral Guidelines' AGENTS.md
grep -Fq '### Never in this repository' AGENTS.md
grep -Fq '## 4. Setup, Troubleshooting and Tips' AGENTS.md
grep -Fq '## 5. References' AGENTS.md
grep -Fq '## 6. Agent Documentation' AGENTS.md
grep -q '| File | Content |' AGENTS.md
grep -Fxq '_End of AGENTS.md_' AGENTS.md
[ "$(wc -c < CLAUDE.md)" -le 400 ]

for doc in project_overview architecture tech_stack coding_guidelines domain_rules api_contracts data_model dependencies; do
  test -s "docs/agents/${doc}.md"
  grep -q '^## Related documents' "docs/agents/${doc}.md"
done

test -s .spec/init/project-description.md
test -s .spec/init/user-stories.md
test -s .spec/init/database-schema.md
test -s .spec/init/project-phases.md
grep -Eq '^### US-[0-9]+\.[0-9]+:' .spec/init/user-stories.md
grep -Eq '^## Phase [0-9]+: ' .spec/init/project-phases.md
grep -q '^```dbml' .spec/init/database-schema.md

test -s .spec/features/mvp/SPEC.md
test -s .spec/features/mvp/PLAN.md
head -1 .spec/features/mvp/SPEC.md | grep -q '^# SPEC:'
head -1 .spec/features/mvp/PLAN.md | grep -q '^# Implementation Plan'
grep -q '^## RIGID' .spec/features/mvp/SPEC.md
grep -q '^## TO BE' .spec/features/mvp/SPEC.md
grep -q '^## Tasks' .spec/features/mvp/PLAN.md
```

Além das checagens estruturais acima, execute o comando real de teste/lint do
bootstrap e o comando inicial de seed (se aplicável já no bootstrap), reportando
as saídas observadas.

## Saída Final

Apresente ao usuário:
1. Confirmação de que o PRD passou nas 8 dimensões de auditoria;
2. Resumo da stack inicializada, estrutura de seeds criada e comando exato de
   seed/reset;
3. Lista de artefatos criados (`AGENTS.md`, `CLAUDE.md`, `DESIGN.md`,
   `docs/agents/*`, `config/coding-style-profile.md`, `.spec/init/*`,
   `.spec/features/mvp/{SPEC,PLAN}.md`);
4. Resultado dos self-checks e próximos passos explícitos para detalhar as
   fases com `task-builder` e executar via Ralph / DEVWORKS Hub (sem iniciar
   execução automaticamente).
