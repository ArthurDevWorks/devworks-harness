#!/usr/bin/env bash
#
# ralph.sh
#
# Orquestrador que le um documento de fases, quebra em fases, e alimenta cada
# uma ao Codex CLI, Claude Code, OpenCode ou Antigravity para implementacao
# automatica.
#
# Invariantes:
#   1. Cada fase E cada ciclo de correcao roda em sessao NOVA, com prompt
#      auto-contido. Nunca reutiliza sessao.
#   2. Zero perguntas. Do inicio ao fim sem interacao humana.
#   3. Fase so e "completa" quando passa por 4 gates mecanicos, nunca pelo
#      exit code do engine.
#   4. Limite de uso -> espera o reset e re-executa a MESMA fase, sem consumir
#      ciclo de correcao.
#   5. Nunca escreve no Git: o desenvolvedor revisa e commita manualmente.
#
# Agnostico de stack: a fase e o CLAUDE.md/AGENTS.md do projeto definem
# linguagem, framework, comandos e convencoes.
#
# Uso:
#   ./ralph.sh [opcoes] [arquivo-ou-diretorio-da-feature]
#
# Sem flags de execucao direta, abre o painel web local no navegador para
# selecionar engines/modelos por prioridade, fases e acompanhar a execucao.
#
# Opcoes:
#   --headless               executa direto no terminal sem abrir o painel web
#   --engine codex|claude|opencode|antigravity
#                            engine de implementacao (ativa execucao headless)
#   --model-queue <rotas>    fila de prioridade engine:modelo separada por virgula
#                            (ex: antigravity:gemini-4-argon-high,codex:gpt-6.2-sol)
#   --verify-queue <rotas>   fila opcional para o verificador (Gate 3)
#   --phases <lista>         executa apenas as fases informadas (ex: --phases 1,3,4)
#   --profile routine|standard|complex
#                            perfil do modelo Antigravity (default: standard)
#   --from N                 comeca na fase N (limpa do progresso as fases >= N)
#   --keep-going             continua apos uma fase falhar (default: para)
#   --max-cycles N           ciclos de correcao por fase (default: 3)
#   --no-verify              desliga o gate 3 (equivale a RALPH_VERIFY=off)
#   --test-cmd "<cmd>"       comando de teste do projeto (gate 2)
#   --dashboard              painel ao vivo no terminal (requer ralph-watch.sh
#                            ao lado deste script); os logs vao para
#                            .phases/logs/ralph.log
#   --port N                 porta do painel web (default: 7331)
#   --no-open                inicia o painel web sem abrir o navegador automatically
#
# Observabilidade:
#   O estado do run e SEMPRE publicado em .phases/state/ (run.tsv + live.tsv),
#   com ou sem --dashboard. Para acompanhar de outro terminal:
#       ./ralph-watch.sh /caminho/do/repo
#   Codex, Claude, OpenCode e Antigravity publicam eventos em stream, o que da
#   progresso POR TASK, passos, edicoes e tokens em tempo real pelo protocolo
#   RALPH-TASK.
#
# Input (primeiro argumento posicional). Pode ser:
#   - um PHASES.md, para executar somente o documento informado;
#   - o diretorio .spec/features/<slug>, para executar todos os arquivos
#     phases/*/PHASES.md em ordem.
#
# Sem argumento, resolve nesta ordem:
#   1. .spec/init/project-phases.md      (cadeia init)
#   2. .spec/project-phases.md           (repos pre-init, com aviso)
#
#   Exemplos:
#     ./ralph.sh .spec/features/<slug>/PHASES.md
#     ./ralph.sh .spec/features/<slug>
#
# Contrato de formato do input (validado no preflight):
#   - >= 1 heading `## Phase N: <titulo>`
#   - nenhum heading `## Phase ...` fora desse formato
#   - sub-fases em `### Phase N.M:` (nao viram sessao propria)
#   - qualquer outro `## ` encerra a captura da fase anterior
#
# Gates por fase (todos verdes -> fase concluida; qualquer vermelho -> ciclo de correcao):
#   0. engine terminou de verdade (cada adapter interpreta seu resultado)
#   1. a sessao escreveu codigo? SINAL, nao veredito — uma fase ja implementada
#      faz o engine (corretamente) nao escrever nada. Alimenta a causa do ciclo
#      de correcao quando um gate posterior reprova.
#   2. suite de testes do projeto, rodada PELO ralph (fora da sessao do agente)
#   3. sessao verificadora independente, read-only, task a task — o gate final,
#      roda em toda fase (RALPH_VERIFY=always, default). RALPH_VERIFY=auto
#      economiza: so roda quando o veredito do gate 2 nao basta — sessao que
#      nao escreveu nada (claim "ja implementada"), ciclo de correcao, ou
#      gate 2 desabilitado. --no-verify / RALPH_VERIFY=off desliga. No engine
#      claude o verificador usa um modelo barato (RALPH_VERIFY_MODEL, default:
#      sonnet) — e leitura + checklist.
#
# Gates verdes marcam a fase como feita. As alteracoes ficam na arvore para
# revisao e commit manual do desenvolvedor.
#
# Comando de teste (gate 2), primeira regra que resolver:
#   1. --test-cmd "<cmd>"
#   2. RALPH_TEST_CMD
#   3. deteccao por manifest:
#        Laravel Sail (artisan + vendor/bin/sail)  -> vendor/bin/sail test
#        composer.json com scripts.test            -> composer test
#        artisan                                   -> php artisan test
#        package.json com scripts.test             -> npm test
#        pytest.ini / pyproject [tool.pytest]      -> pytest
#        go.mod                                    -> go test ./...
#        Cargo.toml                                -> cargo test
#   4. nada resolvido -> aviso alto + gate 2 pulado (o gate 3 segura sozinho)
#
# Laravel Sail: a suite roda dentro do container, entao Sail tem precedencia
# sobre `composer test`. Containers parados -> abort no preflight (todo gate 2
# falharia, queimando ciclos de correcao).
#
# Variaveis de ambiente:
#   RALPH_TEST_CMD           comando de teste (gate 2); --test-cmd tem prioridade
#   RALPH_VERIFY             gate 3: always (default) | auto | off
#   RALPH_VERIFY_MODEL       modelo do verificador (default: sonnet no claude)
#   RALPH_EXECUTION_PROFILE  routine | standard | complex (default: standard)
#   RALPH_IMPLEMENTATION_MODEL fixa um unico modelo e desliga o fallback de modelo
#   RALPH_MAX_CYCLES         ciclos de correcao por fase (default: 3)
#   RALPH_MAX_LIMIT_WAITS    esperas consecutivas por limite, por fase (default: 20)
#   RALPH_LIMIT_WAIT_DEFAULT fallback de espera em segundos (default: 1800)
#   RALPH_LIMIT_BUFFER       segundos extras apos o reset (default: 60)
#   RALPH_ANTIGRAVITY_TIMEOUT timeout do agy por sessao (default: 30m)
#   RALPH_IMPLEMENTATION_TIMEOUT segundos maximos por sessao de implementacao (default: 1800; 0 desliga)
#   RALPH_VERIFICATION_TIMEOUT  segundos maximos por sessao de verificacao (default: 300; 0 desliga)
#
# Exportadas para hooks (ex: notify-n8n.sh) durante cada sessao de engine:
#   RALPH_ENGINE             codex | claude | opencode | antigravity
#   RALPH_PHASE_TITLE        titulo da fase corrente
#   RALPH_PHASE_NUM          numero da fase corrente
#   RALPH_PHASE_TOTAL        total de fases do run
#   RALPH_PHASE_ATTEMPT      ciclo corrente (1 = implementacao inicial)
#   RALPH_PHASE_MAX_ATTEMPTS igual a RALPH_MAX_CYCLES
#
# Exit code: 0 = todas as fases verdes; 1 = alguma falhou ou abortou.
#
# Pre-requisitos:
#   - Codex: npm install -g @openai/codex
#   - Claude: npm install -g @anthropic-ai/claude-code
#   - OpenCode: https://opencode.ai/docs
#   - Antigravity: https://antigravity.google/docs/cli/install/
#   - Cada CLI deve estar autenticada antes do run
#   - Raiz de um repo git (usado somente pelo Gate 1 para detectar alteracoes)

set -euo pipefail

ENGINE=""
ENGINE_EXPLICIT=false
INPUT_FILE=""
INPUT_SOURCE=""
FROM_PHASE=0
SELECTED_PHASES="${RALPH_PHASES:-}"
KEEP_GOING=false
TEST_CMD_FLAG=""
MAX_CYCLES="${RALPH_MAX_CYCLES:-3}"
VERIFY_MODE="${RALPH_VERIFY:-always}"
VERIFY_MODEL=""
EXECUTION_PROFILE="${RALPH_EXECUTION_PROFILE:-standard}"
IMPLEMENTATION_MODEL="${RALPH_IMPLEMENTATION_MODEL:-}"
MODEL_QUEUE_ARG="${RALPH_MODEL_QUEUE:-}"
VERIFY_QUEUE_ARG="${RALPH_VERIFY_QUEUE:-}"
DASHBOARD=false
HEADLESS=false
[ "${RALPH_HEADLESS:-0}" = "1" ] && HEADLESS=true
if [ -n "$MODEL_QUEUE_ARG" ] || [ -n "$VERIFY_QUEUE_ARG" ] || [ -n "$SELECTED_PHASES" ] || [ -n "$IMPLEMENTATION_MODEL" ]; then
  HEADLESS=true
fi
WEB_PORT=""
WEB_NO_OPEN=false

require_arg() {
  local opt="$1" val="${2:-}"
  if [ -z "$val" ] || [[ "$val" = --* ]]; then
    echo "Valor ausente para $opt." >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --headless)      HEADLESS=true; shift ;;
    --engine)        require_arg "$1" "${2:-}"; ENGINE="$2"; ENGINE_EXPLICIT=true; HEADLESS=true; shift 2 ;;
    --engine=*)      ENGINE="${1#*=}"; ENGINE_EXPLICIT=true; HEADLESS=true; shift ;;
    --model-queue)   require_arg "$1" "${2:-}"; MODEL_QUEUE_ARG="$2"; HEADLESS=true; shift 2 ;;
    --model-queue=*) MODEL_QUEUE_ARG="${1#*=}"; HEADLESS=true; shift ;;
    --verify-queue)  require_arg "$1" "${2:-}"; VERIFY_QUEUE_ARG="$2"; HEADLESS=true; shift 2 ;;
    --verify-queue=*) VERIFY_QUEUE_ARG="${1#*=}"; HEADLESS=true; shift ;;
    --phases)        require_arg "$1" "${2:-}"; SELECTED_PHASES="$2"; HEADLESS=true; shift 2 ;;
    --phases=*)      SELECTED_PHASES="${1#*=}"; HEADLESS=true; shift ;;
    --profile)       require_arg "$1" "${2:-}"; EXECUTION_PROFILE="$2"; HEADLESS=true; shift 2 ;;
    --profile=*)     EXECUTION_PROFILE="${1#*=}"; HEADLESS=true; shift ;;
    --from)          require_arg "$1" "${2:-}"; FROM_PHASE="$2"; HEADLESS=true; shift 2 ;;
    --from=*)        FROM_PHASE="${1#*=}"; HEADLESS=true; shift ;;
    --max-cycles)    require_arg "$1" "${2:-}"; MAX_CYCLES="$2"; HEADLESS=true; shift 2 ;;
    --max-cycles=*)  MAX_CYCLES="${1#*=}"; HEADLESS=true; shift ;;
    --test-cmd)      require_arg "$1" "${2:-}"; TEST_CMD_FLAG="$2"; HEADLESS=true; shift 2 ;;
    --test-cmd=*)    TEST_CMD_FLAG="${1#*=}"; HEADLESS=true; shift ;;
    --keep-going)    KEEP_GOING=true; HEADLESS=true; shift ;;
    --no-verify)     VERIFY_MODE="off"; HEADLESS=true; shift ;;
    --dashboard)     DASHBOARD=true; HEADLESS=true; shift ;;
    --port)          require_arg "$1" "${2:-}"; WEB_PORT="$2"; shift 2 ;;
    --port=*)        WEB_PORT="${1#*=}"; shift ;;
    --no-open)       WEB_NO_OPEN=true; shift ;;
    -h|--help)       sed -n '2,82p' "$0"; exit 0 ;;
    *)               INPUT_FILE="$1"; shift ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "${RALPH_LIB_ONLY:-0}" != "1" ] && [ "$HEADLESS" = false ] && [ -x "$SCRIPT_DIR/ralph-web.sh" ]; then
  web_args=()
  [ -n "$WEB_PORT" ] && web_args+=(--port "$WEB_PORT")
  [ "$WEB_NO_OPEN" = true ] && web_args+=(--no-open)
  if [ -n "$INPUT_FILE" ]; then
    if [ -d "$INPUT_FILE" ] && { [ -d "$INPUT_FILE/.spec" ] || [ -d "$INPUT_FILE/scripts" ]; }; then
      web_args+=("$INPUT_FILE")
    else
      web_args+=(--input "$INPUT_FILE")
    fi
  fi
  exec "$SCRIPT_DIR/ralph-web.sh" "${web_args[@]}"
fi

PHASES_ROOT=".phases"
RUNS_DIR="$PHASES_ROOT/runs"
PROGRESS_DIR="$PHASES_ROOT/progress"
CURRENT_RUN_FILE="$PHASES_ROOT/current"
LOCK_DIR="$PHASES_ROOT/.ralph.lock"
RUN_ID=""
RUN_DIR=""
PHASES_DIR="$PHASES_ROOT"
LOG_DIR="$PHASES_ROOT/logs"
PROMPT_DIR="$PHASES_ROOT/prompts"
STATE_DIR="$PHASES_ROOT/state"
MANIFEST="$PHASES_DIR/manifest.txt"
PROGRESS_FILE="$PHASES_DIR/.progress"
RUN_STATE="$STATE_DIR/run.tsv"
LIVE_STATE="$STATE_DIR/live.tsv"
RALPH_LOG="$LOG_DIR/ralph.log"

MAX_LIMIT_WAITS="${RALPH_MAX_LIMIT_WAITS:-20}"
LIMIT_WAIT_DEFAULT="${RALPH_LIMIT_WAIT_DEFAULT:-1800}"
LIMIT_BUFFER="${RALPH_LIMIT_BUFFER:-60}"
ANTIGRAVITY_TIMEOUT="${RALPH_ANTIGRAVITY_TIMEOUT:-30m}"
IMPLEMENTATION_TIMEOUT="${RALPH_IMPLEMENTATION_TIMEOUT:-1800}"
VERIFICATION_TIMEOUT="${RALPH_VERIFICATION_TIMEOUT:-300}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HARNESS_CONFIG="$SCRIPT_DIR/../config/harness.json"

