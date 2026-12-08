#!/usr/bin/env bash
# Adapter Ralph: Codex CLI.

engine_binary() { printf '%s' 'codex'; }
engine_install_hint() { printf '%s' 'npm install -g @openai/codex'; }
adapter_usage_pattern() {
  printf '%s' 'rate[_ ]limit|quota exceeded|insufficient[_ ]quota|usage[_ ]limit|hit your (session|usage|weekly|[0-9]+-hour) limit|too many requests|resource_exhausted|"api_error_status"[[:space:]]*:[[:space:]]*429'
}

# Executa uma sessao Codex CLI em modo impl (JSONL -> stream_watch) ou verify (read-only).
adapter_run_engine_once() {
  local prompt_file="$1" log_file="$2" mode="$3" rc=0 quiet=0
  local -a limiter=()
  local timeout_bin=""
  if [ "${RALPH_SESSION_TIMEOUT_SECONDS:-0}" -gt 0 ] && timeout_bin=$(ralph_timeout_cmd 2>/dev/null || command -v timeout 2>/dev/null); then
    limiter=("$timeout_bin" "$RALPH_SESSION_TIMEOUT_SECONDS")
  fi

  if [[ "$mode" == "verify" ]]; then
    local last_msg_file="${log_file}.last"
    rm -f "$last_msg_file"
    ${limiter[@]+"${limiter[@]}"} codex exec --sandbox read-only -c 'approval_policy="never"' \
      --output-last-message "$last_msg_file" \
      ${ENGINE_MODEL_ARGS[@]+"${ENGINE_MODEL_ARGS[@]}"} - < "$prompt_file" 2>&1 | tee "$log_file" || rc=$?
  else
    $DASHBOARD && quiet=1
    if ${limiter[@]+"${limiter[@]}"} codex exec --sandbox danger-full-access -c 'approval_policy="never"' --json \
         ${ENGINE_MODEL_ARGS[@]+"${ENGINE_MODEL_ARGS[@]}"} - < "$prompt_file" 2>&1 | tee "$log_file" \
         | stream_watch "$LIVE_STATE" "${RALPH_PHASE_NUM:-0}" "$quiet" "$CURRENT_PHASE_FILE"; then
      rc=0
    else
      rc=$?
    fi
  fi
  return "$rc"
}

# Valida o evento terminal do stream JSONL do Codex (exige turn.completed sem turn.failed).
adapter_gate0_validate() {
  local log_file="$1"
  if [ ! -s "$log_file" ]; then
    GATE_CAUSE="Codex terminou sem emitir nenhuma saida."
    return 1
  fi

  local failed_line err_msg
  failed_line=$(grep -E '^\{.*"type"[[:space:]]*:[[:space:]]*"turn\.failed"' "$log_file" | tail -n 1 || true)
  if [ -n "$failed_line" ]; then
    err_msg=$(json_text "$failed_line" message 2>/dev/null || true)
    GATE_CAUSE="Codex reportou turn.failed${err_msg:+: $err_msg}."
    return 1
  fi

  if grep -qE '^\{.*"type"[[:space:]]*:[[:space:]]*"turn\.completed"' "$log_file"; then
    return 0
  fi

  local fatal_err
  fatal_err=$(grep -E '^\{.*"type"[[:space:]]*:[[:space:]]*"error"' "$log_file" \
    | grep -viE '"message"[[:space:]]*:[[:space:]]*"Reconnecting' | tail -n 1 || true)
  if [ -n "$fatal_err" ]; then
    err_msg=$(json_text "$fatal_err" message 2>/dev/null || true)
    GATE_CAUSE="Codex publicou um evento de erro sem concluir o turno${err_msg:+: $err_msg}."
    return 1
  fi

  GATE_CAUSE="Codex terminou sem publicar o evento turn.completed."
  return 1
}
