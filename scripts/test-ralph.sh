#!/usr/bin/env bash
#
# test-ralph.sh — suite red/green do scripts/ralph.sh com engine mock.
#
# Nenhuma chamada de rede, nenhum token gasto: binarios fake `claude`, `codex`,
# `opencode` e `agy` entram no PATH e o comportamento e escolhido por
# MOCK_SCENARIO.
#
# Uso: scripts/test-ralph.sh [nome-do-caso]   (exit 0 = tudo verde)

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# RALPH_BIN permite apontar para uma copia patchada (prova red dos testes).
RALPH="${RALPH_BIN:-$ROOT/scripts/ralph.sh}"
ONLY="${1:-}"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
CURRENT=""

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

ok()   { PASS=$((PASS + 1)); echo -e "  ${GREEN}ok${NC}   $1"; }
bad()  { FAIL=$((FAIL + 1)); echo -e "  ${RED}FAIL${NC} $1"; }

assert_eq() {
  local expected="$1" actual="$2" msg="$3"
  if [ "$expected" = "$actual" ]; then ok "$msg"; else bad "$msg (esperado '$expected', veio '$actual')"; fi
}

assert_contains() {
  local haystack_file="$1" needle="$2" msg="$3"
  if grep -qF -- "$needle" "$haystack_file"; then ok "$msg"; else bad "$msg (nao achou '$needle')"; fi
}

assert_not_contains() {
  local haystack_file="$1" needle="$2" msg="$3"
  if grep -qF -- "$needle" "$haystack_file"; then bad "$msg (achou '$needle')"; else ok "$msg"; fi
}

# ---------------------------------------------------------------------------
# Mock engine — dispatch por basename, para os quatro adapters
# ---------------------------------------------------------------------------

make_mocks() {
  local bin="$1"
  mkdir -p "$bin"

  cat > "$bin/mock-engine" <<'MOCK'
#!/usr/bin/env bash
set -uo pipefail

name=$(basename "$0")
state="${MOCK_STATE:?}"
scenario="${MOCK_SCENARIO:-ok}"
prompt=""
verify=0

bump() {
  local f="$state/$1" n=0
  [ -f "$f" ] && n=$(cat "$f")
  n=$((n + 1))
  echo "$n" > "$f"
  echo "$n"
}

model=""
outfmt=""

if [ "$name" = "claude" ]; then
  # claude -p real le stdin quando nao e TTY: se o ralph nao redirecionar
  # < /dev/null, o mock engole o stream de quem chamou (ex: manifest do loop).
  [ -t 0 ] || cat > /dev/null
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -p) prompt="$2"; shift 2 ;;
      --allowedTools) verify=1; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      --output-format) outfmt="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
elif [ "$name" = "opencode" ]; then
  while [[ $# -gt 0 ]]; do
    case "$1" in
      run) shift ;;
      --auto) echo "--auto" >> "$state/opencode_impl_args"; shift ;;
      --format) outfmt="$2"; echo "--format $2" >> "$state/opencode_args"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  prompt=$(cat)
elif [ "$name" = "agy" ]; then
  agy_mode=""
  agy_sandbox=0
  agy_dangerous=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -p) prompt="$2"; shift 2 ;;
      --mode) agy_mode="$2"; shift 2 ;;
      --sandbox) agy_sandbox=1; shift ;;
      --dangerously-skip-permissions) agy_dangerous=1; shift ;;
      --output-format) outfmt="$2"; shift 2 ;;
      --print-timeout) echo "$2" > "$state/agy_timeout"; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [ "$agy_mode" = "plan" ] && verify=1
  if [ "$verify" -eq 1 ]; then
    printf '%s\n' "$agy_mode" > "$state/agy_verify_mode"
    printf '%s\n' "$agy_sandbox" > "$state/agy_verify_sandbox"
    printf '%s\n' "$agy_dangerous" > "$state/agy_verify_dangerous"
  else
    printf '%s\n' "$agy_mode" > "$state/agy_impl_mode"
    printf '%s\n' "$agy_dangerous" > "$state/agy_impl_dangerous"
  fi
else
  codex_last_msg=""
  codex_args_raw="$*"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --sandbox) [ "$2" = "read-only" ] && verify=1; shift 2 ;;
      --model) model="$2"; shift 2 ;;
      --json) outfmt="json"; shift ;;
      --output-last-message|-o) codex_last_msg="$2"; shift 2 ;;
      -c) shift 2 ;;
      *) shift ;;
    esac
  done
  prompt=$(cat)
  if [ "$verify" -eq 1 ]; then
    printf '%s\n' "$codex_args_raw" > "$state/codex_verify_args"
  else
    printf '%s\n' "$codex_args_raw" > "$state/codex_impl_args"
  fi
fi

grep -q '^RALPH_VERIFY' <<< "$prompt" && verify=1

if [ "$name" = "opencode" ] && [ "$verify" -eq 1 ]; then
  printf '%s\n' "${OPENCODE_CONFIG_CONTENT:-}" > "$state/opencode_verify_permission"
fi

# Grava o modelo pedido para a sessao verificadora (assert do teste de modelo).
if [ "$verify" -eq 1 ]; then
  echo "$name:${model:-default}" >> "$state/verify_model_history"
fi
if [ "$verify" -eq 1 ] && [ -n "$model" ]; then
  echo "$model" > "$state/verify_model"
fi
if [ "$name" = "agy" ] && [ "$verify" -eq 0 ] && [ -n "$model" ]; then
  echo "$model" > "$state/agy_impl_model"
  echo "$model" >> "$state/agy_impl_model_history"
fi
if [ "$verify" -eq 0 ]; then
  echo "$name:${model:-default}" >> "$state/engine_model_history"
fi
if [ "$verify" -eq 0 ] && [ -n "$model" ]; then
  echo "$model" > "$state/implementation_model"
fi

# --- verificador independente ------------------------------------------------
# Verifica o CODIGO REAL, como o verificador de verdade: sem arquivo de
# implementacao no repo, a fase esta incompleta.
if [ "$verify" -eq 1 ]; then
  n=$(bump verify_calls)
  tasks=$(grep -cE '^[[:space:]]*- \[[ x]\]' <<< "$prompt")

  implemented=0
  compgen -G "src/impl-*.txt" > /dev/null 2>&1 && implemented=1

  if [ "$implemented" -eq 0 ]; then
    for i in $(seq 1 "$tasks"); do echo "TASK $i: INCOMPLETE — nenhum codigo encontrado"; done
    exit 0
  fi

  if [ "$scenario" = "verify-incomplete-once" ] && [ "$n" -eq 1 ]; then
    echo "TASK 1: INCOMPLETE — o arquivo nao foi criado"
    for i in $(seq 2 "$tasks"); do echo "TASK $i: DONE"; done
  elif [ "$scenario" = "verify-markdown" ]; then
    for i in $(seq 1 "$tasks"); do
      if [ "$i" -eq 1 ]; then echo "- **TASK $i:** DONE"
      else echo "\`TASK $i: DONE\`"; fi
    done
  elif [ "$scenario" = "verify-prose-once" ] && [ "$n" -eq 1 ]; then
    echo "Verifiquei tudo e o codigo esta completo e coerente."
  elif [ "$scenario" = "verify-prose-always" ]; then
    echo "Verifiquei tudo, sem linhas de veredito."
  elif [ "$scenario" = "verify-last-clean" ] && [ -n "${codex_last_msg:-}" ]; then
    echo "grep output: TASK 1: INCOMPLETE — ruido de grep"
    : > "$codex_last_msg"
    for i in $(seq 1 "$tasks"); do echo "TASK $i: DONE" >> "$codex_last_msg"; done
  elif [ "$scenario" = "verify-duplicate" ]; then
    for i in $(seq 1 "$tasks"); do echo "TASK $i: DONE"; done
    for i in $(seq 1 "$tasks"); do echo "TASK $i: DONE"; done
  elif [ "$scenario" = "verify-conflict" ]; then
    echo "TASK 1: DONE"
    echo "TASK 1: INCOMPLETE — veredito contraditorio"
    for i in $(seq 2 "$tasks"); do echo "TASK $i: DONE"; done
  elif [ "$scenario" = "verify-missing" ]; then
    echo "TASK 1: DONE"
  elif [ "$scenario" = "verify-out-of-range" ]; then
    for i in $(seq 1 "$tasks"); do echo "TASK $i: DONE"; done
    echo "TASK $((tasks + 1)): DONE"
  elif [ "$scenario" = "verify-blocked" ]; then
    echo "TASK 1: BLOCKED — o ambiente de verificacao recusou acesso ao entregavel"
    for i in $(seq 2 "$tasks"); do echo "TASK $i: DONE"; done
  else
    for i in $(seq 1 "$tasks"); do echo "TASK $i: DONE"; done
  fi
  exit 0
fi

# --- sessao de implementacao -------------------------------------------------
n=$(bump impl_calls)

emit_claude_ok()    { echo '{"type":"result","subtype":"success","is_error":false,"result":"implementado","usage":{"input_tokens":800,"output_tokens":200}}'; }
emit_claude_limit() { echo "{\"type\":\"result\",\"subtype\":\"error\",\"is_error\":true,\"result\":\"Claude AI usage limit reached|$1\"}"; }
emit_opencode_ok()  { echo '{"type":"text","part":{"type":"text","text":"RALPH-TASK 1 START\\nRALPH-TASK 1 DONE"}}'; echo '{"type":"step_finish","part":{"type":"step-finish"}}'; }
emit_agy_ok()       { echo '{"event":"step_update","step_type":"tool","tool_name":"write","text_delta":"RALPH-TASK 1 START\\nRALPH-TASK 1 DONE"}'; echo '{"event":"result","result":{"status":"SUCCESS"}}'; }
emit_codex_ok() {
  echo '{"type":"thread.started","thread_id":"mock-thread"}'
  echo '{"type":"turn.started"}'
  echo '{"type":"item.completed","item":{"id":"item_1","type":"file_change","changes":[{"path":"src/impl-1.txt","kind":"add"}],"status":"completed"}}'
  echo '{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"RALPH-TASK 1 START\nRALPH-TASK 1 DONE"}}'
  echo '{"type":"turn.completed","usage":{"input_tokens":1200,"cached_input_tokens":400,"output_tokens":300}}'
}

# Reproduz o stream-json real do claude para a lista de tarefas do agente:
# TaskCreate (sem id) -> tool_result com o id -> TaskUpdate por transicao.
# E disso que o ralph tira o progresso por task em tempo real.
emit_stream_tasks() {
  local total="$1" complete_up_to="$2" i
  echo '{"type":"system","subtype":"init","session_id":"mock"}'
  for i in $(seq 1 "$total"); do
    echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"TaskCreate\",\"input\":{\"subject\":\"task $i\"}}]}}"
    echo "{\"type\":\"user\",\"tool_use_result\":{\"task\":{\"id\":\"$i\",\"subject\":\"task $i\"}}}"
  done
  for i in $(seq 1 "$total"); do
    echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"TaskUpdate\",\"input\":{\"taskId\":\"$i\",\"status\":\"in_progress\"}}]}}"
    echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Bash\",\"input\":{\"command\":\"run\",\"description\":\"rodando os testes da task $i\"}}]}}"
    if [ "$i" -le "$complete_up_to" ]; then
      echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"TaskUpdate\",\"input\":{\"taskId\":\"$i\",\"status\":\"completed\"}}]}}"
    fi
  done
}

case "$scenario" in
  limit-epoch)
    if [ "$n" -eq 1 ]; then
      emit_claude_limit "$(date +%s)"
      exit 1
    fi
    ;;
  limit-generic)
    if [ "$n" -eq 1 ]; then
      echo "Rate limit reached. Try again later."
      exit 1
    fi
    ;;
  codex-hit-usage-limit)
    if [ "$n" -eq 1 ]; then
      echo "You've hit your usage limit. Try again later."
      exit 1
    fi
    ;;
  model-not-found-once)
    if [ "$n" -eq 1 ]; then
      echo '{"type":"turn.failed","error":{"message":"model_not_found: modelo invalido"}}'
      exit 1
    fi
    ;;
  fatal-auth-error)
    echo "ERROR: 401 Unauthorized: invalid_api_key"
    exit 1
    ;;
esac

# stall-after-red: escreve no 1o ciclo (teste vermelho), depois trava sem
# escrever nada. already-done: o codigo ja existe em HEAD, o engine nao escreve.
write=1
[ "$scenario" = "empty-diff" ] && write=0
[ "$scenario" = "already-done" ] && write=0
[ "$scenario" = "stall-after-red" ] && [ "$n" -gt 1 ] && write=0
[ "$scenario" = "codex-stalls-claude-works" ] && [ "$name" = "codex" ] && write=0

if [ "$write" -eq 1 ]; then
  mkdir -p src
  echo "impl $n" > "src/impl-$n.txt"
fi

if [ "$scenario" = "false-429" ]; then
  # 429 no MEIO do log: e output de teste do projeto, nao limite de uso.
  echo "FAIL tests/HttpClientTest: expected 429 Too Many Requests, got 200"
  for i in $(seq 1 25); do echo "linha de ruido $i"; done
  if [ "$name" = "codex" ] && [ "$outfmt" = "json" ]; then
    emit_codex_ok
  else
    echo "Suite corrigida. Done."
  fi
  exit 0
fi