# A configuracao compartilhada pelo menu e pelo Ralph Web so preenche valores
# ausentes: flags e variaveis de ambiente continuam sendo a autoridade final.
CONFIG_PRIORITY_QUEUE=""
CONFIG_VERIFY_QUEUE=""
if [ -s "$HARNESS_CONFIG" ]; then
  PYTHON_CMD=()
  if command -v python3 >/dev/null 2>&1 && python3 -c '' </dev/null 2>/dev/null; then
    PYTHON_CMD=(python3)
  elif [ -x /Library/Developer/CommandLineTools/usr/bin/python3 ] && arch -arm64 /Library/Developer/CommandLineTools/usr/bin/python3 -c '' </dev/null 2>/dev/null; then
    PYTHON_CMD=(arch -arm64 /Library/Developer/CommandLineTools/usr/bin/python3)
  fi
  if [ "${#PYTHON_CMD[@]}" -gt 0 ]; then
    IFS='|' read -r config_impl_model config_verify_model config_impl_minutes config_verify_minutes config_default_engine CONFIG_PRIORITY_QUEUE CONFIG_VERIFY_QUEUE < <(
      "${PYTHON_CMD[@]}" - "$HARNESS_CONFIG" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    d = {}
m = d.get("models") or {}
l = d.get("limits") or {}
engines = d.get("engines") or []
pq = m.get("priority_queue") or []
vq = m.get("verify_queue") or []
print("|".join([
    str(m.get("implementation") or ""),
    str(m.get("verification") or ""),
    str(l.get("implementation_minutes") or ""),
    str(l.get("verification_minutes") or ""),
    str(engines[0]) if engines else "",
    ",".join(str(x) for x in pq if x),
    ",".join(str(x) for x in vq if x),
]))
PY
    ) || true
  else
    config_impl_model=$(sed -nE 's/^[[:space:]]*"implementation"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$HARNESS_CONFIG" | head -1)
    config_verify_model=$(sed -nE 's/^[[:space:]]*"verification"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$HARNESS_CONFIG" | head -1)
    config_impl_minutes=$(sed -nE 's/^[[:space:]]*"implementation_minutes"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/p' "$HARNESS_CONFIG" | head -1)
    config_verify_minutes=$(sed -nE 's/^[[:space:]]*"verification_minutes"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/p' "$HARNESS_CONFIG" | head -1)
    config_default_engine=""
  fi
  [ -z "$IMPLEMENTATION_MODEL" ] && [ -n "${config_impl_model:-}" ] && IMPLEMENTATION_MODEL="$config_impl_model"
  [ -z "${RALPH_VERIFY_MODEL:-}" ] && [ -n "${config_verify_model:-}" ] && VERIFY_MODEL="$config_verify_model"
  [ -z "${RALPH_IMPLEMENTATION_TIMEOUT:-}" ] && [ -n "${config_impl_minutes:-}" ] && IMPLEMENTATION_TIMEOUT=$((config_impl_minutes * 60))
  [ -z "${RALPH_VERIFICATION_TIMEOUT:-}" ] && [ -n "${config_verify_minutes:-}" ] && VERIFICATION_TIMEOUT=$((config_verify_minutes * 60))
  [ -z "$ENGINE" ] && [ -n "${config_default_engine:-}" ] && ENGINE="$config_default_engine"
fi

if [ -z "$MODEL_QUEUE_ARG" ] && [ "$ENGINE_EXPLICIT" = false ] && [ -z "${RALPH_IMPLEMENTATION_MODEL:-}" ] && [ -n "$CONFIG_PRIORITY_QUEUE" ]; then
  MODEL_QUEUE_ARG="$CONFIG_PRIORITY_QUEUE"
fi
if [ -z "$VERIFY_QUEUE_ARG" ] && [ "$ENGINE_EXPLICIT" = false ] && [ -z "${RALPH_VERIFY_MODEL:-}" ] && [ -n "$CONFIG_VERIFY_QUEUE" ]; then
  VERIFY_QUEUE_ARG="$CONFIG_VERIFY_QUEUE"
fi

if [ -z "$ENGINE" ]; then
  ENGINE="codex"
fi

TEST_CMD=""
SAIL_BIN=""
LIMIT_WAITS=0
ACTIVE_MODEL=""
MODEL_FAILOVERS=0
declare -a IMPLEMENTATION_ROUTES=()
declare -a VERIFY_ROUTES=()
declare -A DISABLED_ROUTES=()
# Arquivo da fase corrente: o watcher do stream usa os titulos das tasks para
# casar um arquivo escrito com a task que o menciona.
CURRENT_PHASE_FILE=""

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Com --dashboard o painel e dono da tela: as linhas de log vao para
# LOG_SINK (.phases/logs/ralph.log) em vez de disputar o terminal.
LOG_SINK=""

emit() { if [ -n "$LOG_SINK" ]; then echo -e "$1" >> "$LOG_SINK"; else echo -e "$1"; fi; }

log()     { emit "${BLUE}[$(date '+%H:%M:%S')]${NC} $1"; }
success() { emit "${GREEN}[$(date '+%H:%M:%S')] $1${NC}"; }
warn()    { emit "${YELLOW}[$(date '+%H:%M:%S')] $1${NC}"; }
fail()    { emit "${RED}[$(date '+%H:%M:%S')] $1${NC}"; }

format_duration() {
  local total_seconds=$1
  local hours=$((total_seconds / 3600))
  local minutes=$(((total_seconds % 3600) / 60))
  local seconds=$((total_seconds % 60))

  if [ "$hours" -gt 0 ]; then
    printf "%dh %dm %ds" "$hours" "$minutes" "$seconds"
  elif [ "$minutes" -gt 0 ]; then
    printf "%dm %ds" "$minutes" "$seconds"
  else
    printf "%ds" "$seconds"
  fi
}

# Resolve o binario de timeout disponivel (GNU timeout no Linux ou gtimeout no macOS).
ralph_timeout_cmd() {
  if command -v timeout >/dev/null 2>&1; then
    printf '%s' 'timeout'
    return 0
  fi
  if command -v gtimeout >/dev/null 2>&1; then
    printf '%s' 'gtimeout'
    return 0
  fi
  return 1
}

# Calcula SHA-256 de arquivos ou stdin de forma portavel entre Linux e macOS.
ralph_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$@"
  else
    shasum -a 256 "$@"
  fi
}

# Formata um timestamp Unix de forma compativel com GNU date (Linux) e BSD date (macOS).
ralph_format_epoch() {
  local epoch="$1" fmt="$2"
  date -d "@$epoch" "+$fmt" 2>/dev/null || date -r "$epoch" "+$fmt" 2>/dev/null || printf '%s' "$epoch"
}

# Condensa uma mensagem de falha em linha unica para META[last_error], preservando detalhes da task.
format_last_error() {
  local raw="$1" flat
  flat=$(printf '%s' "$raw" | tr '\r\n\t' '   ' | tr -s ' ')
  flat="${flat#"${flat%%[![:space:]]*}"}"
  flat="${flat%"${flat##*[![:space:]]}"}"
  printf '%s' "${flat:0:220}"
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------

engine_binary_for() {
  case "$1" in
    codex|claude|opencode) printf '%s' "$1" ;;
    antigravity)           printf '%s' 'agy' ;;
  esac
}

engine_binary() {
  engine_binary_for "$ENGINE"
}

engine_install_hint_for() {
  case "$1" in
    codex)       printf '%s' 'npm install -g @openai/codex' ;;
    claude)      printf '%s' 'npm install -g @anthropic-ai/claude-code' ;;
    opencode)    printf '%s' 'https://opencode.ai/docs' ;;
    antigravity) printf '%s' 'https://antigravity.google/docs/cli/install/' ;;
  esac
}

engine_install_hint() {
  engine_install_hint_for "$ENGINE"
}

route_engine() {
  local route="$1" prefix
  if [[ "$route" == *:* ]]; then
    prefix="${route%%:*}"
    case "$prefix" in
      codex|claude|opencode|antigravity)
        printf '%s' "$prefix"
        return 0
        ;;
    esac
  fi
  printf '%s' "$ENGINE"
}

route_model() {
  local route="$1" prefix
  if [[ "$route" == *:* ]]; then
    prefix="${route%%:*}"
    case "$prefix" in
      codex|claude|opencode|antigravity)
        printf '%s' "${route#*:}"
        return 0
        ;;
    esac
  fi
  printf '%s' "$route"
}

normalize_route() {
  local raw="$1" prefix
  if [[ "$raw" == *:* ]]; then
    prefix="${raw%%:*}"
    case "$prefix" in
      codex|claude|opencode|antigravity)
        printf '%s' "$raw"
        return 0
        ;;
    esac
  fi
  printf '%s:%s' "$ENGINE" "$raw"
}