if [ "$name" = "claude" ]; then
  if [ "$outfmt" = "stream-json" ]; then
    n_tasks=$(grep -cE '^[[:space:]]*- \[[ x]\]' <<< "$prompt")
    if [ "$scenario" = "tool-error" ]; then
      # Uma ferramenta falhou no meio da sessao (grep sem match, teste
      # vermelho, arquivo inexistente): o tool_result vem com is_error=true.
      # E trabalho normal do agente — o engine terminou bem.
      emit_stream_tasks "$n_tasks" "$n_tasks"
      echo '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"grep: sail: No such file","is_error":true,"tool_use_id":"toolu_x"}]}}'
    elif [ "$scenario" = "stream-slow" ]; then
      # Para o exterior a sessao e uma caixa preta que demora: emite a 1a task
      # concluida e a 2a em andamento, SEGURA, e so entao termina. E a janela em
      # que o teste observa o painel a meio caminho.
      emit_stream_tasks 1 1
      echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"TaskCreate\",\"input\":{\"subject\":\"task 2\"}}]}}"
      echo "{\"type\":\"user\",\"tool_use_result\":{\"task\":{\"id\":\"2\",\"subject\":\"task 2\"}}}"
      echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"TaskUpdate\",\"input\":{\"taskId\":\"2\",\"status\":\"in_progress\"}}]}}"
      touch "$state/slow_midpoint"
      sleep "${MOCK_SLOW_SECS:-4}"
      echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"TaskUpdate\",\"input\":{\"taskId\":\"2\",\"status\":\"completed\"}}]}}"
    else
      emit_stream_tasks "$n_tasks" "$n_tasks"
    fi
  fi
  emit_claude_ok
elif [ "$name" = "opencode" ]; then
  case "$scenario" in
    opencode-error)
      echo '{"type":"error","error":{"name":"UnknownError","data":{"message":"mock failure"}}}'
      ;;
    opencode-no-finish)
      echo '{"type":"text","part":{"type":"text","text":"RALPH-TASK 1 START"}}'
      ;;
    *)
      [ "$outfmt" = "json" ] && emit_opencode_ok || echo "Done."
      ;;
  esac
elif [ "$name" = "agy" ]; then
  if [ "$outfmt" = "stream-json" ]; then
    if [ "$scenario" = "agy-error" ]; then
      echo '{"event":"result","result":{"status":"ERROR"}}'
    else
      emit_agy_ok
    fi
  else
    echo "TASK 1: DONE"
  fi
else
  case "$scenario" in
    codex-turn-failed)
      echo '{"type":"thread.started","thread_id":"mock"}'
      echo '{"type":"turn.failed","error":{"message":"stream aborted unexpectedly"}}'
      ;;
    codex-empty)
      ;;
    codex-no-complete)
      echo '{"type":"thread.started","thread_id":"mock"}'
      echo '{"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"parou no meio"}}'
      ;;
    codex-reconnect-ok)
      echo '{"type":"error","message":"Reconnecting... 1/5"}'
      emit_codex_ok
      ;;
    *)
      [ "$outfmt" = "json" ] && emit_codex_ok || echo "Done."
      ;;
  esac
fi
exit 0
MOCK

  chmod +x "$bin/mock-engine"
  cp "$bin/mock-engine" "$bin/claude"
  cp "$bin/mock-engine" "$bin/codex"
  cp "$bin/mock-engine" "$bin/opencode"
  cp "$bin/mock-engine" "$bin/agy"
}

make_testcmd() {
  cat > "$1" <<'TESTCMD'
#!/usr/bin/env bash
set -uo pipefail
state="${MOCK_STATE:?}"
scenario="${MOCK_SCENARIO:-ok}"
# sail test real (docker compose exec) anexa stdin: mesmo risco do claude -p.
[ -t 0 ] || cat > /dev/null
f="$state/test_calls"; n=0
[ -f "$f" ] && n=$(cat "$f")
n=$((n + 1)); echo "$n" > "$f"

if [ "$scenario" = "test-red-once" ] || [ "$scenario" = "stall-after-red" ]; then
  if [ "$n" -eq 1 ]; then
    echo "1 failing test: ExpectedFooTest"
    exit 1
  fi
fi
echo "all green"
exit 0
TESTCMD
  chmod +x "$1"
}

PHASES_FIXTURE='# Test Project — Project Phases

<!-- inputs: project-description.md@sha256:000000000000 -->

## Overview

Projeto de teste.

## Phase 1: Foundation

- [ ] **Task:** cria o arquivo A
  - **Acceptance criteria:**
    - o arquivo existe
- [ ] **Task:** cria o arquivo B
  - **Acceptance criteria:**
    - o arquivo existe

## Phase 2: Feature

- [ ] **Task:** cria o arquivo C
  - **Acceptance criteria:**
    - o arquivo existe

## Open Questions

- nenhuma
'

# Fixture de projeto Laravel + Sail. `sail ps` responde conforme SAIL_UP.
make_sail_fixture() {
  local repo="$1" up="$2"

  touch "$repo/artisan"
  cat > "$repo/composer.json" <<'JSON'
{
  "require-dev": { "laravel/sail": "^1.0" },
  "scripts": { "test": "phpunit" }
}
JSON

  mkdir -p "$repo/vendor/bin"
  cat > "$repo/vendor/bin/sail" <<SAILMOCK
#!/usr/bin/env bash
set -uo pipefail
if [ "\${1:-}" = "ps" ]; then
  if [ "$up" = "up" ]; then
    echo "NAME                IMAGE            STATUS"
    echo "proj-laravel.test-1 sail-8.3/app     Up 2 hours"
    exit 0
  fi
  echo "Sail is not running."
  exit 1
fi
if [ "\${1:-}" = "test" ]; then
  exec "\$MOCK_TEST_CMD"
fi
exit 0
SAILMOCK
  chmod +x "$repo/vendor/bin/sail"
}

# new_case <nome> -> ecoa o diretorio do repo fixture
new_case() {
  local name="$1"
  local dir="$TMP/$name"
  mkdir -p "$dir/repo" "$dir/state" "$dir/bin"
  make_mocks "$dir/bin"
  make_testcmd "$dir/test.sh"

  (
    cd "$dir/repo" || exit 1
    git init -q
    git config user.email "test@ralph"
    git config user.name "Ralph Test"
    mkdir -p .spec/init
    printf '%s' "$PHASES_FIXTURE" > .spec/init/project-phases.md
    git add -A
    git commit -q -m "chore: fixture"
  )
  echo "$dir"
}

# run_ralph <dir> <scenario> [args...] -> ecoa o exit code; log em <dir>/out.log
run_ralph() {
  local dir="$1" scenario="$2"; shift 2
  local rc=0
  (
    cd "$dir/repo" || exit 1
    # -u RALPH_TEST_CMD / RALPH_MAX_CYCLES: o dev pode ter essas exportadas no
    # shell (ex: RALPH_TEST_CMD no .zshrc). Herda-las aqui sobrepoe a deteccao
    # por manifest e quebra os casos 13/16 com uma falha que nao existe no ralph.
    env -u RALPH_TEST_CMD -u RALPH_MAX_CYCLES -u RALPH_MAX_LIMIT_WAITS \
    PATH="$dir/bin:$PATH" \
    MOCK_STATE="$dir/state" \
    MOCK_SCENARIO="$scenario" \
    MOCK_TEST_CMD="$dir/test.sh" \
    RALPH_LIMIT_WAIT_DEFAULT=1 \
    RALPH_LIMIT_BUFFER=1 \
    RALPH_VERIFY="${CASE_VERIFY:-}" \
    RALPH_VERIFY_MODEL="${CASE_VERIFY_MODEL:-}" \
      bash "$RALPH" "$@" > "$dir/out.log" 2>&1
  ) || rc=$?
  echo "$rc"
}

# Igual ao run_ralph, mas PRESERVA RALPH_TEST_CMD do chamador — para exercitar
# de proposito o caso em que a variavel do ambiente vence a deteccao.
run_ralph_env() {
  local dir="$1" scenario="$2"; shift 2
  local rc=0
  (
    cd "$dir/repo" || exit 1
    PATH="$dir/bin:$PATH" \
    MOCK_STATE="$dir/state" \
    MOCK_SCENARIO="$scenario" \
    MOCK_TEST_CMD="$dir/test.sh" \
    RALPH_LIMIT_WAIT_DEFAULT=1 \
    RALPH_LIMIT_BUFFER=1 \
      bash "$RALPH" "$@" > "$dir/out.log" 2>&1
  ) || rc=$?
  echo "$rc"
}

commits() { git -C "$1/repo" rev-list --count HEAD; }

case_enabled() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }

header() { CURRENT="$1"; echo -e "\n${YELLOW}== $1${NC}"; }

# ---------------------------------------------------------------------------
# 1. Fase ok de primeira -> sem commit, progresso gravado
# ---------------------------------------------------------------------------
if case_enabled ok-first; then
  header "1. fase ok de primeira"
  d=$(new_case ok-first)
  before=$(commits "$d")
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0"
  assert_eq "$before" "$(commits "$d")" "nenhum commit criado"
  assert_contains "$d/repo/.phases/.progress" "phase-01.md" "progresso registra phase-01"
  assert_contains "$d/repo/.phases/.progress" "phase-02.md" "progresso registra phase-02"
  test -f "$d/repo/src/impl-2.txt" && ok "alteracoes da fase ficam na arvore" || bad "alteracoes da fase ficam na arvore"
  assert_eq 2 "$(cat "$d/state/impl_calls")" "1 sessao de implementacao por fase (2 fases)"
  assert_eq 2 "$(cat "$d/state/verify_calls")" "gate 3 (default always) rodou em toda fase"
fi

# ---------------------------------------------------------------------------
# 2. Gate 2 vermelho 1x -> ciclo de correcao -> verde sem commit
# ---------------------------------------------------------------------------
if case_enabled test-red-once; then
  header "2. gate 2 vermelho uma vez -> ciclo de correcao"
  d=$(new_case test-red-once)
  before=$(commits "$d")
  rc=$(run_ralph "$d" test-red-once --engine claude --test-cmd "$d/test.sh" --max-cycles 2)
  assert_eq 0 "$rc" "exit 0"
  assert_eq "$before" "$(commits "$d")" "nenhum commit criado no ciclo"
  assert_contains "$d/out.log" "Gate 2 vermelho" "gate 2 reportado vermelho"
  assert_contains "$d/out.log" "Ciclo de correcao 2/2" "entrou em ciclo de correcao"
  # o prompt de correcao carrega a causa REAL, nao "os testes falharam" generico
  assert_contains "$d/repo/.phases/prompts/phase-01.cycle-2.txt" "ExpectedFooTest" "prompt de correcao carrega a saida do teste"
  assert_contains "$d/repo/.phases/prompts/phase-01.cycle-2.txt" "## Fase a completar" "prompt de correcao e auto-contido (fase inteira)"
  # logs por ciclo, nunca sobrescritos
  test -f "$d/repo/.phases/logs/phase-01.cycle-1.log" && test -f "$d/repo/.phases/logs/phase-01.cycle-2.log" \
    && ok "logs por ciclo preservados" || bad "logs por ciclo preservados"
fi

# ---------------------------------------------------------------------------
# 3. Engine nao escreve nada e a fase esta incompleta -> falha sem commit
#    (gate 1 sinaliza; quem reprova e o verificador, contra o codigo real)
# ---------------------------------------------------------------------------
if case_enabled empty-diff; then
  header "3. engine nao escreve nada + fase incompleta -> falha sem commit"
  d=$(new_case empty-diff)
  rc=$(run_ralph "$d" empty-diff --engine claude --test-cmd "$d/test.sh" --max-cycles 2)
  assert_eq 1 "$rc" "exit 1"
  assert_eq 1 "$(commits "$d")" "nenhum commit criado (sem --allow-empty)"
  assert_contains "$d/out.log" "a sessao nao escreveu nada" "gate 1 sinalizou a sessao vazia"
  assert_contains "$d/out.log" "Gate 3 vermelho" "verificador reprovou contra o codigo real"
  assert_contains "$d/out.log" "Parando na primeira fase que falhou" "politica default = parar"
  assert_contains "$d/repo/.phases/prompts/phase-01.cycle-2.txt" "sem alterar nenhum arquivo" "causa do ciclo cita a sessao vazia"
fi

# ---------------------------------------------------------------------------
# 4. Verificador INCOMPLETE 1x -> ciclo -> DONE sem commit
# ---------------------------------------------------------------------------
if case_enabled verify-incomplete; then
  header "4. verificador INCOMPLETE uma vez -> ciclo -> DONE"
  d=$(new_case verify-incomplete)
  before=$(commits "$d")
  rc=$(run_ralph "$d" verify-incomplete-once --engine claude --test-cmd "$d/test.sh" --max-cycles 2)
  assert_eq 0 "$rc" "exit 0"
  assert_eq "$before" "$(commits "$d")" "nenhum commit criado"
  assert_contains "$d/out.log" "Gate 3 vermelho" "gate 3 reportado vermelho"
  assert_contains "$d/repo/.phases/prompts/phase-01.cycle-2.txt" "TASK 1: INCOMPLETE" "prompt de correcao carrega as tasks incompletas verbatim"
  test -f "$d/repo/.phases/logs/phase-01.verify-1.log" && ok "log do verificador por ciclo" || bad "log do verificador por ciclo"
fi

# ---------------------------------------------------------------------------
# 4b. O Codex pode repetir o resultado final: duplicatas identicas por task
#     devem aprovar, enquanto conflito, ausencia e task extra seguem vermelhos.
# ---------------------------------------------------------------------------
if case_enabled verify-duplicate; then
  header "4b. vereditos duplicados identicos nao reprovam a fase"
  d=$(new_case verify-duplicate)
  rc=$(run_ralph "$d" verify-duplicate --engine codex --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0 com vereditos duplicados"
  assert_not_contains "$d/out.log" "Gate 3 vermelho" "duplicacao nao abre ciclo de correcao"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'TASK\t1\t1\tdone')" "estado usa task normalizada"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'TASK\t1\t2\tdone')" "duas tasks da primeira fase concluidas"
fi