parse_route_csv() {
  local csv="$1" item trimmed
  local -a items=()
  IFS=',' read -r -a items <<< "$csv"
  for item in "${items[@]}"; do
    trimmed="${item#"${item%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    [ -n "$trimmed" ] || continue
    printf '%s\n' "$(normalize_route "$trimmed")"
  done
}

load_model_policy() {
  IMPLEMENTATION_ROUTES=()
  VERIFY_ROUTES=()

  if [ -n "$MODEL_QUEUE_ARG" ]; then
    local r
    while IFS= read -r r; do
      [ -n "$r" ] && IMPLEMENTATION_ROUTES+=("$r")
    done < <(parse_route_csv "$MODEL_QUEUE_ARG")
    if [ "${#IMPLEMENTATION_ROUTES[@]}" -eq 0 ]; then
      fail "Fila de modelos vazia (--model-queue)."
      exit 1
    fi
    if [ "$ENGINE_EXPLICIT" = false ]; then
      ENGINE=$(route_engine "${IMPLEMENTATION_ROUTES[0]}")
    fi
    IMPLEMENTATION_MODEL=$(route_model "${IMPLEMENTATION_ROUTES[0]}")
  elif [ -n "$IMPLEMENTATION_MODEL" ]; then
    IMPLEMENTATION_ROUTES=("$(normalize_route "$IMPLEMENTATION_MODEL")")
    IMPLEMENTATION_MODEL=$(route_model "${IMPLEMENTATION_ROUTES[0]}")
  else
    IMPLEMENTATION_ROUTES=("$ENGINE:")
  fi

  if [ -n "$VERIFY_QUEUE_ARG" ]; then
    local vr
    while IFS= read -r vr; do
      [ -n "$vr" ] && VERIFY_ROUTES+=("$vr")
    done < <(parse_route_csv "$VERIFY_QUEUE_ARG")
  elif [ -n "${RALPH_VERIFY_MODEL:-}" ]; then
    VERIFY_ROUTES=("$(normalize_route "$RALPH_VERIFY_MODEL")")
    VERIFY_MODEL=$(route_model "${VERIFY_ROUTES[0]}")
  elif [ -n "$VERIFY_MODEL" ]; then
    VERIFY_ROUTES=("$(normalize_route "$VERIFY_MODEL")")
    VERIFY_MODEL=$(route_model "${VERIFY_ROUTES[0]}")
  elif [ -n "$MODEL_QUEUE_ARG" ]; then
    VERIFY_ROUTES=("${IMPLEMENTATION_ROUTES[@]}")
  elif [ "$ENGINE" = "claude" ]; then
    VERIFY_MODEL="sonnet"
    VERIFY_ROUTES=("claude:sonnet")
  else
    VERIFY_ROUTES=("$ENGINE:")
  fi
}

next_available_route() {
  local mode="$1" route
  local -a routes=()
  if [ "$mode" = "verify" ]; then routes=("${VERIFY_ROUTES[@]}")
  else routes=("${IMPLEMENTATION_ROUTES[@]}"); fi

  for route in "${routes[@]}"; do
    if [ -z "${DISABLED_ROUTES[$route]:-}" ]; then
      printf '%s' "$route"
      return 0
    fi
  done
  return 1
}

load_engine_adapter() {
  local adapter_dir adapter
  adapter_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/engines"
  adapter="$adapter_dir/$ENGINE.sh"
  if [ ! -f "$adapter" ]; then
    fail "Engine invalida: $ENGINE. Use codex, claude, opencode ou antigravity."
    exit 1
  fi
  # shellcheck source=/dev/null
  source "$adapter"
}

resolve_input_file() {
  if [ -n "$INPUT_FILE" ]; then
    INPUT_SOURCE="$INPUT_FILE"
    if [ -d "$INPUT_FILE" ]; then
      local feature_dir="$INPUT_FILE" phases_dir aggregate_tmp aggregate_file input_hash slug file
      if [ "$(basename "$feature_dir")" = "phases" ]; then
        phases_dir="$feature_dir"
        feature_dir="$(dirname "$feature_dir")"
      else
        phases_dir="$feature_dir/phases"
      fi
      if [ ! -d "$phases_dir" ]; then
        fail "Diretorio de fases nao encontrado: $phases_dir"
        exit 1
      fi

      local -a phase_files=()
      while IFS= read -r file; do phase_files+=("$file"); done \
        < <(find "$phases_dir" -mindepth 2 -maxdepth 2 -type f -name PHASES.md | LC_ALL=C sort)
      if [ "${#phase_files[@]}" -eq 0 ]; then
        fail "Nenhum PHASES.md encontrado em $phases_dir"
        exit 1
      fi

      mkdir -p "$PHASES_ROOT/inputs"
      local repo_root
      repo_root=$(pwd -P)
      input_hash=$({ for file in "${phase_files[@]}"; do
        local abs_file rel_file
        abs_file="$(cd "$(dirname "$file")" && pwd -P)/$(basename "$file")"
        rel_file="${abs_file#"$repo_root"/}"
        ralph_sha256 "$rel_file" 2>/dev/null || ralph_sha256 "$file"
      done; } | ralph_sha256 | cut -c1-12)
      slug="$(basename "$feature_dir")"
      aggregate_file="$PHASES_ROOT/inputs/${slug}-${input_hash}.md"
      aggregate_tmp="$aggregate_file.$$"
      : > "$aggregate_tmp"
      for file in "${phase_files[@]}"; do
        cat "$file" >> "$aggregate_tmp"
        printf '\n\n## Combined input boundary\n\n' >> "$aggregate_tmp"
      done
      mv -f "$aggregate_tmp" "$aggregate_file"
      INPUT_FILE="$aggregate_file"
      log "Entrada da feature: ${#phase_files[@]} arquivos PHASES.md combinados em ordem"
    fi
    return 0
  fi

  if [ -f ".spec/init/project-phases.md" ]; then
    INPUT_FILE=".spec/init/project-phases.md"
  elif [ -f ".spec/project-phases.md" ]; then
    INPUT_FILE=".spec/project-phases.md"
    warn "Usando .spec/project-phases.md (layout pre-init). O padrao atual e .spec/init/project-phases.md."
  else
    fail "Nenhum documento de fases encontrado."
    fail "Esperado .spec/init/project-phases.md (rode /init:project-phases) ou passe o caminho como argumento."
    exit 1
  fi
  INPUT_SOURCE="$INPUT_FILE"
}

validate_input_format() {
  local top_level
  top_level=$(grep -cE '^## Phase [0-9]+: ' "$INPUT_FILE" || true)

  if [ "$top_level" -lt 1 ]; then
    fail "Contrato de formato violado: nenhum heading '## Phase N: <titulo>' em $INPUT_FILE"
    fail "ralph quebra o documento por esse heading. Corrija o documento antes de rodar."
    exit 1
  fi

  local malformed
  malformed=$(grep -E '^## Phase' "$INPUT_FILE" | grep -vE '^## Phase [0-9]+: ' || true)
  if [ -n "$malformed" ]; then
    fail "Contrato de formato violado: headings '## Phase' fora do formato '## Phase N: <titulo>':"
    echo "$malformed" | sed 's/^/    /'
    fail "Uma fase com heading torto some silenciosamente do run. Corrija antes de gastar tokens."
    exit 1
  fi

  local duplicated
  duplicated=$(sed -nE 's/^## Phase ([0-9]+): .*/\1/p' "$INPUT_FILE" | sort -n | uniq -d | paste -sd ', ' -)
  if [ -n "$duplicated" ]; then
    fail "Contrato de formato violado: numeros de fase repetidos: $duplicated"
    fail "Cada arquivo em phases/*/PHASES.md deve declarar um numero de fase unico."
    exit 1
  fi

  log "Formato do input OK ($top_level fases declaradas)"
}

# Laravel Sail: a suite roda DENTRO do container. Rodar `composer test` /
# `php artisan test` no host falha (sem PHP, sem banco, sem rede do compose).
# Ecoa o caminho do binario sail quando o projeto usa Sail.
detect_sail() {
  [ -f artisan ] || return 1
  if [ -x vendor/bin/sail ]; then
    echo "vendor/bin/sail"
    return 0
  fi
  # Sail declarado no composer.json mas vendor/ ainda nao instalado.
  if [ -f composer.json ] && grep -qF 'laravel/sail' composer.json; then
    echo "vendor/bin/sail"
    return 0
  fi
  return 1
}

# Containers de pe? O wrapper do sail imprime "Sail is not running." e sai != 0.
sail_running() {
  local out rc=0
  out=$("$SAIL_BIN" ps 2>&1) || rc=$?
  grep -qiF 'is not running' <<< "$out" && return 1
  [ "$rc" -ne 0 ] && return 1
  grep -qiE '(^|[[:space:]])(Up|running)([[:space:]]|$)' <<< "$out"
}

# O comando de teste invoca o sail? Olha o executavel (1o token), nao a string
# inteira: um caminho como /tmp/sail-fixture/test.sh nao usa sail.
test_cmd_uses_sail() {
  local first="${TEST_CMD%% *}"
  [ "$(basename -- "$first")" = "sail" ]
}

# Gate 2 so tem valor se rodar de verdade. Sail com containers parados falha
# toda fase e queima ciclos de correcao inuteis — aborta antes da 1a sessao.
check_sail_running() {
  [ -n "$SAIL_BIN" ] || return 0
  test_cmd_uses_sail || return 0

  if [ ! -x "$SAIL_BIN" ]; then
    fail "Laravel Sail detectado, mas $SAIL_BIN nao existe."
    fail "Rode a instalacao de dependencias do projeto (ex: composer install) antes."
    exit 1
  fi

  if ! sail_running; then
    fail "Laravel Sail detectado, mas os containers nao estao de pe."
    fail "A suite de testes (gate 2) roda dentro do container e falharia em toda fase."
    fail "Suba o ambiente antes de rodar o ralph:"
    fail "    $SAIL_BIN up -d"
    exit 1
  fi

  log "Sail: containers de pe"
}

# O gate 2 roda este comando uma vez por ciclo, em toda fase. Se o executavel
# nao existe, TODA fase reprova por um motivo que nao tem nada a ver com o
# codigo, queimando os 3 ciclos de correcao de cada uma — o mesmo estrago que o
# check de containers do Sail evita. Melhor abortar antes da primeira sessao.
#
# O caso real: RALPH_TEST_CMD="vendor/bin/sail ..." exportado no shell do dev
# vence a deteccao por manifest em QUALQUER projeto que ele rode, inclusive um
# sem Sail nenhum. A mensagem precisa dizer de onde o comando veio.
check_test_cmd_runnable() {
  local origin="$1"
  local first="${TEST_CMD%% *}"

  if [[ "$first" == */* ]]; then
    [ -x "$first" ] && return 0
  else
    command -v "$first" > /dev/null 2>&1 && return 0
  fi

  fail "Comando de teste do gate 2 nao executavel: '$first'"
  fail "Comando completo ($origin): $TEST_CMD"
  case "$origin" in
    RALPH_TEST_CMD)
      fail "Essa variavel esta exportada no seu ambiente e vence a deteccao por"
      fail "manifest em qualquer projeto. Para este run, sobreponha com:"
      fail "    --test-cmd '<comando deste projeto>'"
      fail "ou limpe a variavel:  env -u RALPH_TEST_CMD $0 ..."
      ;;
    *)
      fail "Passe --test-cmd '<comando>' com o runner correto deste projeto."
      ;;
  esac
  fail "Abortando antes da primeira sessao: todo gate 2 falharia e queimaria os ciclos de correcao."
  exit 1
}

resolve_test_cmd() {
  SAIL_BIN="$(detect_sail || true)"

  if [ -n "$TEST_CMD_FLAG" ]; then
    TEST_CMD="$TEST_CMD_FLAG"
    log "Gate 2 — comando de teste (--test-cmd): $TEST_CMD"
    check_sail_running
    check_test_cmd_runnable "--test-cmd"
    return 0
  fi

  if [ -n "${RALPH_TEST_CMD:-}" ]; then
    TEST_CMD="$RALPH_TEST_CMD"
    log "Gate 2 — comando de teste (RALPH_TEST_CMD): $TEST_CMD"
    check_sail_running
    check_test_cmd_runnable "RALPH_TEST_CMD"
    return 0
  fi

  # Sail vem ANTES de composer/npm: num projeto Laravel dockerizado o host nao
  # tem PHP nem acesso ao banco, e `composer test` mentiria como gate.
  if [ -n "$SAIL_BIN" ]; then
    TEST_CMD="$SAIL_BIN test"
  elif [ -f composer.json ] && grep -qE '"test"[[:space:]]*:' composer.json; then
    TEST_CMD="composer test"
  elif [ -f artisan ]; then
    TEST_CMD="php artisan test"
  elif [ -f package.json ] && grep -qE '"test"[[:space:]]*:' package.json; then
    TEST_CMD="npm test"
  elif [ -f pytest.ini ] || { [ -f pyproject.toml ] && grep -qF '[tool.pytest' pyproject.toml; }; then
    TEST_CMD="pytest"
  elif [ -f go.mod ]; then
    TEST_CMD="go test ./..."
  elif [ -f Cargo.toml ]; then
    TEST_CMD="cargo test"
  fi

  if [ -n "$TEST_CMD" ]; then
    log "Gate 2 — comando de teste (detectado): $TEST_CMD"
    check_sail_running
    check_test_cmd_runnable "detectado"
  else
    warn "Gate 2 DESABILITADO: nenhum comando de teste resolvido."
    if [ "$VERIFY_MODE" = "off" ]; then
      warn "--no-verify tambem desligou o gate 3: NENHUMA validacao mecanica ativa."
    else
      warn "Passe --test-cmd '<cmd>' ou defina RALPH_TEST_CMD. O gate 3 (verificador) roda em toda fase."
    fi
  fi
}

is_phase_selected() {
  local num=$((10#$1)) item trimmed
  [ -z "$SELECTED_PHASES" ] && return 0
  local -a items=()
  IFS=',' read -r -a items <<< "$SELECTED_PHASES"
  for item in "${items[@]}"; do
    trimmed="${item//[[:space:]]/}"
    [ -n "$trimmed" ] || continue
    if [[ "$trimmed" =~ ^[0-9]+$ ]] && [ "$((10#$trimmed))" -eq "$num" ]; then
      return 0
    fi
  done
  return 1
}

validate_selected_phases() {
  [ -z "$SELECTED_PHASES" ] && return 0
  local -a items=()
  local item trimmed count=0
  IFS=',' read -r -a items <<< "$SELECTED_PHASES"
  for item in "${items[@]}"; do
    trimmed="${item//[[:space:]]/}"
    [ -n "$trimmed" ] || continue
    if ! [[ "$trimmed" =~ ^[0-9]+$ ]]; then
      fail "Valor invalido em --phases: '$trimmed'. Use numeros separados por virgula (ex: --phases 1,3)."
      exit 1
    fi
    count=$((count + 1))
  done
  if [ "$count" -eq 0 ]; then
    fail "Nenhuma fase informada em --phases."
    exit 1
  fi
}

preflight_checks() {
  case "$ENGINE" in
    codex|claude|opencode|antigravity) ;;
    *)
      fail "Engine invalida: $ENGINE. Use codex, claude, opencode ou antigravity."
      exit 1
      ;;
  esac

  if ! [[ "$FROM_PHASE" =~ ^[0-9]+$ ]]; then
    fail "Valor invalido para --from: '$FROM_PHASE'. Use um numero inteiro (ex: --from 5)."
    exit 1
  fi

  validate_selected_phases

  if ! [[ "$MAX_CYCLES" =~ ^[0-9]+$ ]] || [ "$MAX_CYCLES" -lt 1 ]; then
    fail "Valor invalido para --max-cycles: '$MAX_CYCLES'. Use um inteiro >= 1."
    exit 1
  fi

  case "$VERIFY_MODE" in
    auto|always|off) ;;
    *)
      fail "Valor invalido para RALPH_VERIFY: '$VERIFY_MODE'. Use auto, always ou off."
      exit 1
      ;;
  esac

  load_model_policy

  local -A checked_engines=()
  local route eng engine_bin
  for route in "$ENGINE:" "${IMPLEMENTATION_ROUTES[@]+"${IMPLEMENTATION_ROUTES[@]}"}" "${VERIFY_ROUTES[@]+"${VERIFY_ROUTES[@]}"}"; do
    eng=$(route_engine "$route")
    [ -z "${checked_engines[$eng]:-}" ] || continue
    checked_engines[$eng]=1
    if [ ! -f "$SCRIPT_DIR/engines/$eng.sh" ]; then
      fail "Engine invalida nas rotas de modelos: $eng"
      exit 1
    fi
    engine_bin=$(engine_binary_for "$eng")
    if ! command -v "$engine_bin" &> /dev/null; then
      fail "$engine_bin CLI nao encontrado para o engine $eng. Instale/consulte: $(engine_install_hint_for "$eng")"
      exit 1
    fi
  done

  if ! git rev-parse --is-inside-work-tree &> /dev/null 2>&1; then
    fail "Requer um repositorio git."
    exit 1
  fi

  resolve_input_file

  if [ ! -f "$INPUT_FILE" ]; then
    fail "Arquivo nao encontrado: $INPUT_FILE"
    exit 1
  fi

  validate_input_format
  resolve_test_cmd

  success "Pre-checks OK (engine: $ENGINE, input: $INPUT_FILE)"
}

# ---------------------------------------------------------------------------
# Split + progresso
# ---------------------------------------------------------------------------

manifest_entries() { grep -v '^#' "$MANIFEST" || true; }

# Cada run possui sua propria arvore. O ponteiro current e deliberadamente um
# arquivo (nao symlink): funciona igual no macOS/Linux e e simples para o
# monitor web e para ferramentas que montam o repositorio em volume.
prepare_run_layout() {
  mkdir -p "$RUNS_DIR" "$PROGRESS_DIR"

  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    local holder=""
    [ -f "$LOCK_DIR/pid" ] && holder=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
    fail "Ja existe uma execucao Ralph neste repositorio${holder:+ (PID $holder)}."
    fail "Aguarde o run terminar ou confirme que o processo indicado nao esta mais ativo antes de remover o lock."
    exit 1
  fi
  printf '%s\n' "$$" > "$LOCK_DIR/pid"

  RUN_ID="run-$(date '+%Y%m%d-%H%M%S')-$$"
  RUN_DIR="$RUNS_DIR/$RUN_ID"
  PHASES_DIR="$RUN_DIR/phases"
  LOG_DIR="$RUN_DIR/logs"
  PROMPT_DIR="$RUN_DIR/prompts"
  STATE_DIR="$RUN_DIR/state"
  MANIFEST="$RUN_DIR/manifest.txt"
  RUN_STATE="$STATE_DIR/run.tsv"
  LIVE_STATE="$STATE_DIR/live.tsv"
  RALPH_LOG="$LOG_DIR/ralph.log"

  local input_hash
  input_hash=$(ralph_sha256 "$INPUT_FILE" | cut -c1-12)
  PROGRESS_FILE="$PROGRESS_DIR/$(basename "$INPUT_FILE")-$input_hash.progress"
  mkdir -p "$PHASES_DIR" "$LOG_DIR" "$PROMPT_DIR" "$STATE_DIR"

  # Compatibilidade: um run anterior ao historico guardava o progresso em
  # .phases/.progress e o manifest na raiz. Migra somente quando o stamp prova
  # que se trata exatamente do mesmo documento de fases.
  local legacy_manifest="$PHASES_ROOT/manifest.txt" legacy_progress="$PHASES_ROOT/.progress"
  if [ ! -f "$PROGRESS_FILE" ] && [ -f "$legacy_manifest" ] && [ -f "$legacy_progress" ]; then
    local legacy_stamp new_stamp
    legacy_stamp=$(sed -n '1s/^# stamp: //p' "$legacy_manifest")
    new_stamp="$(basename "$INPUT_FILE")@sha256:$input_hash"
    if [ "$legacy_stamp" = "$new_stamp" ]; then
      cp "$legacy_progress" "$PROGRESS_FILE"
      log "Progresso legado importado para o historico do run"
    fi
  fi

  local current_tmp="$CURRENT_RUN_FILE.$$"
  printf '%s\n' "$RUN_ID" > "$current_tmp"
  mv -f "$current_tmp" "$CURRENT_RUN_FILE"

  # Fachada compatível para automações antigas que liam o último run no layout
  # plano. Nunca substitui diretórios físicos legados; nesses casos o ponteiro
  # `current` continua sendo a fonte de verdade.
  local name target
  for name in logs prompts state; do
    target="runs/$RUN_ID/$name"
    if [ -L "$PHASES_ROOT/$name" ]; then rm -f "$PHASES_ROOT/$name"; fi
    if [ ! -e "$PHASES_ROOT/$name" ]; then ln -s "$target" "$PHASES_ROOT/$name"; fi
  done
  if [ -L "$PHASES_ROOT/.progress" ]; then rm -f "$PHASES_ROOT/.progress"; fi
  if [ ! -e "$PHASES_ROOT/.progress" ]; then
    ln -s "progress/$(basename "$PROGRESS_FILE")" "$PHASES_ROOT/.progress"
  fi
}

release_run_lock() {
  [ -d "$LOCK_DIR" ] || return 0
  local holder=""
  [ -f "$LOCK_DIR/pid" ] && holder=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
  [ -z "$holder" ] || [ "$holder" = "$$" ] || return 0
  rm -f "$LOCK_DIR/pid"
  rmdir "$LOCK_DIR" 2>/dev/null || true
}

split_phases() {
  log "Quebrando $INPUT_FILE em fases..."

  local new_stamp progress_backup=""
  new_stamp="$(basename "$INPUT_FILE")@sha256:$(ralph_sha256 "$INPUT_FILE" | cut -c1-12)"

  if [ -f "$PROGRESS_FILE" ]; then
    progress_backup=$(cat "$PROGRESS_FILE")
  fi

  # PHASES_DIR e exclusivo deste run; nunca apaga runs historicos.
  rm -rf "$PHASES_DIR"
  mkdir -p "$PHASES_DIR" "$LOG_DIR" "$PROMPT_DIR"

  # O caminho do progresso ja inclui o hash do input; ele so pode pertencer a
  # este documento de fases.
  if [ -n "$progress_backup" ]; then
    printf '%s\n' "$progress_backup" > "$PROGRESS_FILE"
    log "Progresso anterior preservado (input inalterado)"
  fi

  echo "# stamp: $new_stamp" > "$MANIFEST"

  local current_file=""
  local phase_count=0

  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ ^##[[:space:]]+Phase[[:space:]]+([0-9]+):[[:space:]]*(.*)$ ]]; then
      phase_count=$((phase_count + 1))

      local phase_num="${BASH_REMATCH[1]}"
      local phase_title="${BASH_REMATCH[2]}"
      phase_title="$(echo "$phase_title" | sed 's/[[:space:]]*$//')"

      local slug
      slug=$(printf 'phase-%02d' "$phase_num")

      current_file="$PHASES_DIR/${slug}.md"
      echo "$line" > "$current_file"
      echo "${slug}.md|${phase_num}|${phase_title}" >> "$MANIFEST"
      continue
    fi

    # Heading nivel 2 que nao e "## Phase N:" (ex: "## Open Questions"):
    # encerra a captura para nao vazar a secao para a ultima fase.
    if [[ "$line" =~ ^##[[:space:]] ]]; then
      current_file=""
      continue
    fi

    if [ -n "$current_file" ]; then
      echo "$line" >> "$current_file"
    fi
  done < "$INPUT_FILE"

  success "$phase_count fases extraidas"
}

is_phase_done() {
  local phase_file="$1"
  [ -f "$PROGRESS_FILE" ] && grep -qxF "$phase_file" "$PROGRESS_FILE"
}

mark_phase_done() {
  echo "$1" >> "$PROGRESS_FILE"
}

# --from N e --phases limpam do progresso apenas as fases selecionadas para execucao.
apply_from_override() {
  [ -f "$PROGRESS_FILE" ] || return 0

  if [ -n "$SELECTED_PHASES" ]; then
    local kept="" file num _rest
    while IFS='|' read -r file num _rest; do
      if ! is_phase_selected "$num" && grep -qxF "$file" "$PROGRESS_FILE"; then
        kept+="$file"$'\n'
      fi
    done < <(manifest_entries)
    printf '%s' "$kept" > "$PROGRESS_FILE"
    log "--phases $SELECTED_PHASES: progresso das fases selecionadas limpo para execucao"
  fi

  [ "$FROM_PHASE" -gt 1 ] || return 0

  local kept="" file num _rest
  while IFS='|' read -r file num _rest; do
    if [ "$num" -lt "$FROM_PHASE" ] && grep -qxF "$file" "$PROGRESS_FILE"; then
      kept+="$file"$'\n'
    fi
  done < <(manifest_entries)

  printf '%s' "$kept" > "$PROGRESS_FILE"
  log "--from $FROM_PHASE: progresso das fases >= $FROM_PHASE limpo"
}

# ---------------------------------------------------------------------------
# Estado observavel (.phases/state/) — consumido por ralph-watch.sh
# ---------------------------------------------------------------------------
#
# Dois arquivos, UM ESCRITOR CADA. O watcher do stream roda em subprocesso (fim
# de pipe) e nao compartilha memoria com o loop principal; se os dois
# escrevessem o mesmo arquivo, um sobrescreveria o outro a cada flush.
#   run.tsv   loop principal: fases, gates, tentativas, meta do run
#   live.tsv  watcher do stream: task corrente e atividade da sessao
# O renderer faz o merge na leitura.
#
# O estado e publicado sempre, com ou sem --dashboard: e o que permite abrir o
# ralph-watch.sh em outro terminal no meio de um run que ja comecou.

declare -A META PH_FILE PH_TITLE PH_STATUS PH_ATTEMPT PH_GATES
declare -A TK_TITLE TK_STATUS TK_COUNT
PHASE_NUMS=()

# Titulos das tasks de uma fase, uma por linha, sem o ruido de markdown.
phase_task_titles() {
  local phase_file="$1"
  [ -f "$PHASES_DIR/$phase_file" ] || return 0
  grep -E '^[[:space:]]*- \[[ x]\]' "$PHASES_DIR/$phase_file" 2>/dev/null \
    | sed -E 's/^[[:space:]]*- \[[ x]\][[:space:]]*//
              s/\*\*Task:\*\*[[:space:]]*//
              s/\*\*//g
              s/`//g
              s/[[:space:]]+$//' \
    || true
}

# Arquivos que cada task declara, para o painel saber em qual task o agente
# esta so de ver o que ele edita. Um plano do /plan traz "Arquivos: `caminho`"
# no corpo do item; e o sinal mais confiavel que existe sem depender de o
# modelo cooperar com nenhum protocolo.
#
# Emite: <indice-da-task><TAB><peso><TAB><caminho>
#   peso 1 = declarado na linha "Arquivos:" (o alvo da task)
#   peso 2 = citado em outro ponto do corpo (referencia, espelho, exemplo)
phase_task_files() {
  local phase_file="$1"
  [ -f "$PHASES_DIR/$phase_file" ] || return 0
  awk '
    # extensoes que caracterizam arquivo de codigo/config; sem isso tokens como
    # "services.iss_rate" (coluna) entrariam como se fossem caminho
    BEGIN {
      split("php js jsx ts tsx vue py rb go rs java kt swift cs sql md yml yaml json xml css scss sass html blade twig sh bash env lock toml ini cfg conf tf gradle", e, " ")
      for (i in e) ext[e[i]] = 1
    }
    /^[[:space:]]*- \[[ xX]\]/ { idx++ }
    idx == 0 { next }
    {
      line = $0
      lvl = (line ~ /Arquivos?:/) ? 1 : 2
      while (match(line, /[A-Za-z0-9_][A-Za-z0-9_.\/-]*\.[A-Za-z0-9]+/)) {
        p = substr(line, RSTART, RLENGTH)
        line = substr(line, RSTART + RLENGTH)
        n = split(p, parts, ".")
        if (!(parts[n] in ext)) continue
        print idx "\t" lvl "\t" p
      }
    }
  ' "$PHASES_DIR/$phase_file" 2>/dev/null || true
}

state_flush() {
  local tmp="$RUN_STATE.$$"
  {
    local k num i
    for k in "${!META[@]}"; do printf 'META\t%s\t%s\n' "$k" "${META[$k]}"; done
    for num in "${PHASE_NUMS[@]}"; do
      printf 'PHASE\t%s\t%s\t%s\t%s\t%s\n' \
        "$num" "${PH_STATUS[$num]}" "${PH_ATTEMPT[$num]}" "${PH_GATES[$num]}" "${PH_TITLE[$num]}"
      for ((i = 1; i <= ${TK_COUNT[$num]:-0}; i++)); do
        printf 'TASK\t%s\t%s\t%s\t%s\n' "$num" "$i" "${TK_STATUS[$num:$i]}" "${TK_TITLE[$num:$i]}"
      done
    done
  } > "$tmp" 2>/dev/null && mv -f "$tmp" "$RUN_STATE" 2>/dev/null || rm -f "$tmp" 2>/dev/null
  return 0
}

state_meta() { META[$1]="$2"; state_flush; }

state_init() {
  mkdir -p "$STATE_DIR"
  : > "$LIVE_STATE"

  META=(
    [project]="$(basename "$(pwd)")"
    [engine]="$ENGINE"
    [model]="${IMPLEMENTATION_MODEL:-—}"
    [profile]="$EXECUTION_PROFILE"
    [failovers]="0"
    [input]="${INPUT_SOURCE:-$INPUT_FILE}"
    [status]="running"
    [started]="$(date +%s)"
    [ended]=""
    [pid]="$$"
    [run]="$RUN_ID"
    [cycle_max]="$MAX_CYCLES"
    [test_cmd]="${TEST_CMD:-—}"
    [phase_cur]=""
    [cycle]=""
    [gate]=""
    [steps]="0"
    [edits]="0"
    [tokens_cycle]=""
    [tokens_total]="0"
    [activity]=""
    [last_error]=""
    [note]=""
  )

  local file num title i t
  while IFS='|' read -r file num title; do
    PHASE_NUMS+=("$num")
    PH_FILE[$num]="$file"
    PH_TITLE[$num]="$title"
    PH_ATTEMPT[$num]="0"
    PH_GATES[$num]="pending pending pending pending"

    if [ "$num" -lt "$FROM_PHASE" ] || ! is_phase_selected "$num"; then
      PH_STATUS[$num]="skipped"
    elif is_phase_done "$file"; then
      PH_STATUS[$num]="done"
    else
      PH_STATUS[$num]="pending"
    fi

    i=0
    while IFS= read -r t; do
      i=$((i + 1))
      TK_TITLE[$num:$i]="$t"
      # Fase ja concluida em run anterior: as tasks dela estao feitas.
      if [ "${PH_STATUS[$num]}" = "done" ]; then TK_STATUS[$num:$i]="done"
      else TK_STATUS[$num:$i]="pending"; fi
    done < <(phase_task_titles "$file")
    TK_COUNT[$num]="$i"
  done < <(manifest_entries)

  META[phase_total]="${#PHASE_NUMS[@]}"
  state_flush
}

# state_gate <fase> <indice 0..3> <pending|run|pass|fail|skip>
state_gate() {
  local num="$1" idx="$2" val="$3"
  local -a g
  read -r -a g <<< "${PH_GATES[$num]}"
  g[$idx]="$val"
  PH_GATES[$num]="${g[*]}"
  META[gate]="G$idx"
  state_flush
}

state_phase_begin() {
  local num="$1" cycle="$2"
  PH_STATUS[$num]="running"
  PH_ATTEMPT[$num]="$cycle"
  PH_GATES[$num]="pending pending pending pending"
  META[phase_cur]="$num"
  META[cycle]="$cycle"
  META[gate]=""
  META[steps]="0"
  META[edits]="0"
  META[tokens_cycle]=""
  META[activity]="iniciando a sessao do engine"
  local i
  for ((i = 1; i <= ${TK_COUNT[$num]:-0}; i++)); do
    # No ciclo de correcao as tasks ja confirmadas pelo verificador permanecem.
    [ "${TK_STATUS[$num:$i]}" = "done" ] || TK_STATUS[$num:$i]="pending"
  done
  : > "$LIVE_STATE"
  state_flush
}

state_phase_end() {
  local num="$1" status="$2"
  PH_STATUS[$num]="$status"
  META[activity]=""
  if [ "$status" = "done" ]; then
    local i
    for ((i = 1; i <= ${TK_COUNT[$num]:-0}; i++)); do TK_STATUS[$num:$i]="done"; done
  fi
  state_flush
}

# Absorve o que o watcher do stream viu (tasks, passos, edicoes e tokens),
# e limpa live.tsv para nao mascarar a atividade dos gates seguintes.
state_absorb_live() {
  local num="$1" kind a b c d
  [ -f "$LIVE_STATE" ] || return 0
  while IFS=$'\t' read -r kind a b c d; do
    case "$kind" in
      LIVE)
        [ -n "${TK_STATUS[$num:$a]+x}" ] || continue
        [ "${TK_STATUS[$num:$a]}" = "done" ] && continue
        TK_STATUS[$num:$a]="$b"
        ;;
      STEPS)
        [[ "$a" =~ ^[0-9]+$ ]] && META[steps]="$a"
        ;;
      EDITS)
        [[ "$a" =~ ^[0-9]+$ ]] && META[edits]="$a"
        ;;
      TOKENS)
        if [[ "$a" =~ ^[0-9]+$ ]] && [ "$a" -gt 0 ]; then
          META[tokens_cycle]="$a"
          META[tokens_total]=$(( ${META[tokens_total]:-0} + a ))
        fi
        ;;
    esac
  done < "$LIVE_STATE"
  : > "$LIVE_STATE"
  state_flush
}

# O Codex pode repetir a mensagem final no mesmo transcript. O gate aceita
# apenas repeticoes identicas por task; ausencia, task fora da faixa e conflito
# continuam sendo falhas para nao mascarar um veredito ambiguo.
declare -A VERIFY_VERDICTS=()
declare -A VERIFY_DETAILS=()
VERIFY_VERDICTS_LOG=""
VERIFY_VERDICTS_EXPECTED=""
VERIFY_VERDICTS_READY=0
VERIFY_VERDICTS_SEEN=0
VERIFY_VERDICTS_REASON=""
GATE_OPERATIONAL=0

parse_verify_verdicts() {
  local verify_log="$1" expected="$2" line clean_line raw_num num verdict detail i seen=0
  local source_file="$verify_log"
  local task_pat='^TASK[[:space:]]+([0-9]+)[[:space:]]*:[[:space:]]*(DONE|INCOMPLETE|BLOCKED)([[:space:]]*.*)?$'
  local bullet_pat='^([-*•]|[0-9]+\.)[[:space:]]+(.*)$'

  VERIFY_VERDICTS=()
  VERIFY_DETAILS=()
  VERIFY_VERDICTS_LOG="$verify_log"
  VERIFY_VERDICTS_EXPECTED="$expected"
  VERIFY_VERDICTS_READY=0
  VERIFY_VERDICTS_SEEN=0
  VERIFY_VERDICTS_REASON=""

  if [ -s "${verify_log}.last" ]; then
    source_file="${verify_log}.last"
  fi

  [ -f "$source_file" ] || {
    VERIFY_VERDICTS_REASON="o log do verificador nao existe"
    return 1
  }

  # Extrai os vereditos das ultimas 150 linhas do log (ou do arquivo .last
  # quando emitido pelo adapter). Isso isola os vereditos finais de eventuais
  # saidas de comandos shell intermediarios que imprimam linhas "TASK <n>:".
  local tail_source
  if [ "$(wc -l < "$source_file")" -gt 150 ]; then
    tail_source=$(tail -n 150 "$source_file")
  else
    tail_source=$(cat "$source_file")
  fi

  while IFS= read -r line; do
    clean_line="${line#"${line%%[![:space:]]*}"}"
    clean_line="${clean_line%$'\r'}"
    if [[ "$clean_line" =~ $bullet_pat ]]; then
      clean_line="${BASH_REMATCH[2]}"
    fi
    clean_line="${clean_line//\`/}"
    clean_line="${clean_line//\*\*/}"

    [[ "$clean_line" =~ $task_pat ]] || continue

    raw_num="${BASH_REMATCH[1]}"
    verdict="${BASH_REMATCH[2]}"
    detail="${BASH_REMATCH[3]:-}"
    detail="${detail%"${detail##*[![:space:]]}"}"
    num=$((10#$raw_num))
    seen=1

    if [ "$num" -lt 1 ] || [ "$num" -gt "$expected" ]; then
      VERIFY_VERDICTS_SEEN="$seen"
      VERIFY_VERDICTS_REASON="o verificador emitiu a task $raw_num, mas a fase possui tasks de 1 a $expected"
      return 1
    fi

    if [ -n "${VERIFY_VERDICTS[$num]+x}" ] && [ "${VERIFY_VERDICTS[$num]}" != "$verdict" ]; then
      VERIFY_VERDICTS_SEEN="$seen"
      VERIFY_VERDICTS_REASON="a task $num recebeu vereditos conflitantes (${VERIFY_VERDICTS[$num]} e $verdict)"
      return 1
    fi

    VERIFY_VERDICTS[$num]="$verdict"
    if [ "$verdict" != "DONE" ] && [ -n "$detail" ]; then
      if [ -z "${VERIFY_DETAILS[$num]:-}" ] || [ "${#detail}" -gt "${#VERIFY_DETAILS[$num]}" ]; then
        VERIFY_DETAILS[$num]="$detail"
      fi
    fi
  done <<< "$tail_source"

  VERIFY_VERDICTS_SEEN="$seen"

  if [ "$seen" -eq 0 ]; then
    VERIFY_VERDICTS_REASON="o verificador nao emitiu nenhuma linha 'TASK <n>: DONE|INCOMPLETE|BLOCKED'"
    return 1
  fi

  for ((i = 1; i <= expected; i++)); do
    if [ -z "${VERIFY_VERDICTS[$i]+x}" ]; then
      VERIFY_VERDICTS_REASON="o verificador nao emitiu veredito para a task $i de $expected"
      return 1
    fi
  done

  VERIFY_VERDICTS_READY=1
  return 0
}

normalized_verify_verdicts() {
  local expected="$1" i verdict detail
  for ((i = 1; i <= expected; i++)); do
    verdict="${VERIFY_VERDICTS[$i]}"
    detail=""
    [ "$verdict" != "DONE" ] && detail="${VERIFY_DETAILS[$i]:-}"
    printf 'TASK %s: %s%s\n' "$i" "$verdict" "$detail"
  done
}

# O veredito normalizado do gate 3 e a verdade sobre cada task: sobrepoe o que
# a sessao achou que fez.
state_tasks_from_verify() {
  local num="$1" verify_log="$2" expected="${TK_COUNT[$1]:-0}" i verdict
  [ -f "$verify_log" ] || return 0

  if [ "$VERIFY_VERDICTS_READY" -ne 1 ] \
    || [ "$VERIFY_VERDICTS_LOG" != "$verify_log" ] \
    || [ "$VERIFY_VERDICTS_EXPECTED" != "$expected" ]; then
    parse_verify_verdicts "$verify_log" "$expected" || return 0
  fi

  for ((i = 1; i <= expected; i++)); do
    verdict="${VERIFY_VERDICTS[$i]}"
    case "$verdict" in
      DONE)       TK_STATUS[$num:$i]="done" ;;
      INCOMPLETE) TK_STATUS[$num:$i]="incomplete" ;;
    esac
  done
  state_flush
}

# ---------------------------------------------------------------------------
# Watcher do stream (Codex, Claude, OpenCode e Antigravity) — progresso ao vivo
# ---------------------------------------------------------------------------
#
# Le o JSONL emitido pelo engine em execucao e traduz para live.tsv: progresso
# por task, atividade corrente, passos, edicoes e tokens consumidos no ciclo.
#
# Roda no fim de um pipe, logo em subprocesso: so escreve arquivo, nunca
# variavel do pai. Sempre retorna 0 — o veredito do engine e do gate 0.

json_str() {
  local line="$1" key="$2" v
  [[ "$line" == *"\"$key\":\""* ]] || return 1
  v="${line#*"\"$key\":\""}"
  printf '%s' "${v%%\"*}"
}

# Extrai o primeiro numero inteiro associado a uma chave JSON na linha.
json_num() {
  local line="$1" key="$2"
  local pat="\"${key}\"[[:space:]]*:[[:space:]]*([0-9]+)"
  if [[ "$line" =~ $pat ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# As CLIs nao usam o mesmo nome para o caminho escrito. Este leitor deliberadamente
# aceita as chaves dos eventos conhecidos; ele so e usado para ferramentas de
# escrita, nunca para Read/Glob/Grep, evitando promover uma task por observacao.
json_path() {
  local line="$1" key value
  for key in file_path filePath filepath path AbsolutePath Path; do
    value=$(json_str "$line" "$key") || continue
    [ -n "$value" ] && { printf '%s' "$value"; return 0; }
  done
  return 1
}

# Texto de campo livre (comando de shell, descricao) vai para uma linha do
# painel: corta o valor em \n / \" e limpa a barra invertida orfa que sobra do
# escape do JSON, senao a atividade aparece como `echo \`.
json_text() {
  local v
  v=$(json_str "$1" "$2") || return 1
  v="${v%%\\n*}"
  v="${v%%\\t*}"
  v="${v%"${v##*[!\\]}"}"
  v="${v//  / }"
  printf '%s' "$v"
}

agent_status_to_ralph() {
  case "$1" in
    in_progress) printf 'running' ;;
    completed)   printf 'done' ;;
    *)           printf 'pending' ;;
  esac
}

# stream_watch <live_file> <phase_num> <quiet> [phase_file]
#
# Fonte primaria: a lista de tarefas do agente. Fonte de reserva: os arquivos
# que ele escreve — nem todo modelo usa a lista, e sem reserva o painel ficaria
# com tudo "pendente" durante uma fase inteira que esta claramente andando.
stream_watch() {
  local live="$1" phase_num="$2" quiet="$3" phase_file="${4:-}"
  local -A st=() idx_of=() codex_seen_items=()
  local -a pending_create=() task_titles=()
  local -a decl_task=() decl_lvl=() decl_path=()
  local next=0 activity="" line tool val tid status idx item_id
  local agent_list_used=0 inferred_max=0 marker_used=0
  local steps=0 edits=0 tokens_in=0 tokens_out=0 tokens_cached=0 tokens_total=0

  # Titulos das tasks, para casar caminho de arquivo -> task.
  if [ -n "$phase_file" ]; then
    while IFS= read -r val; do task_titles+=("$val"); done < <(phase_task_titles "$phase_file")
    # Arquivos declarados por task: o sinal forte, quando o plano os declara.
    while IFS=$'\t' read -r val status tool; do
      [ -n "${tool:-}" ] || continue
      decl_task+=("$val"); decl_lvl+=("$status"); decl_path+=("$tool")
    done < <(phase_task_files "$phase_file")
    status=""; tool=""; val=""
  fi

  # Qual task corresponde a este arquivo?
  #
  # 1) caminho declarado pela propria task ("Arquivos: `app/Models/X.php`") —
  #    o agente edita com caminho absoluto, entao basta ser sufixo;
  # 2) mesmo nome de arquivo entre os declarados;
  # 3) caminho citado em outro ponto do corpo da task (referencia);
  # 4) enunciado da task mencionando o caminho ou o nome do arquivo.
  #
  # A ordem importa: o corpo de uma task costuma citar arquivos de outras
  # (o modelo a espelhar, o teste que a cobre), e casar por esses primeiro
  # jogaria o progresso para a task errada.
  sw_task_for_file() {
    local path="$1" base i t lvl
    base=$(basename -- "$path")
    for lvl in 1 2; do
      for i in "${!decl_path[@]}"; do
        [ "${decl_lvl[$i]}" = "$lvl" ] || continue
        t="${decl_path[$i]}"
        if [ "$path" = "$t" ] || [[ "$path" == *"/$t" ]]; then
          printf '%s' "${decl_task[$i]}"; return 0
        fi
      done
      [ "$lvl" = "1" ] || continue
      for i in "${!decl_path[@]}"; do
        [ "${decl_lvl[$i]}" = "1" ] || continue
        [ "$(basename -- "${decl_path[$i]}")" = "$base" ] || continue
        printf '%s' "${decl_task[$i]}"; return 0
      done
    done
    for i in "${!task_titles[@]}"; do
      t="${task_titles[$i]}"
      if [[ "$t" == *"$path"* ]] || [[ "$t" == *"$base"* ]]; then
        printf '%s' $((i + 1))
        return 0
      fi
    done
    return 1
  }

  # Reserva: o agente escreveu o arquivo da task N. Marca N em andamento e da
  # TODAS as anteriores por concluidas — inclusive as que nunca casaram com um
  # arquivo. Nem toda task cita um: "adicionar as operacoes plus/minus/times a
  # App\Money" e feita dentro do arquivo da task anterior. Promover so as que
  # foram tocadas deixava essas pendentes ate o fim da fase, e o painel dava um
  # salto de "Pendente" direto para "Concluida", como se nunca tivessem rodado.
  #
  # E um palpite baseado na ordem em que o agente trabalha; o gate 3 corrige no
  # fim da fase, e uma task realmente nao feita volta como INCOMPLETE.
  sw_infer_from_file() {
    local path="$1" n i
    [ "$agent_list_used" -eq 1 ] && return 0
    n=$(sw_task_for_file "$path") || return 0
    for ((i = 1; i < n; i++)); do
      st["$i"]="done"
    done
    [ "${st[$n]:-}" = "done" ] || st["$n"]="running"
    [ "$n" -gt "$inferred_max" ] && inferred_max="$n"
    return 0
  }

  # Evita contagem dupla quando o Codex emite item.started e item.completed para o mesmo id.
  sw_count_codex_step() {
    local cid="$1"
    if [ -n "$cid" ]; then
      [ -n "${codex_seen_items[$cid]:-}" ] && return 0
      codex_seen_items["$cid"]=1
    fi
    steps=$((steps + 1))
  }

  sw_flush() {
    local tmp="$live.$$" k
    {
      printf 'PHASE\t%s\n' "$phase_num"
      printf 'ACTIVITY\t%s\n' "$activity"
      printf 'STEPS\t%s\n' "$steps"
      printf 'EDITS\t%s\n' "$edits"
      if [ "$tokens_total" -gt 0 ]; then
        printf 'TOKENS\t%s\t%s\t%s\t%s\n' "$tokens_total" "$tokens_in" "$tokens_out" "$tokens_cached"
      fi
      for k in "${!st[@]}"; do printf 'LIVE\t%s\t%s\n' "$k" "${st[$k]}"; done
    } > "$tmp" 2>/dev/null && mv -f "$tmp" "$live" 2>/dev/null || rm -f "$tmp" 2>/dev/null
  }

  sw_say() {
    [ "$quiet" = "1" ] && return 0
    echo -e "${BLUE}[$(date '+%H:%M:%S')]${NC}   $1"
  }

  # Marcadores RALPH-TASK <n> START|DONE emitidos pelo agente como texto. Sao a
  # fonte primaria: ao contrario da lista de tarefas, existem em sessao headless
  # (onde TaskCreate/TodoWrite simplesmente nao estao disponiveis, mesmo depois
  # de o agente tentar carrega-las com ToolSearch).
  sw_markers() {
    local raw="$1" m n verb hit=0 i
    # `|| [ -n "$m" ]`: o ultimo match pode chegar sem quebra de linha final
    while IFS= read -r m || [ -n "$m" ]; do
      [ -n "$m" ] || continue
      n="${m#RALPH-TASK }"; n="${n%% *}"
      verb="${m##* }"
      [[ "$n" =~ ^[0-9]+$ ]] || continue
      if [ "$marker_used" -eq 0 ]; then
        # o protocolo textual assumiu: descarta o que a reserva inferiu
        marker_used=1
        st=()
      fi
      case "$verb" in
        START)
          # as anteriores ficam concluidas: o agente trabalha em ordem e nao
          # emite DONE de todas quando emenda um item no outro
          for ((i = 1; i < n; i++)); do [ -n "${st[$i]:-}" ] || st["$i"]="done"; done
          [ "${st[$n]:-}" = "done" ] || st["$n"]="running"
          sw_say "task $n em execucao"
          ;;
        DONE)
          st["$n"]="done"
          sw_say "task $n concluida"
          ;;
      esac
      hit=1
    done < <(grep -oE 'RALPH-TASK[[:space:]]+[0-9]+[[:space:]]+(START|DONE)' <<< "$raw" \
             | tr -s '[:blank:]' ' ' || true)
    [ "$hit" -eq 1 ] && sw_flush
    return 0
  }

  # Sinal de vida imediato: a sessao comecou, logo o primeiro item esta em
  # andamento. Sem isto a fase inteira aparecia "Pendente" ate o primeiro
  # evento reconhecido — que, sem lista de tarefas, podia nunca chegar.
  st[1]="running"
  sw_flush

  while IFS= read -r line; do
    # marcadores podem vir em qualquer bloco de texto do assistente (nunca em saida de shell/tool_result)
    case "$line" in
      *'"type":"command_execution"'*|*'"type": "command_execution"'*|*'"type":"tool_result"'*) ;;
      *RALPH-TASK*) sw_markers "$line" ;;
    esac
    [ "$marker_used" -eq 1 ] && agent_list_used=1   # a reserva por arquivo cala
    case "$line" in
      # --- lista de tarefas: TaskCreate / TaskUpdate (CLI 2.x) --------------
      *'"name":"TaskCreate"'*)
        val=$(json_str "$line" subject) || val=""
        pending_create+=("$val")
        activity="planejando: $val"
        # A lista do agente assumiu: descarta o que a reserva tinha inferido.
        if [ "$agent_list_used" -eq 0 ]; then
          agent_list_used=1
          st=()
        fi
        sw_flush
        ;;
      *'"task":{"id":"'*)
        val="${line#*'"task":{"id":"'}"; val="${val%%\"*}"
        next=$((next + 1))
        idx_of["$val"]="$next"
        st["$next"]="pending"
        [ ${#pending_create[@]} -gt 0 ] && pending_create=("${pending_create[@]:1}")
        sw_flush
        ;;
      *'"name":"TaskUpdate"'*)
        tid=$(json_str "$line" taskId) || tid=""
        status=$(json_str "$line" status) || status=""
        idx="${idx_of[$tid]:-$tid}"
        if [[ "$idx" =~ ^[0-9]+$ ]] && [ -n "$status" ]; then
          st["$idx"]=$(agent_status_to_ralph "$status")
          case "$status" in
            in_progress) sw_say "task $idx em execucao" ;;
            completed)   sw_say "task $idx concluida" ;;
          esac
          sw_flush
        fi
        ;;
      # --- lista de tarefas: TodoWrite (CLI anterior) -----------------------
      *'"name":"TodoWrite"'*)
        local rest="$line" chunk i2=0
        agent_list_used=1
        st=()
        while [[ "$rest" == *'"status":"'* ]]; do
          chunk="${rest#*'"status":"'}"
          status="${chunk%%\"*}"
          i2=$((i2 + 1))
          st["$i2"]=$(agent_status_to_ralph "$status")
          rest="$chunk"
        done
        activity="atualizou a lista de tarefas"
        sw_flush
        ;;
      # --- eventos Codex (`codex exec --json`) ------------------------------
      *'"type":"turn.completed"'*|*'"type": "turn.completed"'*)
        local c_in=0 c_out=0 c_cached=0
        c_in=$(json_num "$line" input_tokens 2>/dev/null || printf '0')
        c_out=$(json_num "$line" output_tokens 2>/dev/null || printf '0')
        c_cached=$(json_num "$line" cached_input_tokens 2>/dev/null || printf '0')
        tokens_in=$((tokens_in + c_in))
        tokens_out=$((tokens_out + c_out))
        tokens_cached=$((tokens_cached + c_cached))
        tokens_total=$((tokens_in + tokens_out))
        sw_flush
        ;;
      *'"type":"turn.failed"'*|*'"type": "turn.failed"'*)
        val=$(json_text "$line" message 2>/dev/null) || val="falha no turno"
        activity="codex erro: ${val:0:60}"
        sw_flush
        ;;
      *'"type":"item.started"'*|*'"type":"item.updated"'*|*'"type":"item.completed"'*|*'"type": "item.started"'*|*'"type": "item.updated"'*|*'"type": "item.completed"'*)
        item_id=$(json_str "$line" id 2>/dev/null) || item_id=""
        case "$line" in
          *'"type":"file_change"'*|*'"type": "file_change"'*)
            sw_count_codex_step "$item_id"
            local rest_fc="${line//\"path\": \"/\"path\":\"}" fc_path="" fc_hit=0
            while [[ "$rest_fc" == *'"path":"'* ]]; do
              rest_fc="${rest_fc#*'"path":"'}"
              fc_path="${rest_fc%%\"*}"
              if [ -n "$fc_path" ]; then
                fc_hit=1
                edits=$((edits + 1))
                activity="codex: edit $(basename -- "$fc_path")"
                sw_infer_from_file "$fc_path"
              fi
            done
            [ "$fc_hit" -eq 0 ] && activity="codex: alterou arquivo"
            sw_flush
            ;;
          *'"type":"command_execution"'*|*'"type": "command_execution"'*)
            sw_count_codex_step "$item_id"
            val=$(json_text "$line" command 2>/dev/null) || val=""
            activity="codex: ${val:0:60}"
            sw_flush
            ;;
          *'"type":"mcp_tool_call"'*|*'"type": "mcp_tool_call"'*)
            sw_count_codex_step "$item_id"
            tool=$(json_str "$line" tool 2>/dev/null) || tool="mcp"
            activity="codex: mcp $tool"
            sw_flush
            ;;
          *'"type":"web_search"'*|*'"type": "web_search"'*)
            sw_count_codex_step "$item_id"
            val=$(json_text "$line" query 2>/dev/null) || val=""
            activity="codex: search ${val:0:50}"
            sw_flush
            ;;
          *'"type":"todo_list"'*|*'"type": "todo_list"'*)
            activity="codex: atualizou plano"
            sw_flush
            ;;
        esac
        ;;
      # --- eventos OpenCode -------------------------------------------------
      # `opencode run --format json` publica `tool_use` com o nome em
      # part.tool. Os marcadores RALPH-TASK, tratados acima, continuam sendo a
      # fonte primaria do progresso; aqui so deixamos a atividade observavel.
      *'"type":"tool_use"'*'"part"'*)
        steps=$((steps + 1))
        tool=$(json_str "$line" tool) || tool=""
        case "$tool" in
          edit|write|patch|apply_patch)
            edits=$((edits + 1))
            val=$(json_path "$line") || val=""
            activity="opencode: $tool $(basename -- "${val:-?}")"
            [ -n "$val" ] && sw_infer_from_file "$val"
            ;;
          *) [ -n "$tool" ] && activity="opencode: $tool" ;;
        esac
        sw_flush
        ;;
      *'"type":"step_finish"'*|*'"type": "step_finish"'*)
        local oc_in=0 oc_out=0
        oc_in=$(json_num "$line" input 2>/dev/null || printf '0')
        oc_out=$(json_num "$line" output 2>/dev/null || printf '0')
        if [ $((oc_in + oc_out)) -gt 0 ]; then
          tokens_in=$((tokens_in + oc_in))
          tokens_out=$((tokens_out + oc_out))
          tokens_total=$((tokens_in + tokens_out))
          sw_flush
        fi
        ;;
      # --- eventos Antigravity ---------------------------------------------
      # agy stream-json usa step_update.step_type=tool e tool_name. O formato
      # e distinto do Claude, mas os marcadores textuais passam pelo mesmo
      # caminho acima.
      *'"step_type":"tool"'*|*'"step_type": "tool"'*)
        steps=$((steps + 1))
        tool=$(json_str "$line" tool_name) || tool=""
        case "$tool" in
          write_to_file|replace_file_content|multi_replace_file_content|apply_patch)
            edits=$((edits + 1))
            val=$(json_path "$line") || val=""
            activity="antigravity: $tool $(basename -- "${val:-?}")"
            [ -n "$val" ] && sw_infer_from_file "$val"
            ;;
          *) [ -n "$tool" ] && activity="antigravity: $tool" ;;
        esac
        sw_flush
        ;;
      *'"event":"result"'*|*'"event": "result"'*)
        local agy_in=0 agy_out=0 agy_tot=0
        agy_in=$(json_num "$line" input_tokens 2>/dev/null || printf '0')
        agy_out=$(json_num "$line" output_tokens 2>/dev/null || printf '0')
        agy_tot=$(json_num "$line" total_tokens 2>/dev/null || printf '0')
        if [ "$agy_tot" -gt 0 ] || [ $((agy_in + agy_out)) -gt 0 ]; then
          tokens_in="$agy_in"
          tokens_out="$agy_out"
          tokens_total=$(( agy_tot > 0 ? agy_tot : agy_in + agy_out ))
          sw_flush
        fi
        ;;
      # --- resultado final Claude (tokens acumulados do ciclo) --------------
      *'"type":"result"'*|*'"type": "result"'*)
        local cl_in=0 cl_out=0 cl_cr=0 cl_cc=0
        cl_in=$(json_num "$line" input_tokens 2>/dev/null || printf '0')
        cl_out=$(json_num "$line" output_tokens 2>/dev/null || printf '0')
        cl_cr=$(json_num "$line" cache_read_input_tokens 2>/dev/null || printf '0')
        cl_cc=$(json_num "$line" cache_creation_input_tokens 2>/dev/null || printf '0')
        if [ $((cl_in + cl_out + cl_cr + cl_cc)) -gt 0 ]; then
          tokens_in=$((cl_in + cl_cr + cl_cc))
          tokens_out="$cl_out"
          tokens_cached="$cl_cr"
          tokens_total=$((tokens_in + tokens_out))
          sw_flush
        fi
        ;;
      # --- atividade corrente (Claude) -------------------------------------
      *'"type":"tool_use"'*)
        steps=$((steps + 1))
        tool=$(json_str "$line" name) || tool=""
        case "$tool" in
          Bash)
            val=$(json_text "$line" description) || val=$(json_text "$line" command) || val=""
            activity="bash: ${val:0:60}"
            ;;
          Edit|Write|NotebookEdit)
            edits=$((edits + 1))
            val=$(json_str "$line" file_path) || val=""
            activity="$tool: $(basename -- "${val:-?}")"
            [ -n "$val" ] && sw_infer_from_file "$val"
            ;;
          Read|Glob|Grep)
            activity="lendo o projeto ($tool)"
            ;;
          ToolSearch|"") ;;
          *) activity="$tool" ;;
        esac
        sw_flush
        ;;
    esac
  done
  return 0
}

# ---------------------------------------------------------------------------
# Prompts (auto-contidos — cada sessao e nova)
# ---------------------------------------------------------------------------

context_preamble() {
  cat <<'PREAMBLE'
## Descubra a stack e as convencoes antes de escrever codigo
Este projeto pode ser de qualquer linguagem ou framework. NAO assuma nenhuma
stack. Antes de comecar, LEIA os que existirem, nesta ordem:
1. AGENTS.md ou CLAUDE.md — convencoes, comandos e regras do projeto
2. config/coding-style-profile.md (ou docs/coding-style-profile.md) — guia canonico de estilo e DNA de codigo
3. .spec/init/project-description.md — descricao geral do projeto
4. .spec/init/user-stories.md — user stories
5. .spec/init/database-schema.md — modelo de dados
6. os documentos citados no proprio texto da fase (ex: SPEC.md/PLAN.md da feature)
Identifique nos arquivos reais a linguagem, o framework, as versoes, os
formatadores, os linters e os padroes locais. Antes de escolher uma API,
estrutura ou convencao que dependa da stack, consulte a documentacao oficial da
versao identificada. Se ela nao estiver acessivel, registre a limitacao e use
somente as evidencias locais verificadas. Compare a mudanca com pelo menos um
trecho semelhante quando ele existir.

Use os comandos de build, teste e execucao definidos por esses documentos e pelo
tooling ja presente no repositorio. Se o projeto tiver uma ferramenta de memoria
ou contexto configurada, use-a para entender o historico.

## Diretrizes universais de codigo e engenharia
- Resolva a causa-raiz com a menor mudanca necessaria; nao introduza camadas,
  validacoes, consultas ou dependencias redundantes.
- Mantenha condicoes curtas e legiveis. Extraia valores ou verificacoes nomeadas
  e divida condicoes independentes sem mudar ordem, logica ou efeitos colaterais.
- Respeite a indentacao, o formatador e o estilo do arquivo tocado. Separe por
  linhas em branco as etapas de obtencao, transformacao, decisao, efeito e retorno.
- Toda funcao nova deve receber uma breve descricao no formato adotado pelo
  projeto. Nao crie funcao intermediaria que apenas encaminha uma chamada, salvo
  quando ela preservar contrato, responsabilidade, politica ou tratamento de erro.
- Prepare valores, objetos e colecoes antes das chamadas; evite expressoes longas
  ou estruturas montadas inline como argumentos quando isso reduzir a clareza.
- Evite break, continue e saltos equivalentes; use-os apenas quando a alternativa
  for menos clara ou mais propensa a erro.
- Alinhe atribuicoes e associacoes de mapas/arrays somente quando a linguagem, o
  formatador e o estilo local permitirem.
- Nunca imponha convencoes de outra stack. Frameworks, geradores e ferramentas
  encontrados no projeto definem seus nomes, estruturas, APIs e requisitos.
- Remova depuracao temporaria antes de finalizar e execute as validacoes disponiveis.
PREAMBLE

  # O gate 2 roda ESTE comando. Se o agente rodar outro (ex: `php artisan test`
  # no host de um projeto Sail), ele ve verde e o gate ve vermelho.
  if [ -n "$TEST_CMD" ]; then
    echo
    echo "## Comando de teste deste projeto"
    echo "Rode a suite SEMPRE com:"
    echo
    echo "    $TEST_CMD"
    echo
    echo "Este e o comando exato usado para validar a fase. Nao use outro runner"
    echo "nem rode os testes por fora dele."
    if [ -n "$SAIL_BIN" ]; then
      echo "O projeto usa Laravel Sail: artisan, composer, php e testes rodam DENTRO"
      echo "do container, via '$SAIL_BIN <cmd>'. Nunca rode essas ferramentas no host."
    fi
  fi
}

# O painel acompanha a fase task a task lendo as transicoes da lista de tarefas
# do agente no stream. Todos os quatro engines (Codex, Claude, OpenCode e
# Antigravity) preservam os marcadores como texto nos respectivos eventos JSON.
task_protocol_block() {
  local stream_capable=false r eng
  for r in "${IMPLEMENTATION_ROUTES[@]+"${IMPLEMENTATION_ROUTES[@]}"}"; do
    eng=$(route_engine "$r")
    case "$eng" in codex|claude|opencode|antigravity) stream_capable=true; break ;; esac
  done
  case "$ENGINE" in codex|claude|opencode|antigravity) stream_capable=true ;; esac
  $stream_capable || return 0
  cat <<'PROTO'

## Protocolo de progresso (obrigatorio)
Um orquestrador externo le a sua saida em tempo real para mostrar ao operador
humano em qual item desta fase voce esta. O canal e TEXTO PURO, nao depende de
ferramenta nenhuma: escreva, como uma linha isolada da sua resposta,

    RALPH-TASK <n> START     antes de comecar o item n
    RALPH-TASK <n> DONE      quando o codigo E os testes do item n estiverem prontos

onde `<n>` e a posicao do item `- [ ]` nesta fase (1 para o primeiro, 2 para o
segundo, e assim por diante — nao use o codigo T03/T12 do enunciado).

Regras:
- trabalhe em um item por vez, na ordem;
- emita o START antes da primeira edicao daquele item e o DONE so quando ele
  estiver realmente pronto;
- nao emita DONE de um item que voce nao implementou;
- as duas linhas sao obrigatorias mesmo que o item seja pequeno.

Se a sua sessao tiver ferramenta de lista de tarefas (TaskCreate/TaskUpdate ou
TodoWrite), use-a tambem, com uma tarefa por item na mesma ordem — mas as
linhas `RALPH-TASK` continuam obrigatorias: em sessao headless essa ferramenta
costuma nao existir, e sem as linhas o operador fica cego durante a fase.
PROTO
}

build_impl_prompt() {
  local phase_file="$1" cycle="$2"
  local prompt_file="$PROMPT_DIR/${phase_file%.md}.cycle-${cycle}.txt"

  {
    echo "Voce e um desenvolvedor senior implementando uma fase deste projeto."
    echo
    context_preamble
    task_protocol_block
    cat <<'TASK'

## Sua tarefa agora
Implemente COMPLETAMENTE a fase descrita abaixo.

Para cada item:
1. Implemente o codigo completo (nao deixe TODOs ou placeholders)
2. Crie os testes listados, seguindo o framework de testes do projeto
3. Rode os testes com o comando de teste do projeto
4. Se um teste falhar, corrija o codigo e rode novamente
5. So passe pro proximo item quando os testes passarem

## Regras obrigatorias
- Use SEMPRE os comandos, o runner de testes e as ferramentas ja adotados pelo
  projeto (nao introduza uma stack ou ferramenta nova por conta propria)
- Testes e fixtures/factories devem criar todas as dependencias necessarias
- Nomes de classes, arquivos e metodos devem seguir EXATAMENTE o que esta descrito
- Nao pule nenhum item marcado com [ ]
- Ao final, valide que toda a suite de testes da fase passa

## Fase a implementar
TASK
    cat "$PHASES_DIR/$phase_file"
  } > "$prompt_file"

  echo "$prompt_file"
}

# Prompt de correcao: auto-contido. Carrega a fase inteira + a causa REAL
# da falha (nunca "os testes falharam" generico).
build_fix_prompt() {
  local phase_file="$1" cycle="$2" gate="$3" cause="$4"
  local prompt_file="$PROMPT_DIR/${phase_file%.md}.cycle-${cycle}.txt"

  {
    echo "Voce e um desenvolvedor senior corrigindo uma fase parcialmente implementada."
    echo
    context_preamble
    task_protocol_block
    cat <<'INTRO'

## Situacao
Uma sessao anterior tentou implementar a fase abaixo e NAO passou na verificacao.
Voce esta numa sessao nova: nao tem memoria do que foi feito. Leia o codigo atual
antes de mudar qualquer coisa.

## Regras obrigatorias
- Corrija APENAS o que falta. Nao reimplemente o que ja esta correto e testado.
- Nao deixe TODOs, placeholders ou testes pulados.
- Rode a suite de testes do projeto ao final e garanta que ela passa.
INTRO
    echo
    echo "## Motivo da falha ($gate)"
    echo '```'
    echo "$cause"
    echo '```'
    echo
    echo "## Fase a completar"
    cat "$PHASES_DIR/$phase_file"
  } > "$prompt_file"

  echo "$prompt_file"
}

build_verify_prompt() {
  local phase_file="$1" cycle="$2"
  local prompt_file="$PROMPT_DIR/${phase_file%.md}.verify-${cycle}.txt"

  {
    cat <<'VERIFY'
RALPH_VERIFY

Voce e um verificador independente. NAO escreva, edite ou crie nenhum arquivo.
Seu unico trabalho e ler o codigo real e dizer o que esta feito e o que nao esta.

Confira tambem se a implementacao relacionada a cada task respeita as regras
locais e o perfil de estilo: stack descoberta antes da escolha tecnica, padrao
do projeto, fluxo legivel, funcoes novas documentadas e ausencia de camadas ou
funcoes intermediarias sem responsabilidade. Nao imponha sintaxe ou convencoes
de uma stack que nao esteja presente no projeto. Reporte uma violacao concreta
que impeça a task de atender seu criterio como `INCOMPLETE`.

Para CADA task marcada com `- [ ]` ou `- [x]` na fase abaixo, na ordem em que
aparecem, confira os acceptance criteria contra o codigo real (arquivos, classes,
testes, rotas, migrations — o que a task exigir) e emita EXATAMENTE UMA linha:

TASK <n>: DONE
TASK <n>: INCOMPLETE — <o que falta>
TASK <n>: BLOCKED — <impedimento operacional verificável>

Regras:
- <n> e o indice da task na fase, comecando em 1.
- Uma linha TASK para cada task, sem excecao, sem agrupar.
- Use BLOCKED somente quando uma falha de acesso, ferramenta ou ambiente
  impedir a verificacao; Ralph para a fase sem abrir um ciclo de correcao.
- Leia os entregaveis exigidos pela fase, inclusive documentos e consultas em
  .spec/. A existencia do plano nao comprova que a entrega foi realizada.
- Nao use logs de sessoes anteriores como prova de implementacao. Consulte o
  resultado do teste desta fase quando necessario para avaliar seus criterios.
- Ignore secoes de validacao manual pendente sem checkbox: elas documentam
  acompanhamento futuro e nao sao entrega bloqueante desta fase.
- Nao emita nenhum outro texto alem das linhas TASK.
- Codigo ausente, TODO, placeholder ou teste faltando => INCOMPLETE.
- Na duvida, INCOMPLETE.

Execucao (headless — leia com atencao):
- Voce roda em sessao nao-interativa: o processo MORRE quando este turno acaba.
  Nao existe turno seguinte, nao existe notificacao de tarefa concluida.
- NUNCA rode nada em background (`run_in_background`, `&`, `nohup`) nem espere
  por notificacao de conclusao. O resultado nunca chegara e a fase sera reprovada
  por falta das linhas TASK.
- Rode comandos apenas de forma SINCRONA e apenas se forem rapidos (segundos):
  `grep`, `ls`, `route:list`, `schedule:list`, `test --filter=<Arquivo>`.
- NAO rode a suite completa (`artisan test` sem filtro): ela leva dezenas de
  minutos e nao cabe neste gate. Para tasks cujo criterio e "suite verde",
  verifique pela EXISTENCIA e pelo CONTEUDO dos testes exigidos e pelo log de
  teste da propria fase, e emita o veredito com base nisso.
- Emitir as linhas TASK e a ULTIMA coisa que voce faz e e OBRIGATORIO. Terminar o
  turno sem elas reprova a fase, mesmo que o codigo esteja correto. Se ficou sem
  evidencia suficiente para alguma task, emita INCOMPLETE para ela — nunca
  termine o turno anunciando que vai aguardar algo.

## Fase a verificar
VERIFY
    cat "$PHASES_DIR/$phase_file"
  } > "$prompt_file"

  echo "$prompt_file"
}

# ---------------------------------------------------------------------------
# Limite de uso (item 5) — so olha o FIM do log, com padroes por engine
# ---------------------------------------------------------------------------

# Ecoa o epoch de reset se encontrado, "0" para limite sem horario.
# Retorna 0 quando detecta limite, 1 quando nao ha limite.
detect_usage_limit() {
  local log_file="$1"
  local tail_txt pattern epoch human now

  # A mensagem de limite sai no FIM da execucao. Olhar o log inteiro faz output
  # de teste do projeto ("429", "Too Many Requests") disparar espera de 30min.
  tail_txt=$(tail -n 20 "$log_file" 2>/dev/null || true)

  pattern=$(adapter_usage_pattern)

  grep -qiE "$pattern" <<< "$tail_txt" || return 1

  epoch=$(grep -oiE 'usage limit reached[^0-9]*[0-9]{10,13}' <<< "$tail_txt" \
    | grep -oE '[0-9]{10,13}' | tail -1 || true)

  if [ -z "$epoch" ]; then
    epoch=$(grep -oiE 'reset[a-z ]*[0-9]{10,13}' <<< "$tail_txt" \
      | grep -oE '[0-9]{10,13}' | tail -1 || true)
  fi

  # Horario humano ("resets 11:10am", "resets at 3pm"): resolve para a proxima
  # ocorrencia. Sem isso o run cai no fallback de 30min mesmo sabendo a hora.
  if [ -z "$epoch" ]; then
    human=$(grep -oiE 'resets?[[:space:]]+(at[[:space:]]+)?[0-9]{1,2}(:[0-9]{2})?[[:space:]]*(am|pm)' <<< "$tail_txt" \
      | grep -oiE '[0-9]{1,2}(:[0-9]{2})?[[:space:]]*(am|pm)' | tail -1 || true)
    if [ -n "$human" ]; then
      epoch=$(date -d "$human" +%s 2>/dev/null || true)
      now=$(date +%s)
      if [ -n "$epoch" ] && [ "$epoch" -le "$now" ]; then
        epoch=$(date -d "tomorrow $human" +%s 2>/dev/null || echo "$epoch")
      fi
    fi
  fi
  echo "${epoch:-0}"
  return 0
}

wait_for_reset() {
  local epoch="$1"
  local now wait_secs
  now=$(date +%s)

  LIMIT_WAITS=$((LIMIT_WAITS + 1))
  if [ "$LIMIT_WAITS" -gt "$MAX_LIMIT_WAITS" ]; then
    fail "Limite de uso atingido $LIMIT_WAITS vezes seguidas nesta fase (cap: $MAX_LIMIT_WAITS)."
    fail "Abortando em vez de dormir indefinidamente."
    exit 1
  fi

  if [[ "$epoch" =~ ^[0-9]+$ ]] && [ "$epoch" -gt 0 ]; then
    if [ "${#epoch}" -ge 13 ]; then
      epoch=$((epoch / 1000))
    fi
    wait_secs=$((epoch - now + LIMIT_BUFFER))
    if [ "$wait_secs" -lt "$LIMIT_BUFFER" ]; then
      wait_secs=$LIMIT_BUFFER
    fi
    warn "Limite de uso atingido. Reset previsto para $(ralph_format_epoch "$epoch" '%d/%m %H:%M:%S')."
  else
    wait_secs=$LIMIT_WAIT_DEFAULT
    warn "Limite de uso atingido. Sem horario de reset no output; aguardando fallback."
  fi

  warn "Espera $LIMIT_WAITS/$MAX_LIMIT_WAITS — aguardando $(format_duration "$wait_secs") ate retomar a MESMA fase..."

  META[status]="waiting"
  local remaining=$wait_secs chunk
  while [ "$remaining" -gt 0 ]; do
    chunk=60
    [ "$remaining" -lt 60 ] && chunk=$remaining
    state_meta activity "limite de uso — retomando em $(format_duration "$remaining")"
    sleep "$chunk"
    remaining=$((remaining - chunk))
    [ "$remaining" -gt 0 ] && log "Retomando em $(format_duration "$remaining")..."
  done
  META[status]="running"
  state_meta activity "retomando a fase"

  success "Reset provavelmente concluido. Retomando execucao."
}

# Detecta erro especifico de modelo indisponivel/invalido nas ultimas linhas do log.
detect_model_error() {
  local log_file="$1" tail_txt
  tail_txt=$(tail -n 30 "$log_file" 2>/dev/null || true)
  grep -qiE 'model_not_found|unknown model|invalid model|unsupported model|model is not supported|model[^.\n]*does not exist|model[^.\n]*not found|not authorized for model|access to model' <<< "$tail_txt"
}

# Detecta erro operacional irrecuperavel (autenticacao, flag ou config invalida) para abortar sem queimar ciclos.
detect_fatal_operational_error() {
  local log_file="$1" tail_txt
  tail_txt=$(tail -n 30 "$log_file" 2>/dev/null || true)
  grep -qiE '401 unauthorized|invalid_api_key|not logged in|please log in|authentication failed|missing bearer|approval_policy[^.\n]*no longer supported|failed to load codex config|unexpected argument|unknown option|unrecognized option' <<< "$tail_txt"
}

# ---------------------------------------------------------------------------
# Engine
# ---------------------------------------------------------------------------

ACTIVE_ROUTE=""

apply_active_route() {
  local route="$1" target_engine
  target_engine=$(route_engine "$route")
  ACTIVE_MODEL=$(route_model "$route")
  if [ "$target_engine" != "$ENGINE" ]; then
    ENGINE="$target_engine"
    load_engine_adapter
  fi
  export RALPH_ENGINE="$ENGINE"
  ENGINE_MODEL_ARGS=()
  [ -n "$ACTIVE_MODEL" ] && ENGINE_MODEL_ARGS=(--model "$ACTIVE_MODEL")
}

# run_engine <prompt_file> <log_file> <mode: impl|verify>
# Loop de resiliencia a limite de uso e modelo indisponivel: nao consome ciclo de correcao.
run_engine() {
  local prompt_file="$1" log_file="$2" mode="$3"
  local prev_engine="$ENGINE" prev_model="$ACTIVE_MODEL"

  export RALPH_PHASE_MAX_ATTEMPTS="$MAX_CYCLES"
  if [ "$mode" = "verify" ]; then
    export RALPH_SESSION_TIMEOUT_SECONDS="$VERIFICATION_TIMEOUT"
  else
    export RALPH_SESSION_TIMEOUT_SECONDS="$IMPLEMENTATION_TIMEOUT"
  fi
  if [ -z "${RALPH_ANTIGRAVITY_TIMEOUT:-}" ]; then
    if [ "${RALPH_SESSION_TIMEOUT_SECONDS:-0}" -gt 0 ] 2>/dev/null; then
      ANTIGRAVITY_TIMEOUT="${RALPH_SESSION_TIMEOUT_SECONDS}s"
    else
      ANTIGRAVITY_TIMEOUT="30m"
    fi
  fi

  local active_route
  active_route=$(next_available_route "$mode") || active_route="$ENGINE:"
  ACTIVE_ROUTE="$active_route"
  apply_active_route "$active_route"

  while true; do
    local rc=0 mode_prefix=""
    [ "$mode" = "verify" ] && mode_prefix="verificando · "
    META[engine]="$ENGINE"
    META[model]="${ACTIVE_MODEL:-—}"
    if [ -n "$ACTIVE_MODEL" ]; then
      state_meta activity "${mode_prefix}engine $ENGINE · modelo $ACTIVE_MODEL"
    else
      state_meta activity "${mode_prefix}engine $ENGINE · modelo padrão"
    fi
    adapter_run_engine_once "$prompt_file" "$log_file" "$mode" || rc=$?

    local reset_epoch
    if reset_epoch=$(detect_usage_limit "$log_file"); then
      DISABLED_ROUTES[$active_route]=1
      local previous_route="$active_route" next_route=""
      next_route=$(next_available_route "$mode") || next_route=""
      if [ -n "$next_route" ] && [ "$next_route" != "$previous_route" ]; then
        MODEL_FAILOVERS=$((MODEL_FAILOVERS + 1))
        META[failovers]="$MODEL_FAILOVERS"
        active_route="$next_route"
        ACTIVE_ROUTE="$active_route"
        apply_active_route "$active_route"
        warn "Limite de uso atingido em $previous_route. Continuando a mesma fase com $active_route."
        state_meta activity "failover: $previous_route → $active_route"
        continue
      fi
      wait_for_reset "$reset_epoch"
      DISABLED_ROUTES=()
      active_route=$(next_available_route "$mode") || active_route="$ENGINE:"
      ACTIVE_ROUTE="$active_route"
      apply_active_route "$active_route"
      continue
    fi

    local failed_run=0 saved_cause="$GATE_CAUSE"
    if [ "$rc" -ne 0 ]; then
      failed_run=1
    elif [ "$mode" = "impl" ] && ! adapter_gate0_validate "$log_file"; then
      failed_run=1
    elif [ "$mode" = "verify" ] && [ ! -s "$log_file" ] && [ ! -s "${log_file}.last" ]; then
      failed_run=1
    fi
    GATE_CAUSE="$saved_cause"

    if [ "$failed_run" -eq 1 ] && detect_model_error "$log_file"; then
      DISABLED_ROUTES[$active_route]=1
      local previous_route="$active_route" next_route=""
      next_route=$(next_available_route "$mode") || next_route=""
      if [ -n "$next_route" ] && [ "$next_route" != "$previous_route" ]; then
        MODEL_FAILOVERS=$((MODEL_FAILOVERS + 1))
        META[failovers]="$MODEL_FAILOVERS"
        active_route="$next_route"
        ACTIVE_ROUTE="$active_route"
        apply_active_route "$active_route"
        warn "Modelo indisponivel em $previous_route. Continuando a mesma fase com $active_route."
        state_meta activity "failover: $previous_route → $active_route"
        continue
      fi
      GATE_OPERATIONAL=1
      GATE_CAUSE="Modelo indisponivel ou invalido em $active_route e sem rota alternativa disponivel. Ultimas linhas:"$'\n'"$(tail -n 40 "$log_file")"
      rc=1
    fi

    if [ "$mode" = "verify" ] && [ "$ENGINE" != "$prev_engine" ]; then
      ENGINE="$prev_engine"
      ACTIVE_MODEL="$prev_model"
      load_engine_adapter
      export RALPH_ENGINE="$ENGINE"
      META[engine]="$ENGINE"
      META[model]="${ACTIVE_MODEL:-—}"
      state_flush
    fi

    return "$rc"
  done
}

# ---------------------------------------------------------------------------
# Gates
# ---------------------------------------------------------------------------

# Gate 0 — o engine terminou de verdade?
# Preenche GATE_CAUSE quando vermelho.
GATE_CAUSE=""

gate0_engine_finished() {
  local log_file="$1" rc="$2"
  if ! adapter_gate0_validate "$log_file"; then
    GATE_CAUSE+=$'\n'"Ultimas linhas do output:"$'\n'"$(tail -n 40 "$log_file")"
    return 1
  fi

  if [ "$rc" -ne 0 ]; then
    GATE_CAUSE="O engine saiu com codigo $rc. Ultimas linhas do output:"$'\n'"$(tail -n 40 "$log_file")"
    return 1
  fi

  return 0
}

# Assinatura da arvore: rastreados (status + diff) e nao-rastreados (conteudo).
# `.phases` fica fora do calculo sem alterar .gitignore ou .git/info/exclude.
# Sem mutar o index.
tree_signature() {
  local -a sha_cmd=(sha256sum)
  command -v sha256sum >/dev/null 2>&1 || sha_cmd=(shasum -a 256)
  {
    git status --porcelain --untracked-files=all -- . ':(exclude).phases'
    git diff HEAD -- . ':(exclude).phases'
    git ls-files --others --exclude-standard -z -- . ':(exclude).phases' | xargs -0 -r "${sha_cmd[@]}" 2> /dev/null
  } 2> /dev/null | ralph_sha256 | cut -c1-16
}

# Gate 1 — esta sessao escreveu codigo?
#
# SINAL, nao veredito. Uma fase pode ja estar implementada antes da sessao
# (tasks `[x]`, run anterior commitada, dev implementou a mao). Nesse caso o
# engine correto NAO escreve nada, e reprovar aqui seria um falso negativo:
# so os gates 2 e 3 sabem se o codigo esta completo.
#
# O retorno alimenta a causa do ciclo de correcao ("a sessao nao escreveu
# nada") quando algum gate posterior reprova.
gate1_session_wrote() {
  local sig_before="$1"
  [ "$(tree_signature)" != "$sig_before" ]
}

# Gate 2 — a suite do projeto passa, rodada PELO ralph (fora da sessao do agente)?
gate2_tests_pass() {
  local test_log="$1"

  if [ -z "$TEST_CMD" ]; then
    return 0
  fi

  log "Gate 2 — rodando a suite do projeto: $TEST_CMD"
  local rc=0
  # < /dev/null: sail test (docker compose exec) anexa stdin e consumiria o
  # stream de quem chamou, alem de poder travar esperando input.
  bash -c "$TEST_CMD" < /dev/null > "$test_log" 2>&1 || rc=$?

  if [ "$rc" -ne 0 ]; then
    GATE_CAUSE="O comando de teste do projeto ('$TEST_CMD') falhou com codigo $rc. Saida:"$'\n'"$(tail -n 200 "$test_log")"
    return 1
  fi

  success "Gate 2 — suite verde"
  return 0
}

# Gate 3 — sessao verificadora independente, read-only, task a task.
# O gate final: roda em toda fase por default (always). Modo auto economiza,
# rodando so quando o veredito do gate 2 nao basta:
#   - a sessao nao escreveu nada (claim "ja implementada" — so a verificacao
#     independente confirma isso sem confiar na palavra do engine)
#   - ciclo de correcao (a fase ja reprovou uma vez)
#   - gate 2 desabilitado (sem suite, o verificador e o unico gate)
# GATE3_RAN diz ao caminho "ja implementada" quais gates de fato validaram HEAD.
GATE3_RAN=0
GATE3_INCOMPLETE=0

gate3_independent_verify() {
  GATE_OPERATIONAL=0
  GATE3_INCOMPLETE=0
  local phase_file="$1" cycle="$2" session_wrote="$3"
  local verify_log="$LOG_DIR/${phase_file%.md}.verify-${cycle}.log"

  GATE3_RAN=0

  case "$VERIFY_MODE" in
    off)
      log "Gate 3 pulado (--no-verify)"
      return 0
      ;;
    auto)
      if [ "$cycle" -eq 1 ] && [ "$session_wrote" -eq 1 ] && [ -n "$TEST_CMD" ]; then
        log "Gate 3 pulado: a sessao escreveu codigo e a suite passou (RALPH_VERIFY=always para rodar sempre)"
        return 0
      fi
      ;;
  esac

  local expected
  expected=$(grep -cE '^[[:space:]]*- \[[ x]\]' "$PHASES_DIR/$phase_file" || true)

  if [ "$expected" -eq 0 ]; then
    warn "Gate 3 pulado: a fase nao declara nenhuma task '- [ ]'"
    return 0
  fi

  GATE3_RAN=1
  local verify_hint=""
  if [ "${#VERIFY_ROUTES[@]}" -gt 0 ]; then
    local v_route v_eng v_mod
    v_route=$(next_available_route verify 2>/dev/null || printf '%s' "${VERIFY_ROUTES[0]}")
    v_eng=$(route_engine "$v_route")
    v_mod=$(route_model "$v_route")
    if [ "$v_eng" = "$ENGINE" ]; then verify_hint="$v_mod"; else verify_hint="$v_route"; fi
  elif [ -n "$VERIFY_MODEL" ]; then
    verify_hint="$VERIFY_MODEL"
  fi
  log "Gate 3 — sessao verificadora independente ($expected tasks${verify_hint:+, modelo: $verify_hint})"

  local prompt_file
  prompt_file=$(build_verify_prompt "$phase_file" "$cycle")
  local verify_rc=0
  run_engine "$prompt_file" "$verify_log" verify || verify_rc=$?
  if [ "$verify_rc" -ne 0 ]; then
    [ -n "$GATE_CAUSE" ] || GATE_CAUSE="O verificador terminou com codigo $verify_rc; nao ha evidência para corrigir codigo. Ultimas linhas:"$'\n'"$(tail -n 40 "$verify_log")"
    GATE_OPERATIONAL=1
    return 1
  fi

  if [ ! -s "$verify_log" ] && [ ! -s "${verify_log}.last" ]; then
    GATE_CAUSE="O verificador independente terminou sem emitir nenhuma saida; nao ha evidencia para corrigir codigo."
    GATE_OPERATIONAL=1
    return 1
  fi

  if ! parse_verify_verdicts "$verify_log" "$expected"; then
    # Se o verificador respondeu sem nenhuma linha TASK <n>:, repete apenas a
    # verificacao read-only uma vez em vez de abrir ciclo de reimplementacao.
    if [ "$VERIFY_VERDICTS_SEEN" -eq 0 ]; then
      warn "Gate 3 — verificador nao emitiu linhas TASK <n>:; repetindo apenas a verificacao (read-only)"
      local retry_prompt="$PROMPT_DIR/${phase_file%.md}.verify-${cycle}-retry.txt"
      {
        cat "$prompt_file"
        printf '\n\nATENCAO CRITICA: sua resposta anterior nao continha nenhuma linha no formato obrigatorio. Emita APENAS as %s linhas exatas:\nTASK 1: DONE|INCOMPLETE — <motivo>\n...\nTASK %s: DONE|INCOMPLETE — <motivo>\n' "$expected" "$expected"
      } > "$retry_prompt"
      verify_rc=0
      run_engine "$retry_prompt" "$verify_log" verify || verify_rc=$?
      if [ "$verify_rc" -ne 0 ] || { [ ! -s "$verify_log" ] && [ ! -s "${verify_log}.last" ]; }; then
        GATE_CAUSE="O verificador falhou na tentativa de repeticao (codigo $verify_rc). Ultimas linhas:"$'\n'"$(tail -n 40 "$verify_log")"
        GATE_OPERATIONAL=1
        return 1
      fi
      if ! parse_verify_verdicts "$verify_log" "$expected"; then
        GATE_CAUSE="O verificador independente nao emitiu vereditos validos apos repeticao: $VERIFY_VERDICTS_REASON. Ultimas linhas do verificador:"$'\n'"$(tail -n 40 "$verify_log")"
        [ "$VERIFY_VERDICTS_SEEN" -eq 0 ] && GATE_OPERATIONAL=1
        return 1
      fi
    else
      GATE_CAUSE="O verificador independente publicou vereditos invalidos: $VERIFY_VERDICTS_REASON. Ultimas linhas do verificador:"$'\n'"$(tail -n 40 "$verify_log")"
      return 1
    fi
  fi

  local task_lines parsed
  task_lines=$(normalized_verify_verdicts "$expected")
  parsed="$expected"

  local incomplete
  incomplete=$(printf '%s\n' "$task_lines" | grep -E '^TASK [0-9]+: INCOMPLETE' || true)

  local blocked
  blocked=$(printf '%s\n' "$task_lines" | grep -E '^TASK [0-9]+: BLOCKED' || true)
  if [ -n "$blocked" ]; then
    GATE_CAUSE="O verificador foi bloqueado e nao existe base para corrigir codigo:"$'\n'"$blocked"
    GATE_OPERATIONAL=1
    return 1
  fi

  if [ -n "$incomplete" ]; then
    GATE3_INCOMPLETE=1
    GATE_CAUSE="O verificador independente encontrou tasks incompletas:"$'\n'"$incomplete"
    return 1
  fi

  success "Gate 3 — $parsed/$expected tasks confirmadas no codigo"
  return 0
}

# ---------------------------------------------------------------------------
# Execucao de fase
# ---------------------------------------------------------------------------

# run_phase <phase_file> <phase_num> <phase_title> <seq> <total>
run_phase() {
  local phase_file="$1" phase_num="$2" phase_title="$3" seq="$4" total="$5"
  local phase_start
  phase_start=$(date +%s)

  export RALPH_PHASE_TITLE="$phase_title"
  export RALPH_PHASE_NUM="$phase_num"
  export RALPH_PHASE_TOTAL="$total"
  CURRENT_PHASE_FILE="$phase_file"

  LIMIT_WAITS=0
  GATE_CAUSE=""

  local last_failed_verify_sig=""
  local last_failed_verify_cause=""
  local consecutive_no_write=0
  local -A phase_stalled_routes=()

  # Restaura rotas desabilitadas apenas por stall local desta fase.
  restore_stalled_routes() {
    [ "${#phase_stalled_routes[@]}" -gt 0 ] || return 0
    local r
    for r in "${!phase_stalled_routes[@]}"; do
      unset "DISABLED_ROUTES[$r]"
    done
  }

  echo ""
  log "[$seq/$total] Phase $phase_num: $phase_title"

  local cycle=1
  while [ "$cycle" -le "$MAX_CYCLES" ]; do
    export RALPH_PHASE_ATTEMPT="$cycle"
    [ "$cycle" -gt 1 ] && warn "Ciclo de correcao $cycle/$MAX_CYCLES..."

    state_phase_begin "$phase_num" "$cycle"

    local prompt_file log_file rc=0 sig_before sig_after
    log_file="$LOG_DIR/${phase_file%.md}.cycle-${cycle}.log"

    if [ "$cycle" -eq 1 ]; then
      prompt_file=$(build_impl_prompt "$phase_file" "$cycle")
    else
      prompt_file=$(build_fix_prompt "$phase_file" "$cycle" "$LAST_GATE" "$GATE_CAUSE")
    fi

    GATE_OPERATIONAL=0
    GATE_CAUSE=""
    sig_before=$(tree_signature)
    run_engine "$prompt_file" "$log_file" impl || rc=$?

    state_absorb_live "$phase_num"
    state_meta activity "avaliando os gates"

    # Gate 1 e sinal, nao veredito: uma fase ja implementada faz o engine
    # (corretamente) nao escrever nada. Quem decide sao os gates 2 e 3.
    # O sinal tambem alimenta o modo auto do gate 3 e evita re-rodar o
    # verificador sobre uma arvore identica a que acabou de reprovar.
    local no_change_note="" session_wrote=1
    sig_after=$(tree_signature)
    if [ "$sig_after" = "$sig_before" ]; then
      session_wrote=0
      no_change_note="A sessao anterior terminou sem alterar nenhum arquivo. "
      warn "Gate 1 — a sessao nao escreveu nada; validando o codigo existente"
    fi

    # O painel espelha cada gate na hora em que ele roda. A ordem e a mesma da
    # avaliacao: quem reprova para a cadeia e vira ciclo de correcao.
    local verify_log="$LOG_DIR/${phase_file%.md}.verify-${cycle}.log"
    local gate_verdict="green"

    if [ "$GATE_OPERATIONAL" -eq 1 ]; then
      state_gate "$phase_num" 0 fail
      LAST_GATE="gate 0 — erro operacional do engine"
      [ -n "$GATE_CAUSE" ] || GATE_CAUSE="Erro operacional do engine (codigo $rc). Ultimas linhas do output:"$'\n'"$(tail -n 40 "$log_file")"
      fail "Gate 0 vermelho (erro operacional)"
      gate_verdict="red"
    elif ! gate0_engine_finished "$log_file" "$rc"; then
      state_gate "$phase_num" 0 fail
      LAST_GATE="gate 0 — engine nao concluiu"
      if detect_fatal_operational_error "$log_file"; then
        GATE_OPERATIONAL=1
      fi
      fail "Gate 0 vermelho"
      gate_verdict="red"
    else
      state_gate "$phase_num" 0 pass
      if [ "$session_wrote" -eq 1 ]; then
        state_gate "$phase_num" 1 pass
        consecutive_no_write=0
      else
        state_gate "$phase_num" 1 skip
      fi

      if [ "$session_wrote" -eq 0 ] && [ -n "$last_failed_verify_sig" ] && [ "$sig_after" = "$last_failed_verify_sig" ]; then
        state_gate "$phase_num" 2 skip
        state_gate "$phase_num" 3 fail
        LAST_GATE="gate 3 — verificacao independente"
        GATE_CAUSE="${no_change_note}Codigo inalterado desde a reprovacao anterior no Gate 3 (verificador pulado para evitar queima de tokens):"$'\n'"$last_failed_verify_cause"
        fail "Gate 3 vermelho — nenhuma alteracao desde a reprovacao anterior (verificador pulado)"
        gate_verdict="red"
      else
        if [ -n "$TEST_CMD" ]; then state_gate "$phase_num" 2 run; else state_gate "$phase_num" 2 skip; fi

        if ! gate2_tests_pass "$LOG_DIR/${phase_file%.md}.test-${cycle}.log"; then
          state_gate "$phase_num" 2 fail
          LAST_GATE="gate 2 — suite de testes do projeto"
          GATE_CAUSE="${no_change_note}${GATE_CAUSE}"
          fail "Gate 2 vermelho — testes do projeto falharam"
          gate_verdict="red"
        else
          [ -n "$TEST_CMD" ] && state_gate "$phase_num" 2 pass
          state_gate "$phase_num" 3 run
          state_meta activity "verificador independente lendo o codigo"

          if ! gate3_independent_verify "$phase_file" "$cycle" "$session_wrote"; then
            state_tasks_from_verify "$phase_num" "$verify_log"
            state_gate "$phase_num" 3 fail
            LAST_GATE="gate 3 — verificacao independente"
            if [ "$GATE3_INCOMPLETE" -eq 1 ]; then
              last_failed_verify_sig="$sig_after"
              last_failed_verify_cause="$GATE_CAUSE"
            fi
            GATE_CAUSE="${no_change_note}${GATE_CAUSE}"
            fail "Gate 3 vermelho — implementacao incompleta"
            gate_verdict="red"
          else
            state_tasks_from_verify "$phase_num" "$verify_log"
            if [ "$GATE3_RAN" -eq 1 ]; then state_gate "$phase_num" 3 pass
            else state_gate "$phase_num" 3 skip; fi
          fi
        fi
      fi
    fi

    if [ "$gate_verdict" = "red" ]; then
      if [ "$GATE_OPERATIONAL" -eq 0 ] && [ "$session_wrote" -eq 0 ]; then
        consecutive_no_write=$((consecutive_no_write + 1))
        if [ "$consecutive_no_write" -ge 2 ] && [ "$cycle" -lt "$MAX_CYCLES" ]; then
          if [ -n "$ACTIVE_ROUTE" ] && [ -z "${DISABLED_ROUTES[$ACTIVE_ROUTE]:-}" ]; then
            DISABLED_ROUTES[$ACTIVE_ROUTE]=1
            phase_stalled_routes[$ACTIVE_ROUTE]=1
          fi
          local alt_route=""
          alt_route=$(next_available_route impl) || alt_route=""
          if [ -n "$alt_route" ]; then
            MODEL_FAILOVERS=$((MODEL_FAILOVERS + 1))
            META[failovers]="$MODEL_FAILOVERS"
            consecutive_no_write=0
            warn "Rota $ACTIVE_ROUTE concluiu 2 ciclos seguidos sem alterar arquivos. Alternando para $alt_route no proximo ciclo."
          else
            GATE_OPERATIONAL=1
            GATE_CAUSE="Circuito aberto: o engine concluiu $consecutive_no_write ciclos seguidos sem alterar nenhum arquivo (abortando antes de queimar o ciclo $((cycle + 1))/$MAX_CYCLES). Ultima causa:"$'\n'"$GATE_CAUSE"
          fi
        fi
      fi
      state_meta last_error "$(format_last_error "$GATE_CAUSE")"
    else
      local phase_duration=$(($(date +%s) - phase_start))

      restore_stalled_routes
      success "Phase $phase_num: $phase_title — COMPLETA ($(format_duration "$phase_duration"))"
      log "Alteracoes preservadas para revisao e commit manual."
      mark_phase_done "$phase_file"
      state_phase_end "$phase_num" done
      return 0
    fi

    if [ "$GATE_OPERATIONAL" -eq 1 ]; then
      local blocked_duration=$(($(date +%s) - phase_start))
      restore_stalled_routes
      state_phase_end "$phase_num" failed
      fail "Phase $phase_num: $phase_title — BLOQUEADA ($(format_duration "$blocked_duration"))"
      printf '%s\n' "$GATE_CAUSE" | head -n 20 | sed 's/^/    /'
      return 1
    fi

    cycle=$((cycle + 1))
  done

  local phase_duration=$(($(date +%s) - phase_start))
  restore_stalled_routes
  state_phase_end "$phase_num" failed
  fail "Phase $phase_num: $phase_title — FALHOU apos $MAX_CYCLES ciclos ($(format_duration "$phase_duration"))"
  fail "Ultima causa ($LAST_GATE):"
  printf '%s\n' "$GATE_CAUSE" | head -n 20 | sed 's/^/    /'
  fail "Logs em: $LOG_DIR/${phase_file%.md}.*"

  warn "As alteracoes desta fase permanecem na arvore para revisao manual."
  return 1
}