if case_enabled verify-conflict; then
  header "4c. veredito conflitante reprova a fase"
  d=$(new_case verify-conflict)
  rc=$(run_ralph "$d" verify-conflict --engine codex --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "exit 1 com veredito conflitante"
  assert_contains "$d/out.log" "vereditos conflitantes" "causa do conflito registrada"
fi

if case_enabled verify-missing; then
  header "4d. task sem veredito reprova a fase"
  d=$(new_case verify-missing)
  rc=$(run_ralph "$d" verify-missing --engine codex --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "exit 1 com cobertura ausente"
  assert_contains "$d/out.log" "nao emitiu veredito para a task 2" "task ausente identificada"
fi

if case_enabled verify-out-of-range; then
  header "4e. task fora da faixa reprova a fase"
  d=$(new_case verify-out-of-range)
  rc=$(run_ralph "$d" verify-out-of-range --engine codex --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "exit 1 com task fora da faixa"
  assert_contains "$d/out.log" "tasks de 1 a 2" "task extra identificada"
fi

# ---------------------------------------------------------------------------
# 4f. Bloqueio operacional encerra a fase sem abrir ciclo de correcao.
# ---------------------------------------------------------------------------
if case_enabled verify-blocked; then
  header "4f. verificador bloqueado nao abre ciclo de correcao"
  d=$(new_case verify-blocked)
  rc=$(run_ralph "$d" verify-blocked --engine codex --test-cmd "$d/test.sh" --max-cycles 2)
  assert_eq 1 "$rc" "exit 1 para bloqueio operacional"
  assert_contains "$d/out.log" "BLOQUEADA" "fase sinaliza bloqueio"
  assert_eq 1 "$(cat "$d/state/impl_calls")" "nao abre nova sessao de correcao"
fi

# ---------------------------------------------------------------------------
# 4g. O modelo de implementacao chega a engines que nao usam a politica agy.
# ---------------------------------------------------------------------------
if case_enabled implementation-model; then
  header "4g. modelo de implementacao e repassado ao Codex"
  d=$(new_case implementation-model)
  rc=$(RALPH_IMPLEMENTATION_MODEL=chosen-model run_ralph "$d" ok --engine codex --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0"
  assert_eq "chosen-model" "$(cat "$d/state/implementation_model")" "modelo chegou a implementacao"
fi

# ---------------------------------------------------------------------------
# 5. Limite com epoch -> espera -> re-executa a MESMA fase sem consumir ciclo
# ---------------------------------------------------------------------------
if case_enabled limit-epoch; then
  header "5. limite com epoch -> espera -> mesma fase"
  d=$(new_case limit-epoch)
  before=$(commits "$d")
  # --max-cycles 1: se a espera consumisse um ciclo, a fase falharia
  rc=$(run_ralph "$d" limit-epoch --engine claude --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0 (limite nao consome ciclo)"
  assert_eq "$before" "$(commits "$d")" "nenhum commit apos a espera"
  assert_contains "$d/out.log" "Limite de uso atingido" "limite detectado"
  assert_contains "$d/out.log" "Reset previsto para" "epoch de reset extraido do log"
fi

# ---------------------------------------------------------------------------
# 6. Limite generico sem epoch -> fallback wait
# ---------------------------------------------------------------------------
if case_enabled limit-generic; then
  header "6. limite generico sem epoch -> fallback"
  d=$(new_case limit-generic)
  before=$(commits "$d")
  rc=$(run_ralph "$d" limit-generic --engine codex --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0"
  assert_contains "$d/out.log" "Sem horario de reset no output" "usou o fallback de espera"
  assert_eq "$before" "$(commits "$d")" "nenhum commit apos a espera"
fi

# ---------------------------------------------------------------------------
# 7. "429 Too Many Requests" no MEIO do log -> NAO dispara espera (regressao)
# ---------------------------------------------------------------------------
if case_enabled false-429; then
  header "7. 429 no meio do log nao dispara espera"
  d=$(new_case false-429)
  rc=$(run_ralph "$d" false-429 --engine codex --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0"
  assert_not_contains "$d/out.log" "Limite de uso atingido" "nao interpretou 429 de teste como limite"
  assert_contains "$d/repo/.phases/logs/phase-01.cycle-1.log" "429 Too Many Requests" "o 429 realmente estava no log"
  assert_not_contains "$d/out.log" "Espera 1/" "nao entrou em espera"
fi

# ---------------------------------------------------------------------------
# 8. Segunda execucao com mesmo input -> fases feitas puladas (resume vivo)
# ---------------------------------------------------------------------------
if case_enabled resume; then
  header "8. resume: segunda execucao pula fases feitas"
  d=$(new_case resume)
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "primeira execucao verde"
  before=$(commits "$d")
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "segunda execucao verde"
  assert_eq "$before" "$(commits "$d")" "nenhum commit novo"
  assert_contains "$d/out.log" "Progresso anterior preservado" "progresso preservado (input inalterado)"
  assert_contains "$d/out.log" "(ja completada)" "fases puladas"
fi

# ---------------------------------------------------------------------------
# 9. Input mutado entre execucoes -> progresso invalidado com aviso
# ---------------------------------------------------------------------------
if case_enabled resume-invalidated; then
  header "9. input mutado -> progresso invalidado"
  d=$(new_case resume-invalidated)
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "primeira execucao verde"
  before=$(commits "$d")
  (
    cd "$d/repo" || exit 1
    printf '\n## Phase 3: Extra\n\n- [ ] **Task:** cria o arquivo D\n  - **Acceptance criteria:**\n    - o arquivo existe\n' >> .spec/init/project-phases.md
    git add -A && git commit -q -m "chore: nova fase"
  )
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "segunda execucao verde"
  assert_eq $((before + 1)) "$(commits "$d")" "somente o commit manual da mutacao"
  assert_contains "$d/repo/.phases/.progress" "phase-03.md" "progresso usa o input atualizado"
fi

# ---------------------------------------------------------------------------
# 10. Arvore suja -> executa sem tocar no index, HEAD ou info/exclude
# ---------------------------------------------------------------------------
if case_enabled dirty-tree; then
  header "10. arvore suja -> executa sem escrita no git"
  d=$(new_case dirty-tree)
  (
    cd "$d/repo" || exit 1
    echo "base" > rastreado.txt
    git add rastreado.txt
    git commit -q -m "chore: arquivo rastreado"
    echo "staged" > staged.txt
    git add staged.txt
    echo "alteracao local" >> rastreado.txt
    echo "nao rastreado" > rascunho.txt
  )
  before_commits=$(commits "$d")
  before_cached=$(git -C "$d/repo" diff --cached)
  exclude_file="$d/repo/.git/info/exclude"
  before_exclude=$(sha256sum "$exclude_file")
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0"
  assert_eq "$before_commits" "$(commits "$d")" "HEAD preservado"
  assert_eq "$before_cached" "$(git -C "$d/repo" diff --cached)" "index preservado"
  assert_eq "$before_exclude" "$(sha256sum "$exclude_file")" "info/exclude preservado"
  assert_contains "$d/repo/rastreado.txt" "alteracao local" "alteracao unstaged preservada"
  assert_contains "$d/repo/rascunho.txt" "nao rastreado" "arquivo nao rastreado preservado"
  assert_eq 2 "$(cat "$d/state/impl_calls")" "sessoes iniciadas com arvore suja"
fi

# ---------------------------------------------------------------------------
# 11. Contrato de formato do input -> abort antes de gastar token
# ---------------------------------------------------------------------------
if case_enabled bad-format; then
  header "11. heading de fase torto -> abort no preflight"
  d=$(new_case bad-format)
  (
    cd "$d/repo" || exit 1
    perl -0pi -e 's/^## Phase 2: Feature$/## Phase Two — Feature/m' .spec/init/project-phases.md
    git add -A && git commit -q -m "chore: heading torto"
  )
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  # "## Phase Two" nao casa com '^## Phase [0-9]+: ' -> heading malformado
  assert_eq 1 "$rc" "exit 1"
  assert_contains "$d/out.log" "Contrato de formato violado" "abortou por formato invalido"
  test -f "$d/state/impl_calls" && bad "nenhuma sessao de engine iniciada" || ok "nenhuma sessao de engine iniciada"
fi

# ---------------------------------------------------------------------------
# 12. Ciclo de correcao que nao escreve nada, mas o codigo do ciclo anterior
#     esta completo e verde -> a fase passa (o verificador manda, nao o diff)
# ---------------------------------------------------------------------------
if case_enabled stall-after-red; then
  header "12. ciclo sem escrita + codigo completo -> gate 3 decide, fase passa"
  d=$(new_case stall-after-red)
  rc=$(run_ralph "$d" stall-after-red --engine claude --test-cmd "$d/test.sh" --max-cycles 2)
  assert_eq 0 "$rc" "exit 0"
  # o mock so escreve na 1a sessao; as duas fases terminam sem commit.
  assert_eq 1 "$(commits "$d")" "nenhum commit criado"
  assert_contains "$d/out.log" "Gate 2 vermelho" "o ciclo comecou por um gate 2 vermelho"
  assert_contains "$d/out.log" "a sessao nao escreveu nada" "gate 1 sinalizou a sessao vazia do ciclo 2"
  assert_contains "$d/out.log" "Alteracoes preservadas para revisao" "fase preserva alteracoes"
fi

# ---------------------------------------------------------------------------
# 17. Fase ja implementada -> reconhecida sem escrita no Git. Regressao do
#     bug real: o engine nao escreve porque nao ha o que escrever, e o gate 1
#     reprovava isso.
# ---------------------------------------------------------------------------
if case_enabled already-done; then
  header "17. fase ja implementada -> reconhecida sem commit"
  d=$(new_case already-done)
  # simula a run anterior: codigo implementado e commitado a mao, progress vazio
  mkdir -p "$d/repo/src"
  echo "impl previo" > "$d/repo/src/impl-1.txt"
  git -C "$d/repo" add -A && git -C "$d/repo" commit -q -m "feat: trabalho da run anterior"
  before=$(commits "$d")

  rc=$(run_ralph "$d" already-done --engine claude --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0 (nao reprova fase ja implementada)"
  assert_contains "$d/out.log" "COMPLETA" "reconheceu a fase como feita"
  assert_eq "$before" "$(commits "$d")" "nenhum commit criado"
  assert_contains "$d/repo/.phases/.progress" "phase-01.md" "progresso registra a fase"
  assert_contains "$d/repo/.phases/.progress" "phase-02.md" "progresso registra a fase seguinte"
fi

# ---------------------------------------------------------------------------
# 18. Fase falhou -> preserva o trabalho parcial na arvore
# ---------------------------------------------------------------------------
if case_enabled dirty-after-fail; then
  header "18. fase falhou com trabalho na arvore -> preserva alteracoes"
  d=$(new_case dirty-after-fail)
  # verify-incomplete-once com 1 ciclo: escreve, testes verdes, verificador reprova
  rc=$(run_ralph "$d" verify-incomplete-once --engine claude --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "exit 1"
  assert_eq 1 "$(commits "$d")" "nenhum commit"
  assert_contains "$d/out.log" "alteracoes desta fase permanecem na arvore" "avisou que preservou alteracoes"
fi

# ---------------------------------------------------------------------------
# 19. --no-verify desliga o gate 3 mesmo no caminho suspeito (sessao sem
#     escrita). Escolha explicita do dev: o ralph confia no gate 2 sozinho.
# ---------------------------------------------------------------------------
if case_enabled no-verify; then
  header "19. --no-verify desliga o gate 3 ate no caminho suspeito"
  d=$(new_case no-verify)
  rc=$(run_ralph "$d" empty-diff --engine claude --test-cmd "$d/test.sh" --max-cycles 1 --no-verify)
  assert_eq 0 "$rc" "exit 0 (gate 2 verde decide sozinho)"
  assert_contains "$d/out.log" "Gate 3 pulado (--no-verify)" "skip explicito logado"
  assert_contains "$d/out.log" "Alteracoes preservadas para revisao" "fase aprovada sem gate 3"
  test -f "$d/state/verify_calls" && bad "nenhuma sessao verificadora gasta" || ok "nenhuma sessao verificadora gasta"
fi

# ---------------------------------------------------------------------------
# 20. RALPH_VERIFY=auto (opt-in): caminho feliz (sessao escreveu + suite verde)
#     pula o gate 3 sem criar commit.
# ---------------------------------------------------------------------------
if case_enabled verify-auto; then
  header "20. RALPH_VERIFY=auto pula o gate 3 no caminho feliz"
  d=$(new_case verify-auto)
  before=$(commits "$d")
  rc=$(CASE_VERIFY=auto run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0"
  assert_eq "$before" "$(commits "$d")" "nenhum commit criado"
  assert_contains "$d/out.log" "Gate 3 pulado: a sessao escreveu codigo" "skip logado com a causa"
  test -f "$d/state/verify_calls" && bad "nenhuma sessao verificadora gasta" || ok "nenhuma sessao verificadora gasta"
fi

# ---------------------------------------------------------------------------
# 21. Verificador roda com modelo barato: sonnet por default no claude,
#     RALPH_VERIFY_MODEL sobrepoe.
# ---------------------------------------------------------------------------
if case_enabled verify-model; then
  header "21. verificador usa modelo barato (sonnet default, env sobrepoe)"
  d=$(new_case verify-model)
  # fase ja implementada em HEAD: sessao nao escreve -> gate 3 roda em auto
  mkdir -p "$d/repo/src"
  echo "impl previo" > "$d/repo/src/impl-1.txt"
  git -C "$d/repo" add -A && git -C "$d/repo" commit -q -m "feat: trabalho previo"
  rc=$(run_ralph "$d" already-done --engine claude --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0"
  assert_eq "sonnet" "$(cat "$d/state/verify_model" 2>/dev/null)" "verify chamado com --model sonnet"
  assert_contains "$d/out.log" "modelo: sonnet" "log do gate 3 informa o modelo"

  d2=$(new_case verify-model-override)
  mkdir -p "$d2/repo/src"
  echo "impl previo" > "$d2/repo/src/impl-1.txt"
  git -C "$d2/repo" add -A && git -C "$d2/repo" commit -q -m "feat: trabalho previo"
  rc=$(CASE_VERIFY_MODEL=haiku run_ralph "$d2" already-done --engine claude --test-cmd "$d2/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0 (override)"
  assert_eq "haiku" "$(cat "$d2/state/verify_model" 2>/dev/null)" "RALPH_VERIFY_MODEL sobrepoe o default"
fi

# ---------------------------------------------------------------------------
# 21b. OpenCode: adapter autonomo, stream JSON, verificador estritamente
#      somente-leitura e modelo opcional.
# ---------------------------------------------------------------------------
if case_enabled opencode-adapter; then
  header "21b. OpenCode usa run --auto/json e verificador somente-leitura"
  d=$(new_case opencode-adapter)
  before=$(commits "$d")
  rc=$(CASE_VERIFY_MODEL=cheap-model run_ralph "$d" ok --engine opencode --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0"
  assert_eq "$before" "$(commits "$d")" "nenhum commit criado"
  assert_contains "$d/state/opencode_impl_args" "--auto" "implementador recebe --auto"
  assert_contains "$d/state/opencode_args" "--format json" "implementador recebe stream JSON"
  assert_contains "$d/state/opencode_verify_permission" '"*":"deny"' "verificador nega permissoes por default"
  assert_contains "$d/state/opencode_verify_permission" '"read":"allow"' "verificador permite leitura"
  assert_contains "$d/state/opencode_verify_permission" '"glob":"allow"' "verificador permite listagem por glob"
  assert_contains "$d/state/opencode_verify_permission" '"grep":"allow"' "verificador permite busca"
  assert_eq "cheap-model" "$(cat "$d/state/verify_model")" "modelo do verificador repassado"
  assert_contains "$d/repo/.phases/logs/phase-01.cycle-1.log" '"type":"step_finish"' "Gate 0 recebeu conclusao OpenCode"
fi

# ---------------------------------------------------------------------------
# 21c. Antigravity: modo de implementacao, timeout e modo plan do verificador.
# ---------------------------------------------------------------------------
if case_enabled antigravity-adapter; then
  header "21c. Antigravity usa accept-edits e verificador em plan/sandbox"
  d=$(new_case antigravity-adapter)
  rc=$(CASE_VERIFY_MODEL=cheap-model RALPH_ANTIGRAVITY_TIMEOUT=47m run_ralph "$d" ok --engine antigravity --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0"
  assert_eq "accept-edits" "$(cat "$d/state/agy_impl_mode")" "implementador usa accept-edits"
  assert_eq "1" "$(cat "$d/state/agy_impl_dangerous")" "implementador recebe permissao autonoma"
  assert_eq "plan" "$(cat "$d/state/agy_verify_mode")" "verificador usa plan"
  assert_eq "1" "$(cat "$d/state/agy_verify_sandbox")" "verificador usa sandbox"
  assert_eq "0" "$(cat "$d/state/agy_verify_dangerous")" "verificador nao recebe permissao de escrita"
  assert_eq "47m" "$(cat "$d/state/agy_timeout")" "timeout configuravel repassado"
  assert_eq "cheap-model" "$(cat "$d/state/verify_model")" "modelo do verificador repassado"
  assert_contains "$d/repo/.phases/logs/phase-01.cycle-1.log" '"status":"SUCCESS"' "Gate 0 recebeu resultado SUCCESS"
fi

# ---------------------------------------------------------------------------
# 21d. Exit code zero nao basta: os eventos terminais dos dois engines novos
#      sao obrigatorios no Gate 0.
# ---------------------------------------------------------------------------
if case_enabled new-engine-gate0; then
  header "21d. Gate 0 rejeita eventos terminais falsos"
  d=$(new_case opencode-gate0-error)
  rc=$(run_ralph "$d" opencode-error --engine opencode --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "OpenCode com evento error falha"
  assert_contains "$d/out.log" "OpenCode publicou um evento de erro" "erro terminal OpenCode explicado"

  d=$(new_case opencode-gate0-no-finish)
  rc=$(run_ralph "$d" opencode-no-finish --engine opencode --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "OpenCode sem step_finish falha"
  assert_contains "$d/out.log" "sem publicar o evento step_finish" "conclusao OpenCode exigida"

  d=$(new_case agy-gate0-error)
  rc=$(run_ralph "$d" agy-error --engine antigravity --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "Antigravity com status ERROR falha"
  assert_contains "$d/out.log" "status diferente de SUCCESS" "SUCCESS Antigravity exigido"
fi

# ---------------------------------------------------------------------------
# 21e. Rate limits dos adapters novos aguardam e repetem a mesma fase.
# ---------------------------------------------------------------------------
if case_enabled new-engine-limit; then
  header "21e. limites de OpenCode e Antigravity nao consomem ciclo"
  d=$(new_case opencode-limit)
  rc=$(run_ralph "$d" limit-generic --engine opencode --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "OpenCode retoma apos limite"
  assert_contains "$d/out.log" "Limite de uso atingido" "limite OpenCode detectado"

  d=$(new_case agy-limit)
  rc=$(run_ralph "$d" limit-generic --engine antigravity --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "Antigravity retoma apos limite sem model-policy"
  assert_contains "$d/out.log" "Limite de uso atingido" "limite Antigravity detectado"

  d=$(new_case agy-queue-limit)
  rc=$(run_ralph "$d" limit-generic --model-queue antigravity:gemini-4-neon-medium,antigravity:gemini-4-hydrogen-high --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "Antigravity com --model-queue retoma apos limite"
  assert_contains "$d/state/agy_impl_model_history" "gemini-4-neon-medium" "fila iniciou no primeiro modelo Antigravity"
  assert_contains "$d/state/agy_impl_model_history" "gemini-4-hydrogen-high" "limite acionou fallback para segundo modelo na fila"
  assert_contains "$d/out.log" "Continuando a mesma fase" "fallback preservou a fase corrente"
fi

# ---------------------------------------------------------------------------
# 21f. Os dois formatos de stream preservam RALPH-TASK como fonte primaria do
#      painel, antes do veredito final do Gate 3.
# ---------------------------------------------------------------------------
if case_enabled new-engine-stream; then
  header "21f. streams OpenCode e Antigravity atualizam RALPH-TASK"
  d="$TMP/new-engine-stream"
  mkdir -p "$d/.phases"
  cat > "$d/.phases/phase-01.md" <<'PH'
## Phase 1: Stream

- [ ] **Task:** primeira
- [ ] **Task:** segunda
PH

  cat > "$d/opencode.jsonl" <<'STREAM'
{"type":"text","part":{"type":"text","text":"RALPH-TASK 1 START\\nRALPH-TASK 1 DONE\\nRALPH-TASK 2 START"}}
{"type":"step_finish","part":{"type":"step-finish"}}
STREAM
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/opencode.tsv" 1 1 phase-01.md < "$d/opencode.jsonl" > /dev/null
  )
  assert_contains "$d/opencode.tsv" "$(printf 'LIVE\t1\tdone')" "marcador OpenCode conclui task 1"
  assert_contains "$d/opencode.tsv" "$(printf 'LIVE\t2\trunning')" "marcador OpenCode abre task 2"

  cat > "$d/agy.jsonl" <<'STREAM'
{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"RALPH-TASK 1 START\\nRALPH-TASK 1 DONE\\nRALPH-TASK 2 START"}}
{"event":"result","result":{"status":"SUCCESS"}}
STREAM
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/agy.tsv" 1 1 phase-01.md < "$d/agy.jsonl" > /dev/null
  )
  assert_contains "$d/agy.tsv" "$(printf 'LIVE\t1\tdone')" "marcador Antigravity conclui task 1"
  assert_contains "$d/agy.tsv" "$(printf 'LIVE\t2\trunning')" "marcador Antigravity abre task 2"

  cat > "$d/.phases/phase-02.md" <<'PH'
## Phase 2: Tool fallback

- [ ] **Task:** primeira
      Arquivos: `src/primeira.txt`
- [ ] **Task:** segunda
      Arquivos: `src/segunda.txt`
PH
  cat > "$d/opencode-tool.jsonl" <<'STREAM'
{"type":"tool_use","part":{"type":"tool","tool":"write","state":{"input":{"filePath":"/repo/src/primeira.txt"}}}}
STREAM
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/opencode-tool.tsv" 2 1 phase-02.md < "$d/opencode-tool.jsonl" > /dev/null
  )
  assert_contains "$d/opencode-tool.tsv" "$(printf 'LIVE\t1\trunning')" "escrita OpenCode e reserva de progresso"

  cat > "$d/agy-tool.jsonl" <<'STREAM'
{"event":"step_update","step_update":{"step_type":"tool","tool_name":"write_to_file","tool_info":{"parameters":{"AbsolutePath":"/repo/src/primeira.txt"}}}}
STREAM
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/agy-tool.tsv" 2 1 phase-02.md < "$d/agy-tool.jsonl" > /dev/null
  )
  assert_contains "$d/agy-tool.tsv" "$(printf 'LIVE\t1\trunning')" "escrita Antigravity e reserva de progresso"
fi

# ---------------------------------------------------------------------------
# 13. Laravel Sail com containers de pe -> gate 2 usa `vendor/bin/sail test`
#     (e NAO `composer test`, que rodaria no host sem PHP nem banco)
# ---------------------------------------------------------------------------
if case_enabled sail-up; then
  header "13. Laravel Sail up -> gate 2 roda sail test"
  d=$(new_case sail-up)
  make_sail_fixture "$d/repo" up
  git -C "$d/repo" add -A && git -C "$d/repo" commit -q -m "chore: sail"
  rc=$(run_ralph "$d" ok --engine claude)   # sem --test-cmd: exercita a deteccao
  assert_eq 0 "$rc" "exit 0"
  assert_contains "$d/out.log" "comando de teste (detectado): vendor/bin/sail test" "detectou sail test"
  assert_not_contains "$d/out.log" "composer test" "composer test nao foi escolhido"
  assert_contains "$d/out.log" "Sail: containers de pe" "checou containers no preflight"
  assert_eq 2 "$(commits "$d")" "nenhum commit de fase (gate 2 rodou de verdade)"
  assert_eq 2 "$(cat "$d/state/test_calls")" "a suite rodou 1x por fase, via sail"
  # o agente precisa saber qual runner usar, senao roda php artisan test no host
  assert_contains "$d/repo/.phases/prompts/phase-01.cycle-1.txt" "vendor/bin/sail test" "prompt informa o comando de teste"
  assert_contains "$d/repo/.phases/prompts/phase-01.cycle-1.txt" "Nunca rode essas ferramentas no host" "prompt avisa sobre o container"
fi

# ---------------------------------------------------------------------------
# 14. Sail com containers parados -> abort no preflight, zero tokens
# ---------------------------------------------------------------------------
if case_enabled sail-down; then
  header "14. Laravel Sail down -> abort no preflight"
  d=$(new_case sail-down)
  make_sail_fixture "$d/repo" down
  git -C "$d/repo" add -A && git -C "$d/repo" commit -q -m "chore: sail"
  rc=$(run_ralph "$d" ok --engine claude)
  assert_eq 1 "$rc" "exit 1"
  assert_contains "$d/out.log" "containers nao estao de pe" "abortou com a causa"
  assert_contains "$d/out.log" "vendor/bin/sail up -d" "instruiu como subir o ambiente"
  assert_eq 2 "$(commits "$d")" "nenhum commit de fase"
  test -f "$d/state/impl_calls" && bad "nenhuma sessao de engine iniciada" || ok "nenhuma sessao de engine iniciada"
fi

# ---------------------------------------------------------------------------
# 15. --test-cmd sobrepoe a deteccao de Sail
# ---------------------------------------------------------------------------
if case_enabled sail-override; then
  header "15. --test-cmd sobrepoe a deteccao de Sail"
  d=$(new_case sail-override)
  make_sail_fixture "$d/repo" down   # containers parados, mas o cmd nao usa sail
  git -C "$d/repo" add -A && git -C "$d/repo" commit -q -m "chore: sail"
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0 (nao checa containers para cmd sem sail)"
  assert_contains "$d/out.log" "comando de teste (--test-cmd)" "override respeitado"
  assert_eq 2 "$(commits "$d")" "nenhum commit de fase"
fi

# ---------------------------------------------------------------------------
# 16. Laravel sem Sail -> composer test (regressao: nao vira sail test)
# ---------------------------------------------------------------------------
if case_enabled laravel-no-sail; then
  header "16. Laravel sem Sail -> composer test"
  d=$(new_case laravel-no-sail)
  touch "$d/repo/artisan"
  printf '{ "scripts": { "test": "phpunit" } }\n' > "$d/repo/composer.json"
  git -C "$d/repo" add -A && git -C "$d/repo" commit -q -m "chore: laravel"
  # nao roda ate o fim: so precisamos do preflight resolvendo o comando
  run_ralph "$d" empty-diff --engine claude --max-cycles 1 > /dev/null
  assert_contains "$d/out.log" "comando de teste (detectado): composer test" "sem sail -> composer test"
  assert_not_contains "$d/out.log" "Sail" "nao mencionou Sail"
fi

# ---------------------------------------------------------------------------
# 22. Estado observavel publicado: fases E tasks, com os titulos reais
# ---------------------------------------------------------------------------
if case_enabled state-published; then
  header "22. estado publicado em .phases/state/run.tsv"
  d=$(new_case state-published)
  rc=$(run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0"
  s="$d/repo/.phases/state/run.tsv"
  test -f "$s" && ok "run.tsv criado" || bad "run.tsv criado"
  assert_contains "$s" "$(printf 'META\tstatus\tfinished')" "status final do run"
  assert_contains "$s" "$(printf 'META\tengine\tclaude')" "engine no estado"
  assert_contains "$s" "$(printf 'PHASE\t1\tdone')" "fase 1 concluida"
  assert_contains "$s" "$(printf 'PHASE\t2\tdone')" "fase 2 concluida"
  # o titulo da task vem do item `- [ ]`, sem o ruido de markdown
  assert_contains "$s" "$(printf 'TASK\t1\t1\tdone\tcria o arquivo A')" "task 1 da fase 1 com titulo limpo"
  assert_contains "$s" "$(printf 'TASK\t1\t2\tdone\tcria o arquivo B')" "task 2 da fase 1"
  assert_contains "$s" "$(printf 'TASK\t2\t1\tdone\tcria o arquivo C')" "task da fase 2"
  assert_not_contains "$s" '**Task:**' "markdown removido do titulo"
fi

# ---------------------------------------------------------------------------
# 23. Watcher do stream traduz a lista de tarefas do agente (teste de unidade)
#     E o mecanismo que da progresso por task: sem ele o painel so sabe
#     "fase em execucao".
# ---------------------------------------------------------------------------
if case_enabled stream-watch; then
  header "23. watcher traduz TaskCreate/TaskUpdate do stream em estado por task"
  d="$TMP/stream-watch"
  mkdir -p "$d"

  # Stream com 3 tarefas: a 1a concluida, a 2a em andamento, a 3a intocada.
  cat > "$d/stream.jsonl" <<'STREAM'
{"type":"system","subtype":"init","session_id":"x"}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskCreate","input":{"subject":"alfa"}}]}}
{"type":"user","tool_use_result":{"task":{"id":"1","subject":"alfa"}}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskCreate","input":{"subject":"beta"}}]}}
{"type":"user","tool_use_result":{"task":{"id":"2","subject":"beta"}}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskCreate","input":{"subject":"gama"}}]}}
{"type":"user","tool_use_result":{"task":{"id":"3","subject":"gama"}}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskUpdate","input":{"taskId":"1","status":"in_progress"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskUpdate","input":{"taskId":"1","status":"completed"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskUpdate","input":{"taskId":"2","status":"in_progress"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"npm test","description":"rodando a suite"}}]}}
{"type":"result","subtype":"success","is_error":false}
STREAM

  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    stream_watch "$d/live.tsv" 7 1 < "$d/stream.jsonl" > /dev/null
  )

  assert_contains "$d/live.tsv" "$(printf 'PHASE\t7')" "live.tsv aponta a fase corrente"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t1\tdone')" "task 1 concluida"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t2\trunning')" "task 2 em execucao"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t3\tpending')" "task 3 ainda pendente"
  assert_contains "$d/live.tsv" "rodando a suite" "atividade corrente vem do tool_use"
fi

# ---------------------------------------------------------------------------
# 24. Veredito do gate 3 sobrepoe o que a sessao achou que fez: a task que o
#     verificador reprovou fica INCOMPLETE no estado, nao "concluida".
# ---------------------------------------------------------------------------
if case_enabled state-verify-truth; then
  header "24. gate 3 corrige o status por task no estado"
  d=$(new_case state-verify-truth)
  rc=$(run_ralph "$d" verify-incomplete-once --engine claude --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "exit 1 (fase reprovada pelo gate 3)"
  s="$d/repo/.phases/state/run.tsv"
  assert_contains "$s" "$(printf 'TASK\t1\t1\tincomplete')" "task reprovada pelo verificador"
  assert_contains "$s" "$(printf 'TASK\t1\t2\tdone')" "task aprovada pelo verificador"
  assert_contains "$s" "$(printf 'PHASE\t1\tfailed')" "fase marcada como falha"
  assert_contains "$s" "$(printf 'META\tstatus\tfailed')" "run marcado como falho"
fi

# ---------------------------------------------------------------------------
# 25. ralph-watch.sh --once renderiza o estado de um run real
# ---------------------------------------------------------------------------
if case_enabled watch-render; then
  header "25. ralph-watch.sh --once renderiza o painel"
  d=$(new_case watch-render)
  run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh" > /dev/null
  RALPH_WATCH_COLS=110 "$ROOT/scripts/ralph-watch.sh" --once --no-color "$d/repo" > "$d/panel.txt" 2>&1
  assert_eq 0 "$?" "renderizou sem erro"
  assert_contains "$d/panel.txt" "RALPH" "cabecalho"
  assert_contains "$d/panel.txt" "Foundation" "titulo da fase 1"
  assert_contains "$d/panel.txt" "cria o arquivo A" "titulo da task"
  assert_contains "$d/panel.txt" "Concluída" "status por linha"
  assert_contains "$d/panel.txt" "G0" "coluna de gates"

  # sem estado nenhum -> erro claro, nao stack trace
  mkdir -p "$TMP/empty-repo"
  "$ROOT/scripts/ralph-watch.sh" --once --no-color "$TMP/empty-repo" > "$d/empty.txt" 2>&1
  rc=$?
  assert_eq 1 "$rc" "sai 1 sem estado"
  assert_contains "$d/empty.txt" "Nenhum estado" "mensagem de estado ausente"
fi

# ---------------------------------------------------------------------------
# 26. --dashboard sem o ralph-watch.sh ao lado -> degrada com aviso, nao morre
#     (o ralph.sh continua sendo copiavel sozinho para outro repo)
# ---------------------------------------------------------------------------
if case_enabled dashboard-degrade; then
  header "26. --dashboard sem ralph-watch.sh -> aviso e segue"
  d=$(new_case dashboard-degrade)
  cp "$RALPH" "$d/ralph-solo.sh"
  mkdir -p "$d/engines"
  cp "$ROOT/scripts/engines/"*.sh "$d/engines/"
  rc=$(RALPH="$d/ralph-solo.sh" run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh" --dashboard)
  assert_eq 0 "$rc" "exit 0 (run completo mesmo sem o painel)"
  assert_contains "$d/out.log" "nao existe" "avisou que o painel nao esta disponivel"
  assert_contains "$d/out.log" "estado continua publicado" "apontou o caminho alternativo"
  assert_eq 1 "$(commits "$d")" "nenhum commit de fase"
fi

# ---------------------------------------------------------------------------
# 27. O requisito central: DURANTE a fase, com a sessao ainda aberta, a task 1
#     aparece concluida, a task 2 em execucao e a FASE em execucao. Sem isto o
#     progresso so apareceria de uma vez, no fim da fase.
# ---------------------------------------------------------------------------
if case_enabled live-progress; then
  header "27. progresso por task visivel com a fase ainda em execucao"
  d=$(new_case live-progress)

  (
    cd "$d/repo" || exit 1
    env -u RALPH_TEST_CMD -u RALPH_MAX_CYCLES \
    PATH="$d/bin:$PATH" MOCK_STATE="$d/state" MOCK_SCENARIO=stream-slow \
    MOCK_TEST_CMD="$d/test.sh" MOCK_SLOW_SECS=6 RALPH_VERIFY=off \
      bash "$RALPH" --engine claude --test-cmd "$d/test.sh" > "$d/out.log" 2>&1
  ) &
  ralph_pid=$!

  # Espera o mock anunciar que esta no meio da fase, entao fotografa o estado.
  snap=""
  for _ in $(seq 1 100); do
    if [ -f "$d/state/slow_midpoint" ]; then
      sleep 0.5
      snap=$(cat "$d/repo/.phases/state/live.tsv" 2>/dev/null)
      break
    fi
    sleep 0.2
  done

  phase_snap=$(grep -E '^PHASE[[:space:]]+1[[:space:]]' "$d/repo/.phases/state/run.tsv" 2>/dev/null || true)
  panel=$(RALPH_WATCH_COLS=110 "$ROOT/scripts/ralph-watch.sh" --once --no-color "$d/repo" 2>&1 || true)

  wait "$ralph_pid" 2>/dev/null
  ralph_rc=$?

  printf '%s\n' "$snap" > "$d/snap.tsv"
  printf '%s\n' "$panel" > "$d/panel-live.txt"

  assert_contains "$d/snap.tsv" "$(printf 'LIVE\t1\tdone')" "no meio da fase: task 1 ja concluida"
  assert_contains "$d/snap.tsv" "$(printf 'LIVE\t2\trunning')" "no meio da fase: task 2 em execucao"
  case "$phase_snap" in
    *running*) ok "no meio da fase: a fase segue em execucao" ;;
    *)         bad "no meio da fase: a fase segue em execucao (veio '$phase_snap')" ;;
  esac
  # o painel renderizado no mesmo instante mostra os tres estados juntos
  assert_contains "$d/panel-live.txt" "Em execução" "painel mostra algo em execucao"
  assert_contains "$d/panel-live.txt" "Concluída" "painel mostra a task ja concluida"
  assert_eq 0 "$ralph_rc" "o run terminou verde depois disso"
fi

# ---------------------------------------------------------------------------
# 28. REGRESSAO: ferramenta que falha DENTRO da sessao nao pode reprovar o
#     gate 0. Com stream-json o log carrega a conversa inteira, e um
#     tool_result de comando que retornou != 0 traz "is_error":true — varrer o
#     log todo reprovava a fase por causa de um grep sem match.
# ---------------------------------------------------------------------------
if case_enabled gate0-tool-error; then
  header "28. tool_result com is_error nao reprova o gate 0"
  d=$(new_case gate0-tool-error)
  rc=$(run_ralph "$d" tool-error --engine claude --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0 (o engine terminou bem)"
  assert_not_contains "$d/out.log" "Gate 0 vermelho" "gate 0 nao reprovou"
  assert_eq 1 "$(commits "$d")" "nenhum commit de fase"
  # o log realmente continha o is_error da ferramenta
  assert_contains "$d/repo/.phases/logs/phase-01.cycle-1.log" '"is_error":true' "o tool_result com erro estava no log"
fi

# ---------------------------------------------------------------------------
# 29. Comando de teste inexistente -> abort no preflight, zero tokens.
#     Caso real: RALPH_TEST_CMD com sail exportado no shell do dev vence a
#     deteccao em QUALQUER projeto; sem este check, todo gate 2 falhava e
#     queimava os 3 ciclos de cada fase.
# ---------------------------------------------------------------------------
if case_enabled test-cmd-missing; then
  header "29. comando de teste inexistente -> abort no preflight"
  d=$(new_case test-cmd-missing)
  rc=$(RALPH_TEST_CMD="vendor/bin/sail composer test:parallel" \
       run_ralph_env "$d" ok --engine claude)
  assert_eq 1 "$rc" "exit 1"
  assert_contains "$d/out.log" "nao executavel" "abortou com a causa"
  assert_contains "$d/out.log" "RALPH_TEST_CMD" "identificou a origem do comando"
  assert_contains "$d/out.log" "env -u RALPH_TEST_CMD" "deu a saida"
  assert_eq 1 "$(commits "$d")" "nenhum commit de fase"
  test -f "$d/state/impl_calls" && bad "nenhuma sessao de engine iniciada" || ok "nenhuma sessao de engine iniciada"
fi

# ---------------------------------------------------------------------------
# 30. Modelo que NAO usa a lista de tarefas: o painel ainda mostra progresso,
#     inferido dos arquivos que o agente escreve. Sem a reserva, uma fase
#     inteira ficava com todas as tasks "pendentes".
# ---------------------------------------------------------------------------
if case_enabled task-fallback; then
  header "30. progresso inferido quando o agente nao usa a lista de tarefas"
  d="$TMP/task-fallback"
  mkdir -p "$d/.phases"

  cat > "$d/.phases/phase-07.md" <<'PH'
## Phase 7: Exemplo

- [ ] **Task:** criar `src/Money.php` com a classe Money
- [ ] **Task:** criar `tests/MoneyTest.php` cobrindo Money
- [ ] **Task:** atualizar o README
PH

  # Stream sem NENHUM TaskCreate/TaskUpdate — so escrita de arquivos.
  cat > "$d/stream.jsonl" <<'STREAM'
{"type":"system","subtype":"init","session_id":"x"}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/src/Money.php","content":"..."}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/tests/MoneyTest.php","content":"..."}}]}}
{"type":"result","subtype":"success","is_error":false}
STREAM

  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/live.tsv" 7 1 phase-07.md < "$d/stream.jsonl" > /dev/null
  )

  assert_contains "$d/live.tsv" "$(printf 'LIVE\t1\tdone')" "task 1 dada por concluida ao passar para a seguinte"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t2\trunning')" "task 2 em execucao (arquivo sendo escrito)"
  assert_not_contains "$d/live.tsv" "$(printf 'LIVE\t3\t')" "task 3 intocada continua fora do estado"

  # E quando o agente USA a lista, ela manda: a inferencia e descartada.
  cat > "$d/stream2.jsonl" <<'STREAM'
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/src/Money.php","content":"..."}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskCreate","input":{"subject":"criar Money"}}]}}
{"type":"user","tool_use_result":{"task":{"id":"1","subject":"criar Money"}}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"TaskUpdate","input":{"taskId":"1","status":"in_progress"}}]}}
{"type":"result","subtype":"success","is_error":false}
STREAM

  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/live2.tsv" 7 1 phase-07.md < "$d/stream2.jsonl" > /dev/null
  )
  assert_contains "$d/live2.tsv" "$(printf 'LIVE\t1\trunning')" "a lista do agente sobrepoe a inferencia"
fi

# ---------------------------------------------------------------------------
# 31. REGRESSAO: task do MEIO que nao cita arquivo nenhum. Caso real — "adicionar
#     as operacoes plus/minus/times a App\Money" acontece dentro do arquivo da
#     task anterior. Ela nao pode ficar pendente ate o fim da fase e depois
#     saltar direto para concluida, como se nunca tivesse rodado.
# ---------------------------------------------------------------------------
if case_enabled task-fallback-middle; then
  header "31. task do meio sem arquivo proprio nao fica para tras"
  d="$TMP/task-fallback-middle"
  mkdir -p "$d/.phases"

  cat > "$d/.phases/phase-09.md" <<'PH'
## Phase 9: Money

- [ ] **Task:** criar `src/Money.php` com a classe `App\Money`
- [ ] **Task:** adicionar as operações `plus`, `minus` e `times` a `App\Money`
- [ ] **Task:** criar `tests/MoneyTest.php` cobrindo `App\Money`
PH

  # O agente escreveu 2 arquivos para 3 tasks — exatamente o run real.
  cat > "$d/stream.jsonl" <<'STREAM'
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/src/Money.php","content":"..."}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/tests/MoneyTest.php","content":"..."}}]}}
{"type":"result","subtype":"success","is_error":false}
STREAM

  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/live.tsv" 9 1 phase-09.md < "$d/stream.jsonl" > /dev/null
  )

  assert_contains "$d/live.tsv" "$(printf 'LIVE\t1\tdone')" "task 1 concluida"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t2\tdone')" "task 2 (sem arquivo proprio) NAO ficou pendente"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t3\trunning')" "task 3 em execucao"