# ---------------------------------------------------------------------------
# Dashboard embutido (--dashboard)
# ---------------------------------------------------------------------------
#
# O painel e o ralph-watch.sh, o mesmo que roda em outro terminal — aqui ele so
# e iniciado em background e mandado desenhar sobre a tela alternativa. Manter
# um unico renderer evita duas implementacoes do mesmo layout divergindo.
#
# O ralph.sh continua funcionando sozinho: sem o ralph-watch.sh ao lado, o
# --dashboard degrada para o modo de log com um aviso.

DASH_PID=""

start_dashboard() {
  $DASHBOARD || return 0

  local watch
  watch="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ralph-watch.sh"

  if [ ! -f "$watch" ]; then
    warn "--dashboard pedido, mas $watch nao existe. Seguindo com o log normal."
    warn "O estado continua publicado em $RUN_STATE — da para acompanhar de outro terminal."
    DASHBOARD=false
    return 0
  fi

  mkdir -p "$LOG_DIR"
  : > "$RALPH_LOG"
  LOG_SINK="$RALPH_LOG"

  tput smcup 2>/dev/null || true
  bash "$watch" --embedded . &
  DASH_PID=$!
}

stop_dashboard() {
  [ -n "$DASH_PID" ] || return 0
  kill "$DASH_PID" 2>/dev/null || true
  wait "$DASH_PID" 2>/dev/null || true
  DASH_PID=""
  tput rmcup 2>/dev/null || true
  tput cnorm 2>/dev/null || true
  LOG_SINK=""
}