fi

# ---------------------------------------------------------------------------
# 32. A barra de tasks mede o run inteiro, nao so a fase corrente.
# ---------------------------------------------------------------------------
if case_enabled watch-task-total; then
  header "32. barra de tasks conta todas as fases"
  d=$(new_case watch-task-total)
  run_ralph "$d" ok --engine claude --test-cmd "$d/test.sh" > /dev/null
  # fixture: fase 1 com 2 tasks + fase 2 com 1 task = 3 no total
  RALPH_WATCH_COLS=110 "$ROOT/scripts/ralph-watch.sh" --once --no-color "$d/repo" > "$d/panel.txt" 2>&1
  assert_contains "$d/panel.txt" "Tasks  3/3" "total soma as tasks de todas as fases"
  assert_contains "$d/panel.txt" "Fases  2/2" "total de fases"
fi

# ---------------------------------------------------------------------------
# 33. Plano grande: o painel cabe na altura do terminal, o topo NAO some e a
#     janela da tabela segue a fase corrente.
#     Estado sintetico: o painel e um leitor puro, entao basta escrever o TSV.
# ---------------------------------------------------------------------------
if case_enabled watch-scroll; then
  header "33. janela rolante mantem o cabecalho e segue a fase corrente"
  d="$TMP/watch-scroll"
  mkdir -p "$d/repo/.phases/state"
  {
    printf 'META\tproject\tbig\n'
    printf 'META\tengine\tclaude\n'
    printf 'META\tstatus\trunning\n'
    printf 'META\tstarted\t%s\n' "$(date +%s)"
    printf 'META\trun\ttest-run\n'
    printf 'META\tpid\t1\n'
    printf 'META\tphase_cur\t8\n'
    for p in $(seq 1 12); do
      st=pending; gates="pending pending pending pending"
      [ "$p" -lt 8 ] && { st=done; gates="pass pass pass pass"; }
      [ "$p" -eq 8 ] && { st=running; gates="pass pass run pending"; }
      printf 'PHASE\t%s\t%s\t1\t%s\tFase numero %s\n' "$p" "$st" "$gates" "$p"
      for t in $(seq 1 4); do
        tst=pending
        [ "$p" -lt 8 ] && tst=done
        printf 'TASK\t%s\t%s\t%s\tTask %s da fase %s\n' "$p" "$t" "$tst" "$t" "$p"
      done
    done
  } > "$d/repo/.phases/state/run.tsv"

  RALPH_WATCH_COLS=110 RALPH_WATCH_LINES=30 \
    "$ROOT/scripts/ralph-watch.sh" --once --no-color "$d/repo" > "$d/panel.txt" 2>&1

  lines=$(wc -l < "$d/panel.txt")
  if [ "$lines" -le 30 ]; then ok "painel cabe em 30 linhas ($lines)"
  else bad "painel estourou a altura ($lines linhas para 30)"; fi

  assert_contains "$d/panel.txt" "RALPH" "cabecalho continua visivel"
  assert_contains "$d/panel.txt" "Fases  7/12" "barra de progresso continua visivel"
  assert_contains "$d/panel.txt" "Fase numero 8" "fase corrente dentro da janela"
  assert_contains "$d/panel.txt" "acima" "rodape indica o que ficou fora"
  assert_not_contains "$d/panel.txt" "Fase numero 1 " "fase distante ficou fora da janela"

  # sem altura fixada, --once segue sendo dump completo (contrato dos scripts)
  RALPH_WATCH_COLS=110 "$ROOT/scripts/ralph-watch.sh" --once --no-color "$d/repo" > "$d/full.txt" 2>&1
  assert_contains "$d/full.txt" "Fase numero 1 " "dump completo mantem a primeira fase"
  assert_contains "$d/full.txt" "Fase numero 12" "dump completo mantem a ultima fase"

  # plano curto: sem corte, sem rodape de rolagem
  RALPH_WATCH_COLS=110 RALPH_WATCH_LINES=80 \
    "$ROOT/scripts/ralph-watch.sh" --once --no-color "$d/repo" > "$d/tall.txt" 2>&1
  assert_contains "$d/tall.txt" "Fase numero 1 " "terminal alto mostra tudo"
  assert_not_contains "$d/tall.txt" "acima ·" "sem rodape de rolagem quando tudo cabe"
fi

# ---------------------------------------------------------------------------
# 34. A linha em execucao fica realcada de ponta a ponta.
#     \033[0m zera tambem o fundo: sem reinjetar o realce depois de cada reset,
#     o destaque pintava so o primeiro separador e sumia na pratica.
# ---------------------------------------------------------------------------
if case_enabled watch-hilite; then
  header "34. realce da linha em execucao cobre a linha inteira"
  d="$TMP/watch-hilite"
  mkdir -p "$d/repo/.phases/state"
  {
    printf 'META\tproject\thl\n'
    printf 'META\tstatus\trunning\n'
    printf 'META\tstarted\t%s\n' "$(date +%s)"
    printf 'META\tphase_cur\t2\n'
    printf 'PHASE\t1\tdone\t1\tpass pass pass pass\tFase pronta\n'
    printf 'TASK\t1\t1\tdone\tTask pronta\n'
    printf 'PHASE\t2\trunning\t1\tpass pass run pending\tFase viva\n'
    printf 'TASK\t2\t1\tdone\tTask pronta da fase viva\n'
    printf 'TASK\t2\t2\trunning\tTask em execucao agora\n'
    printf 'PHASE\t3\tpending\t0\tpending pending pending pending\tFase futura\n'
  } > "$d/repo/.phases/state/run.tsv"

  RALPH_WATCH_COLS=110 "$ROOT/scripts/ralph-watch.sh" --once --color "$d/repo" > "$d/color.txt" 2>&1

  # Cada reset dentro da linha e seguido de um novo realce; o unico reset sem
  # realce depois e o do fim da linha. Logo: #realces == #resets.
  # tail -1: "Fase viva" tambem aparece no painel TRABALHO ATUAL, acima da
  # tabela — a linha que interessa e a ultima.
  hl_balanced() { # <trecho da linha> -> "resets realces"
    grep -a "$1" "$d/color.txt" | tail -1 \
      | awk 'BEGIN{esc=sprintf("%c",27)}
             { r=gsub(esc"\\[0m",""); h=gsub(esc"\\[48;5;53m",""); print r" "h }'
  }

  assert_eq "$(echo "$(hl_balanced 'Fase viva')" | cut -d' ' -f1)" \
            "$(echo "$(hl_balanced 'Fase viva')" | cut -d' ' -f2)" \
            "fase em execucao: realce reaplicado apos cada reset"
  assert_eq "$(echo "$(hl_balanced 'Task em execucao agora')" | cut -d' ' -f1)" \
            "$(echo "$(hl_balanced 'Task em execucao agora')" | cut -d' ' -f2)" \
            "task em execucao: realce reaplicado apos cada reset"

  # o realce nao vaza para as linhas paradas
  assert_eq "0" "$(echo "$(hl_balanced 'Fase futura')" | cut -d' ' -f2)" \
            "linha pendente sem realce"
  assert_eq "0" "$(echo "$(hl_balanced 'Task pronta da fase viva')" | cut -d' ' -f2)" \
            "task concluida sem realce"

  # mais de um caractere realcado: o bug antigo pintava so o separador inicial
  wide=$(grep -a "Task em execucao agora" "$d/color.txt" | tail -1 \
    | awk 'BEGIN{esc=sprintf("%c",27)} { print gsub(esc"\\[48;5;53m","") }')
  if [ "${wide:-0}" -ge 4 ]; then ok "realce atravessa as colunas da linha ($wide trechos)"
  else bad "realce cobriu poucos trechos da linha (${wide:-0})"; fi