# Sem isto, um Ctrl-C no meio de um run deixa o terminal na tela alternativa e
# sem cursor.
on_exit() {
  local code=$?
  if [ -n "${META[status]:-}" ] && { [ "${META[status]}" = "running" ] || [ "${META[status]}" = "waiting" ]; }; then
    META[status]="failed"
    META[ended]="$(date +%s)"
    state_flush
  fi
  stop_dashboard
  release_run_lock
  exit "$code"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

LAST_GATE=""

main() {
  preflight_checks
  load_engine_adapter
  prepare_run_layout
  # A partir daqui o lock pertence a este processo. Registra o cleanup antes
  # de qualquer operacao que ainda possa falhar para nao deixar um lock orfao.
  trap on_exit EXIT INT TERM
  split_phases
  apply_from_override
  state_init
  start_dashboard

  local total_phases
  total_phases=$(manifest_entries | wc -l)

  if [ "$total_phases" -eq 0 ]; then
    fail "Nenhuma fase extraida de $INPUT_FILE."
    exit 1
  fi

  if [ "$FROM_PHASE" -gt "$total_phases" ]; then
    fail "--from $FROM_PHASE excede o total de fases ($total_phases)."
    exit 1
  fi

  local file num title selected_count=0
  while IFS='|' read -r file num title; do
    is_phase_selected "$num" && selected_count=$((selected_count + 1))
  done < <(manifest_entries)

  if [ -n "$SELECTED_PHASES" ] && [ "$selected_count" -eq 0 ]; then
    fail "Nenhuma fase de $INPUT_FILE corresponde a --phases $SELECTED_PHASES."
    exit 1
  fi

  echo ""
  log "$total_phases fases no documento (engine inicial: $ENGINE, max-cycles: $MAX_CYCLES)"
  [ -n "$SELECTED_PHASES" ] && log "Fases selecionadas: $SELECTED_PHASES"
  [ "${#IMPLEMENTATION_ROUTES[@]}" -gt 1 ] && log "Fila de prioridade: ${IMPLEMENTATION_ROUTES[*]}"
  [ "$FROM_PHASE" -gt 1 ] && log "Iniciando a partir da fase $FROM_PHASE"
  echo ""

  while IFS='|' read -r file num title; do
    if [ "$num" -lt "$FROM_PHASE" ]; then
      echo -e "  ${BLUE}[$num] $title (pulada por --from)${NC}"
    elif ! is_phase_selected "$num"; then
      echo -e "  ${BLUE}[$num] $title (nao selecionada)${NC}"
    elif is_phase_done "$file"; then
      echo -e "  ${GREEN}[$num] $title (ja completada)${NC}"
    else
      echo -e "  ${YELLOW}[$num] $title${NC}"
    fi
  done < <(manifest_entries)

  local start_time
  start_time=$(date +%s)
  echo ""
  log "Inicio: $(date '+%d/%m/%Y %H:%M:%S')"

  local seq=0
  local failed_phases=() skipped_phases=() completed_phases=()

  # fd 3, nunca stdin: comandos do corpo (claude -p, sail test / docker compose
  # exec) leem stdin quando nao e TTY e engoliriam o resto do manifest — o run
  # pararia apos a primeira fase.
  while IFS='|' read -r -u 3 file num title; do
    seq=$((seq + 1))

    if [ "$num" -lt "$FROM_PHASE" ]; then
      log "Pulando Phase $num: $title (antes de --from $FROM_PHASE)"
      skipped_phases+=("$title")
      continue
    fi

    if ! is_phase_selected "$num"; then
      log "Pulando Phase $num: $title (nao selecionada)"
      skipped_phases+=("$title")
      continue
    fi

    if is_phase_done "$file"; then
      log "Pulando Phase $num: $title (ja completada)"
      skipped_phases+=("$title")
      continue
    fi

    if run_phase "$file" "$num" "$title" "$seq" "$total_phases"; then
      completed_phases+=("$title")
    else
      failed_phases+=("$title")
      if $KEEP_GOING; then
        warn "--keep-going: seguindo para a proxima fase"
      else
        warn "Parando na primeira fase que falhou (use --keep-going para continuar)"
        break
      fi
    fi
  done 3< <(manifest_entries)

  local end_time total_duration
  end_time=$(date +%s)
  total_duration=$((end_time - start_time))

  META[ended]="$end_time"
  META[activity]=""
  META[gate]=""
  if [ ${#failed_phases[@]} -eq 0 ]; then META[status]="finished"; else META[status]="failed"; fi
  # O live.tsv e da sessao, nao do run: mante-lo faria o painel exibir para
  # sempre a ultima acao de uma sessao que ja terminou.
  : > "$LIVE_STATE"
  state_flush

  # O painel some com a tela alternativa: o relatorio final tem que sair depois,
  # no terminal de verdade, senao o run termina sem deixar rastro na rolagem.
  stop_dashboard

  echo ""
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  log "RELATORIO FINAL (engine: $ENGINE)"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

  local phase
  if [ ${#completed_phases[@]} -gt 0 ]; then
    echo ""
    success "Completadas (${#completed_phases[@]}):"
    for phase in "${completed_phases[@]}"; do printf '    %b%s%b\n' "$GREEN" "$phase" "$NC"; done
  fi

  if [ ${#skipped_phases[@]} -gt 0 ]; then
    echo ""
    log "Puladas (${#skipped_phases[@]}):"
    for phase in "${skipped_phases[@]}"; do printf '    %s\n' "$phase"; done
  fi

  if [ ${#failed_phases[@]} -gt 0 ]; then
    echo ""
    fail "Falharam (${#failed_phases[@]}):"
    for phase in "${failed_phases[@]}"; do printf '    %b%s%b\n' "$RED" "$phase" "$NC"; done
    echo ""
    fail "Verifique os logs em $LOG_DIR/"
  fi

  echo ""
  log "Inicio: $(ralph_format_epoch "$start_time" '%d/%m/%Y %H:%M:%S')"
  log "Fim:    $(ralph_format_epoch "$end_time" '%d/%m/%Y %H:%M:%S')"
  log "Duracao total: $(format_duration "$total_duration")"
  echo ""

  [ ${#failed_phases[@]} -eq 0 ] || exit 1
}

# RALPH_LIB_ONLY=1 carrega as funcoes sem executar o run — a suite usa isso
# para testar unidades (ex: stream_watch) sem subir um repo fixture inteiro.
[ "${RALPH_LIB_ONLY:-0}" = "1" ] || main