fi

# ---------------------------------------------------------------------------
# 35. REGRESSAO (run real): sessao headless sem NENHUMA ferramenta de lista de
#     tarefas — o agente tenta carregar TaskCreate/TodoWrite com ToolSearch e
#     elas nao existem. O progresso tem que sair dos arquivos que a propria
#     task declara em "Arquivos:", senao a fase inteira fica "Pendente" e so
#     muda no gate 3.
# ---------------------------------------------------------------------------
if case_enabled live-declared-files; then
  header "35. progresso pelos arquivos declarados, sem lista de tarefas"
  d="$TMP/live-declared-files"
  mkdir -p "$d/.phases"

  cat > "$d/.phases/phase-02.md" <<'PH'
## Phase 2: Schema, model e escrita

Espelhar `app/Models/ProductFiscalSetting.php` e `app/Services/Catalog/SaveProductFiscalSettingsService.php`.

- [ ] T03 — Migração `service_fiscal_settings` (aditiva)
      Arquivos: `database/migrations/tenant/2026_08_15_120000_create_service_fiscal_settings_table.php`
      Mudança: `iss_rate` `decimal(5,2)` como em `services.iss_rate`
- [ ] T04 — Model `ServiceFiscalSetting`, factory e relação
      Arquivos: `app/Models/ServiceFiscalSetting.php`, `database/factories/ServiceFiscalSettingFactory.php`
      Mudança: espelha `app/Models/ProductFiscalSetting.php`
- [ ] T05 — `SaveServiceFiscalSettingsService`
      Arquivos: `app/Services/Catalog/SaveServiceFiscalSettingsService.php`
- [ ] T06 — Testes
      Arquivos: `tests/Feature/Catalog/ServiceFiscalSettingsTest.php`
PH

  # Stream do run real: ToolSearch nao acha lista de tarefas; so Read/Edit/Write.
  cat > "$d/stream.jsonl" <<'STREAM'
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"ToolSearch","input":{"query":"select:TaskCreate,TaskUpdate"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"ToolSearch","input":{"query":"select:TodoWrite"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/repo/app/Models/ProductFiscalSetting.php"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/database/migrations/tenant/2026_08_15_120000_create_service_fiscal_settings_table.php","content":"..."}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/app/Models/ServiceFiscalSetting.php","content":"..."}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/app/Services/Catalog/SaveServiceFiscalSettingsService.php","content":"..."}}]}}
STREAM

  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/live.tsv" 2 1 phase-02.md < "$d/stream.jsonl" > /dev/null
  )

  assert_contains "$d/live.tsv" "$(printf 'LIVE\t1\tdone')" "task 1 (migração) concluida"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t2\tdone')" "task 2 (model) concluida"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t3\trunning')" "task 3 (service) em execucao"
  assert_not_contains "$d/live.tsv" "$(printf 'LIVE\t4\tdone')" "task 4 (testes) ainda nao concluida"

  # o Read do arquivo-espelho citado no preambulo nao pode empurrar o progresso
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    head -3 "$d/stream.jsonl" | stream_watch "$d/early.tsv" 2 1 phase-02.md > /dev/null
  )
  assert_contains "$d/early.tsv" "$(printf 'LIVE\t1\trunning')" "antes da 1a escrita: task 1 em execucao"
  assert_not_contains "$d/early.tsv" "$(printf 'LIVE\t2\t')" "leitura de arquivo-espelho nao promove task"
fi

# ---------------------------------------------------------------------------
# 36. Protocolo textual: o agente anuncia a task em linhas RALPH-TASK. Nao
#     depende de ferramenta nenhuma, entao funciona em sessao headless — e tem
#     precedencia sobre o palpite baseado em arquivo.
# ---------------------------------------------------------------------------
if case_enabled live-markers; then
  header "36. marcadores RALPH-TASK comandam o progresso"
  d="$TMP/live-markers"
  mkdir -p "$d/.phases"

  cat > "$d/.phases/phase-03.md" <<'PH'
## Phase 3: API

- [ ] T01 — Endpoint de leitura
      Arquivos: `app/Http/Controllers/ReadController.php`
- [ ] T02 — Endpoint de escrita
      Arquivos: `app/Http/Controllers/WriteController.php`
- [ ] T03 — Testes de contrato
      Arquivos: `tests/Feature/ApiContractTest.php`
PH

  cat > "$d/stream.jsonl" <<'STREAM'
{"type":"assistant","message":{"content":[{"type":"text","text":"Vou começar.\n\nRALPH-TASK 1 START"}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/repo/app/Http/Controllers/ReadController.php","content":"..."}}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"RALPH-TASK 1 DONE"}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"RALPH-TASK 2 START"}]}}
STREAM

  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/live.tsv" 3 1 phase-03.md < "$d/stream.jsonl" > /dev/null
  )

  assert_contains "$d/live.tsv" "$(printf 'LIVE\t1\tdone')" "task 1 fechada pelo marcador DONE"
  assert_contains "$d/live.tsv" "$(printf 'LIVE\t2\trunning')" "task 2 aberta pelo marcador START"
  assert_not_contains "$d/live.tsv" "$(printf 'LIVE\t3\t')" "task 3 intocada"

  # marcador de START pula tasks: as anteriores contam como feitas
  cat > "$d/jump.jsonl" <<'STREAM'
{"type":"assistant","message":{"content":[{"type":"text","text":"RALPH-TASK 3 START"}]}}
STREAM
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/jump.tsv" 3 1 phase-03.md < "$d/jump.jsonl" > /dev/null
  )
  assert_contains "$d/jump.tsv" "$(printf 'LIVE\t2\tdone')" "START da task 3 fecha as anteriores"
  assert_contains "$d/jump.tsv" "$(printf 'LIVE\t3\trunning')" "task 3 em execucao"

  # o texto do PROMPT usa <n> literal: nunca pode virar um marcador
  cat > "$d/prompt.jsonl" <<'STREAM'
{"type":"user","message":{"content":"    RALPH-TASK <n> START     antes de comecar o item n"}}
STREAM
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/prompt.tsv" 3 1 phase-03.md < "$d/prompt.jsonl" > /dev/null
  )
  assert_contains "$d/prompt.tsv" "$(printf 'LIVE\t1\trunning')" "eco do prompt nao move o progresso"
  assert_not_contains "$d/prompt.tsv" "$(printf 'LIVE\t2\t')" "eco do prompt nao cria tasks"
fi

# ---------------------------------------------------------------------------
# 37. REGRESSAO do desenho: o quadro nunca pode rolar a tela nem deixar pedaco
#     do quadro anterior por baixo do novo.
#
#     Os dois defeitos eram um mecanismo em cadeia. Primeiro o quadro estourava
#     a altura (o piso de 3 linhas de tabela mantinha 20 linhas de painel mesmo
#     numa tela de 12) e o terminal ROLAVA. Dali em diante o \033[H escrevia numa
#     tela deslocada, e como o \033[J so limpa do fim do quadro para baixo, as
#     tres linhas em branco do cabecalho e o "RALPH" — curto — nao apagavam o que
#     havia embaixo: o topo ficava com um "RALPHks 19/32", metade quadro novo e
#     metade quadro velho, ate alguem redimensionar a janela.
# ---------------------------------------------------------------------------
if case_enabled watch-frame; then
  header "37. o quadro respeita a altura da tela e limpa cada linha"
  WATCH="$ROOT/scripts/ralph-watch.sh"

  # -- unidade: clamp_lines nunca devolve mais linhas do que o teto ------------
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY RALPH_WATCH_COLS=110
    # shellcheck disable=SC1090
    source "$WATCH" 2>/dev/null
    out=""
    clamp_lines out "$(printf 'a\nb\nc\nd\ne')" 3
    printf '%s' "$out" > "$TMP/clamp3.txt"
    clamp_lines out "$(printf 'a\nb')" 9
    printf '%s' "$out" > "$TMP/clamp9.txt"
  )
  n=$(wc -l < "$TMP/clamp3.txt")
  # 3 linhas sem \n final = 2 quebras: e o que ocupa exatamente 3 linhas da tela
  if [ "$n" -eq 2 ]; then ok "clamp_lines corta no teto de linhas"
  else bad "clamp_lines devolveu $n quebras, esperado 2"; fi
  assert_contains "$TMP/clamp3.txt" "c" "clamp_lines mantem as linhas de cima"
  assert_not_contains "$TMP/clamp3.txt" "d" "clamp_lines descarta o excedente"
  assert_contains "$TMP/clamp9.txt" "b" "clamp_lines nao mexe no que ja cabe"

  # -- integracao: painel real num terminal baixo -----------------------------
  # tmux e o unico jeito de ver a tela como o terminal a monta (rolagem inclusa).
  # Ausencia nao falha o check, mesma politica do shellcheck no check-shell.sh.
  if command -v tmux > /dev/null 2>&1; then
    d="$TMP/watch-frame"
    mkdir -p "$d/repo/.phases/state"
    {
      printf 'META\tproject\tframe\n'
      printf 'META\tengine\tclaude\n'
      printf 'META\tstatus\trunning\n'
      printf 'META\tstarted\t%s\n' "$(date +%s)"
      printf 'META\trun\tframe-run\n'
      printf 'META\tpid\t1\n'
      printf 'META\tphase_cur\t1\n'
      for p in $(seq 1 10); do
        printf 'PHASE\t%s\trunning\t1\tpass pass run pending\tFase numero %s\n' "$p" "$p"
        for t in $(seq 1 3); do
          printf 'TASK\t%s\t%s\tpending\tTask %s da fase %s\n' "$p" "$t" "$t" "$p"
        done
      done
    } > "$d/repo/.phases/state/run.tsv"

    # --embedded desenha na tela normal, sem tela alternativa: e o modo do
    # --dashboard e o unico onde o pane guarda o que foi realmente desenhado.
    tmux kill-session -t ralph-frame-test 2>/dev/null || true
    tmux new-session -d -s ralph-frame-test -x 120 -y 16 \
      "bash '$WATCH' --embedded --interval 1 '$d/repo'" 2>/dev/null || true
    sleep 4
    tmux capture-pane -p -t ralph-frame-test > "$d/pane.txt" 2>/dev/null || true
    tmux kill-session -t ralph-frame-test 2>/dev/null || true

    # O topo do painel tem de estar no topo da TELA. Rolagem empurra o "RALPH"
    # para fora e a primeira linha passa a ser um trecho do meio do quadro.
    if [ -s "$d/pane.txt" ]; then
      head_txt=$(head -3 "$d/pane.txt")
      if printf '%s' "$head_txt" | grep -q 'RALPH'; then
        ok "tela baixa: o topo do painel nao rolou para fora"
      else
        bad "tela baixa: o topo rolou (primeiras linhas: $(head -1 "$d/pane.txt" | cut -c1-40))"
      fi
      lines=$(grep -c '' "$d/pane.txt")
      if [ "$lines" -le 16 ]; then ok "tela baixa: painel dentro das 16 linhas ($lines)"
      else bad "tela baixa: painel ocupou $lines linhas de 16"; fi
    else
      ok "tmux nao devolveu pane (ambiente sem tty) — integracao pulada"
    fi
  else
    ok "tmux ausente — integracao do quadro pulada"
  fi
fi

# ---------------------------------------------------------------------------
# 32. Perfil universal: os prompts de implementacao, correcao e verificacao
#     orientam todas as engines sem impor PHP, Joomla ou outra stack.
# ---------------------------------------------------------------------------
if case_enabled universal-style-profile; then
  header "32. perfil universal chega a todos os prompts"
  d=$(new_case universal-style-profile)
  rc=$(run_ralph "$d" verify-incomplete-once --engine claude --test-cmd "$d/test.sh" --max-cycles 2)
  assert_eq 0 "$rc" "exit 0 apos a correcao"

  impl_prompt="$d/repo/.phases/prompts/phase-01.cycle-1.txt"
  fix_prompt="$d/repo/.phases/prompts/phase-01.cycle-2.txt"
  verify_prompt="$d/repo/.phases/prompts/phase-01.verify-1.txt"

  assert_contains "$impl_prompt" "documentacao oficial" "implementacao consulta documentacao oficial"
  assert_contains "$impl_prompt" "condicoes curtas e legiveis" "implementacao recebe regra de legibilidade"
  assert_contains "$fix_prompt" "Nunca imponha convencoes de outra stack" "correcao preserva agnosticismo de stack"
  assert_contains "$verify_prompt" "Nao imponha sintaxe ou convencoes" "verificacao respeita a stack do projeto"
  assert_not_contains "$impl_prompt" "Formato PHP" "prompt nao impoe formato PHP"
  assert_not_contains "$impl_prompt" "Query Builder" "prompt nao impoe API de banco"
  assert_not_contains "$impl_prompt" "Joomla" "prompt nao impoe convencao Joomla"
fi

# ---------------------------------------------------------------------------
# 38. Selecao granular de fases (--phases)
# ---------------------------------------------------------------------------
if case_enabled phases-select; then
  header "38. --phases executa apenas as fases selecionadas"
  d=$(new_case phases-select)
  rc=$(run_ralph "$d" ok --engine codex --phases 2 --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0 com --phases 2"
  assert_eq 1 "$(cat "$d/state/impl_calls")" "apenas 1 fase implementada"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'PHASE\t1\tskipped')" "fase 1 marcada como skipped"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'PHASE\t2\tdone')" "fase 2 marcada como done"
  assert_not_contains "$d/repo/.phases/.progress" "phase-01.md" "phase-01 nao registrada como feita"
  assert_contains "$d/repo/.phases/.progress" "phase-02.md" "phase-02 registrada como feita"
fi

# ---------------------------------------------------------------------------
# 39. Fila multi-engine com failover automatico (antigravity -> codex)
# ---------------------------------------------------------------------------
if case_enabled cross-engine-failover; then
  header "39. failover cross-engine na fila de prioridade"
  d=$(new_case cross-engine-failover)
  rc=$(run_ralph "$d" limit-generic --phases 1 --model-queue antigravity:agy-top,codex:gpt-6.2-sol --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "exit 0 apos failover cross-engine sem consumir ciclo"
  assert_contains "$d/out.log" "Limite de uso atingido em antigravity:agy-top" "limite no antigravity detectado"
  assert_contains "$d/out.log" "Continuando a mesma fase com codex:gpt-6.2-sol" "failover automatico para codex"
  assert_contains "$d/state/engine_model_history" "agy:agy-top" "primeira tentativa usou antigravity"
  assert_contains "$d/state/engine_model_history" "codex:gpt-6.2-sol" "failover executou codex"
  assert_contains "$d/state/verify_model_history" "codex:gpt-6.2-sol" "verificador seguiu a fila disponivel"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'META\tfailovers\t1')" "contador de failovers atualizado"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'META\tengine\tcodex')" "estado reflete a engine ativa apos failover"
fi

# ---------------------------------------------------------------------------
# 40. Instalacao multi-engine grava config/harness.json
# ---------------------------------------------------------------------------
if case_enabled install-multi-engine; then
  header "40. install-platform.sh registra multiplas engines"
  d="$TMP/install-multi-engine"
  mkdir -p "$d/bin" "$d/target"
  cat > "$d/bin/codex" <<'CLI'
#!/usr/bin/env bash
echo "codex 1.0.0"
CLI
  cat > "$d/bin/agy" <<'CLI'
#!/usr/bin/env bash
echo "agy 1.0.0"
CLI
  chmod +x "$d/bin/codex" "$d/bin/agy"

  PATH="$d/bin:$PATH" "$ROOT/scripts/install-platform.sh" \
    --platform codex,antigravity --scope project --root "$d/target" > "$d/install.log" 2>&1
  assert_eq 0 "$?" "instalacao multi-engine retornou 0"
  assert_contains "$d/target/config/harness.json" '"codex"' "config/harness.json inclui codex"
  assert_contains "$d/target/config/harness.json" '"antigravity"' "config/harness.json inclui antigravity"
  test -s "$d/target/.agents/skills/plan/SKILL.md" && ok "skills instalados no projeto" || bad "skills instalados no projeto"
  test -x "$d/target/scripts/ralph.sh" && ok "ralph.sh instalado no projeto" || bad "ralph.sh instalado no projeto"
fi

# ---------------------------------------------------------------------------
# 41. Chamada padrao do ralph.sh (sem flags CLI) delega para ralph-web.sh
# ---------------------------------------------------------------------------
if case_enabled ralph-web-default; then
  header "41. ralph.sh sem flags CLI abre o painel web por padrao"
  d="$TMP/ralph-web-default"
  mkdir -p "$d/scripts"
  cp "$RALPH" "$d/scripts/ralph.sh"
  chmod +x "$d/scripts/ralph.sh"
  cat > "$d/scripts/ralph-web.sh" <<'WEB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$(dirname "$0")/web_called_with.txt"
WEB
  chmod +x "$d/scripts/ralph-web.sh"
  (cd "$d" && bash "$d/scripts/ralph.sh" --no-open .spec/init/project-phases.md)
  assert_eq 0 "$?" "ralph.sh delegou sem erro"
  assert_contains "$d/scripts/web_called_with.txt" "--no-open --input .spec/init/project-phases.md" "repassou flags e input para ralph-web.sh"
fi

# ---------------------------------------------------------------------------
# 42. Variavel RALPH_MODEL_QUEUE ativa modo headless sem abrir painel web
# ---------------------------------------------------------------------------
if case_enabled env-model-queue-headless; then
  header "42. RALPH_MODEL_QUEUE ativa execucao headless sem flags CLI"
  d=$(new_case env-model-queue-headless)
  rc=$(RALPH_MODEL_QUEUE="codex:gpt-6.2-sol" run_ralph "$d" ok --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "exit 0 com RALPH_MODEL_QUEUE via ambiente"
  assert_contains "$d/state/engine_model_history" "codex:gpt-6.2-sol" "modelo da env chegou a execucao"
fi

# ---------------------------------------------------------------------------
# 43. harness.sh configure preserva engines/queues e harness.sh run roda headless
# ---------------------------------------------------------------------------
if case_enabled harness-preserve-config; then
  header "43. harness.sh preserva config/harness.json e executa headless"
  d=$(new_case harness-preserve-config)
  mkdir -p "$d/repo/config" "$d/repo/scripts/engines"
  cp "$RALPH" "$d/repo/scripts/ralph.sh"
  cp "$ROOT/scripts/harness.sh" "$d/repo/scripts/harness.sh"
  cp "$ROOT/scripts/engines/"*.sh "$d/repo/scripts/engines/"
  chmod +x "$d/repo/scripts/ralph.sh" "$d/repo/scripts/harness.sh" "$d/repo/scripts/engines/"*.sh

  cat > "$d/repo/config/harness.json" <<'JSON'
{
  "engines": ["codex", "antigravity"],
  "models": {
    "implementation": "",
    "verification": "",
    "priority_queue": ["codex:gpt-6.2-sol"],
    "verify_queue": []
  },
  "limits": {
    "implementation_minutes": 30,
    "verification_minutes": 5,
    "idle_warning_minutes": 5
  }
}
JSON

  (cd "$d/repo" && printf '\n\n\n\n' | bash "$d/repo/scripts/harness.sh" configure > /dev/null)
  assert_contains "$d/repo/config/harness.json" '"codex"' "configure preservou engines"
  assert_contains "$d/repo/config/harness.json" '"codex:gpt-6.2-sol"' "configure preservou priority_queue"

  rc=0
  (
    cd "$d/repo" || exit 1
    env -u RALPH_TEST_CMD -u RALPH_MAX_CYCLES \
    PATH="$d/bin:$PATH" MOCK_STATE="$d/state" MOCK_SCENARIO="ok" MOCK_TEST_CMD="$d/test.sh" \
      bash "$d/repo/scripts/harness.sh" run --test-cmd "$d/test.sh" > "$d/out.log" 2>&1
  ) || rc=$?
  assert_eq 0 "$rc" "harness.sh run executou headless e retornou 0"
  assert_contains "$d/state/engine_model_history" "codex:gpt-6.2-sol" "harness.sh run usou priority_queue salva"
fi

# ---------------------------------------------------------------------------
# 44. Feature em diretorio gera mesmo input_hash com caminho absoluto ou relativo
# ---------------------------------------------------------------------------
if case_enabled feature-dir-hash-parity; then
  header "44. diretorio de feature gera mesmo hash absoluto e relativo"
  d=$(new_case feature-dir-hash-parity)
  mkdir -p "$d/repo/.spec/features/f1/phases/01-base"
  cat > "$d/repo/.spec/features/f1/phases/01-base/PHASES.md" <<'PH'
## Phase 1: Base

- [ ] **Task:** cria arquivo
PH
  rc=$(run_ralph "$d" ok --engine codex --test-cmd "$d/test.sh" "$d/repo/.spec/features/f1")
  assert_eq 0 "$rc" "exit 0 com caminho absoluto do diretorio de feature"
  rc2=$(run_ralph "$d" ok --engine codex --test-cmd "$d/test.sh" ".spec/features/f1")
  assert_eq 0 "$rc2" "exit 0 na segunda execucao com caminho relativo"
  assert_eq 1 "$(cat "$d/state/impl_calls")" "segunda execucao reaproveitou o mesmo .progress (sem reimplementar)"
fi

# ---------------------------------------------------------------------------
# 45. Codex usa --json, -c approval_policy="never", --output-last-message e
#     valida Gate 0 (turn.failed, log vazio, ausencia de turn.completed)
# ---------------------------------------------------------------------------
if case_enabled codex-gate0; then
  header "45. Codex Gate 0 rejeita turn.failed, log vazio e ausencia de turn.completed"
  d=$(new_case codex-args)
  rc=$(run_ralph "$d" ok --engine codex --phases 1 --test-cmd "$d/test.sh")
  assert_eq 0 "$rc" "Codex com turn.completed retorna 0"
  assert_contains "$d/state/codex_impl_args" "--json" "Codex impl usa --json"
  assert_contains "$d/state/codex_impl_args" 'approval_policy="never"' "Codex impl fixa approval_policy=never"
  assert_contains "$d/state/codex_verify_args" "--output-last-message" "Codex verify usa --output-last-message"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'META\tsteps\t1')" "run.tsv absorve contagem de passos do Codex"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'META\tedits\t1')" "run.tsv absorve contagem de edicoes do Codex"
  assert_contains "$d/repo/.phases/state/run.tsv" "$(printf 'META\ttokens_cycle\t1500')" "run.tsv absorve tokens do ciclo do Codex"

  d=$(new_case codex-turn-failed)
  rc=$(run_ralph "$d" codex-turn-failed --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "Codex com turn.failed e exit 0 falha no Gate 0"
  assert_contains "$d/out.log" "turn.failed: stream aborted unexpectedly" "causa do turn.failed registrada"
  test -f "$d/state/verify_calls" && bad "turn.failed nao queima Gate 3" || ok "turn.failed nao queima Gate 3"

  d=$(new_case codex-empty)
  rc=$(run_ralph "$d" codex-empty --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "Codex com log vazio falha no Gate 0"
  assert_contains "$d/out.log" "sem emitir nenhuma saida" "log vazio reportado no Gate 0"
  test -f "$d/state/verify_calls" && bad "log vazio nao queima Gate 3" || ok "log vazio nao queima Gate 3"

  d=$(new_case codex-no-complete)
  rc=$(run_ralph "$d" codex-no-complete --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "Codex sem turn.completed falha no Gate 0"
  assert_contains "$d/out.log" "sem publicar o evento turn.completed" "ausencia de turn.completed reportada"

  d=$(new_case codex-reconnect-ok)
  rc=$(run_ralph "$d" codex-reconnect-ok --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "Codex com Reconnecting transitorio seguido de turn.completed passa"
fi

# ---------------------------------------------------------------------------
# 46. Codex stream_watch extrai passos, edicoes, tokens e RALPH-TASK
# ---------------------------------------------------------------------------
if case_enabled codex-stream; then
  header "46. stream_watch interpreta eventos JSONL do Codex (passos, edicoes e tokens)"
  d="$TMP/codex-stream"
  mkdir -p "$d/.phases"
  cat > "$d/.phases/phase-01.md" <<'PH'
## Phase 1: Codex Stream

- [ ] **Task:** cria formulario
      Arquivos: `app/Forms/MainForm.php`
- [ ] **Task:** cria teste
      Arquivos: `tests/MainFormTest.php`
PH

  cat > "$d/codex.jsonl" <<'STREAM'
{"type":"thread.started","thread_id":"t1"}
{"type":"turn.started"}
{"type":"item.started","item":{"id":"i1","type":"command_execution","command":"bash -lc ls","status":"in_progress"}}
{"type":"item.completed","item":{"id":"i1","type":"command_execution","command":"bash -lc ls","aggregated_output":"RALPH-TASK 2 DONE\n","exit_code":0,"status":"completed"}}
{"type":"item.completed","item":{"id":"i2","type":"file_change","changes":[{"path":"app/Forms/MainForm.php","kind":"add"}],"status":"completed"}}
{"type":"item.completed","item":{"id":"i3","type":"agent_message","text":"RALPH-TASK 1 START\nRALPH-TASK 1 DONE\nRALPH-TASK 2 START"}}
{"type":"turn.completed","usage":{"input_tokens":24000,"cached_input_tokens":20000,"output_tokens":500}}
STREAM
  (
    RALPH_LIB_ONLY=1
    export RALPH_LIB_ONLY
    # shellcheck disable=SC1090
    source "$RALPH" 2>/dev/null
    set +e
    PHASES_DIR="$d/.phases"
    stream_watch "$d/codex.tsv" 1 1 phase-01.md < "$d/codex.jsonl" > /dev/null
  )
  assert_contains "$d/codex.tsv" "$(printf 'STEPS\t2')" "contou 2 passos sem duplicar item.started/completed"
  assert_contains "$d/codex.tsv" "$(printf 'EDITS\t1')" "contou 1 edicao de arquivo"
  assert_contains "$d/codex.tsv" "$(printf 'TOKENS\t24500\t24000\t500\t20000')" "registrou tokens do turn.completed"
  assert_contains "$d/codex.tsv" "$(printf 'LIVE\t1\tdone')" "marcador RALPH-TASK 1 DONE aplicado"
  assert_contains "$d/codex.tsv" "$(printf 'LIVE\t2\trunning')" "saida de command_execution nao promoveu task 2 para done"
fi

# ---------------------------------------------------------------------------
# 47. Gate 3 preserva motivo completo de INCOMPLETE no prompt de correcao e
#     em META[last_error], tolera markdown e prefere .last no Codex
# ---------------------------------------------------------------------------
if case_enabled verify-detail-and-format; then
  header "47. Gate 3 preserva motivo completo, aceita markdown e usa .last"
  d=$(new_case verify-detail)
  rc=$(run_ralph "$d" verify-incomplete-once --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 2)
  assert_eq 0 "$rc" "exit 0 apos correcao com motivo completo"
  assert_contains "$d/repo/.phases/prompts/phase-01.cycle-2.txt" "TASK 1: INCOMPLETE — o arquivo nao foi criado" "prompt de correcao recebeu o motivo completo da task"

  d=$(new_case verify-detail-error)
  rc=$(run_ralph "$d" verify-incomplete-once --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 1 "$rc" "exit 1 com 1 ciclo"
  assert_contains "$d/repo/.phases/state/run.tsv" "o arquivo nao foi criado" "META[last_error] preserva o motivo da task incompleta"

  d=$(new_case verify-markdown)
  rc=$(run_ralph "$d" verify-markdown --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "vereditos com markdown (- **TASK 1:** DONE) sao aceitos"

  d=$(new_case verify-last-clean)
  rc=$(run_ralph "$d" verify-last-clean --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "arquivo .last isola o veredito final do ruido de grep"
fi

# ---------------------------------------------------------------------------
# 48. Verificador em prosa (zero linhas TASK): repete apenas o Gate 3 em vez
#     de queimar novo ciclo de implementacao
# ---------------------------------------------------------------------------
if case_enabled verify-prose-retry; then
  header "48. Gate 3 em prosa repete apenas verificacao read-only"
  d=$(new_case verify-prose-once)
  rc=$(run_ralph "$d" verify-prose-once --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 3)
  assert_eq 0 "$rc" "recuperou na repeticao read-only do verificador"
  assert_eq 1 "$(cat "$d/state/impl_calls")" "nao abriu ciclo extra de implementacao"
  assert_eq 2 "$(cat "$d/state/verify_calls")" "executou 1 repeticao do verificador"

  d=$(new_case verify-prose-always)
  rc=$(run_ralph "$d" verify-prose-always --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 3)
  assert_eq 1 "$rc" "falhou operacionalmente sem queimar ciclos 2 e 3"
  assert_eq 1 "$(cat "$d/state/impl_calls")" "aborta sem reimplementar quando verificador falha em formato"
  assert_contains "$d/out.log" "BLOQUEADA" "marcou fase como bloqueada operacionalmente"
fi

# ---------------------------------------------------------------------------
# 49. Arvore inalterada apos Gate 3 vermelho pula verificador redundante e
#     circuito aberto evita queimar ciclo 3 com 0 edicoes consecutivas
# ---------------------------------------------------------------------------
if case_enabled zero-edit-circuit-breaker; then
  header "49. arvore inalterada pula Gate 3 redundante e circuito aberto para antes do ciclo 3"
  d=$(new_case zero-edit-cb)
  rc=$(run_ralph "$d" empty-diff --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 3)
  assert_eq 1 "$rc" "exit 1 com circuito aberto"
  assert_eq 2 "$(cat "$d/state/impl_calls")" "parou apos 2 ciclos sem edicao (nao queimou ciclo 3)"
  assert_eq 1 "$(cat "$d/state/verify_calls")" "nao repetiu Gate 3 sobre arvore identica"
  assert_contains "$d/out.log" "verificador pulado" "sinalizou skip do Gate 3 redundante"
  assert_contains "$d/out.log" "Circuito aberto" "sinalizou interrupcao por circuito aberto"
fi

# ---------------------------------------------------------------------------
# 50. 2 ciclos seguidos sem edicao em fila multi-engine aciona failover para
#     o proximo engine/modelo no ciclo 3
# ---------------------------------------------------------------------------
if case_enabled zero-edit-failover; then
  header "50. 2 ciclos sem edicao alternam para a proxima rota da fila"
  d=$(new_case zero-edit-failover)
  rc=$(run_ralph "$d" codex-stalls-claude-works --phases 1 --model-queue codex:gpt-6.2-sol,claude:sonnet --test-cmd "$d/test.sh" --max-cycles 3)
  assert_eq 0 "$rc" "exit 0 apos alternar do codex travado para claude"
  assert_contains "$d/out.log" "Alternando para claude:sonnet" "failover por stall registrado"
  assert_contains "$d/state/engine_model_history" "claude:sonnet" "ciclo 3 executou com a rota alternativa"
  assert_eq 3 "$(cat "$d/state/impl_calls")" "2 ciclos no codex + 1 ciclo no claude"
  assert_eq 2 "$(cat "$d/state/verify_calls")" "pulou verificacao redundante no ciclo 2 e verificou o ciclo 3"
fi

# ---------------------------------------------------------------------------
# 51. Erro de modelo indisponivel aciona failover imediato; erro fatal de
#     autenticacao aborta no ciclo 1 sem queimar ciclos 2 e 3
# ---------------------------------------------------------------------------
if case_enabled model-and-auth-errors; then
  header "51. modelo invalido aciona failover imediato e erro 401 aborta no ciclo 1"
  d=$(new_case model-failover)
  rc=$(run_ralph "$d" model-not-found-once --phases 1 --model-queue codex:modelo-ruim,claude:sonnet --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "failover por model_not_found nao consumiu ciclo"
  assert_contains "$d/out.log" "Modelo indisponivel em codex:modelo-ruim" "detectou erro de modelo"
  assert_contains "$d/state/engine_model_history" "claude:sonnet" "alternou imediatamente para claude:sonnet"

  d=$(new_case codex-hit-limit)
  rc=$(run_ralph "$d" codex-hit-usage-limit --phases 1 --model-queue codex:gpt-6.2-sol,claude:sonnet --test-cmd "$d/test.sh" --max-cycles 1)
  assert_eq 0 "$rc" "Codex 'hit your usage limit' acionou failover sem consumir ciclo"
  assert_contains "$d/out.log" "Limite de uso atingido em codex:gpt-6.2-sol" "padrao de limite Codex detectado"

  d=$(new_case fatal-auth)
  rc=$(run_ralph "$d" fatal-auth-error --engine codex --phases 1 --test-cmd "$d/test.sh" --max-cycles 3)
  assert_eq 1 "$rc" "exit 1 para erro 401"
  assert_eq 1 "$(cat "$d/state/impl_calls")" "nao queimou ciclos 2 e 3 em erro de autenticacao"
  assert_contains "$d/out.log" "BLOQUEADA" "abortou como erro operacional"
fi

# ---------------------------------------------------------------------------
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
if [ "$FAIL" -eq 0 ]; then
  echo -e "${GREEN}TODOS VERDES: $PASS asserts${NC}"
else
  echo -e "${RED}FALHAS: $FAIL${NC} / verdes: $PASS"
fi
exit $((FAIL > 0 ? 1 : 0))
