#!/usr/bin/env bash
# Adapter Ralph: OpenCode.

engine_binary() { printf '%s' 'opencode'; }
engine_install_hint() { printf '%s' 'https://opencode.ai/docs'; }
adapter_usage_pattern() { printf '%s' 'rate[_ ]limit|quota exceeded|insufficient[_ ]quota|usage[_ ]limit|too many requests|resource_exhausted'; }

adapter_run_engine_once() {
  local prompt_file="$1" log_file="$2" mode="$3" rc=0 quiet=0
  local -a limiter=()
  local timeout_bin=""
  if [ "${RALPH_SESSION_TIMEOUT_SECONDS:-0}" -gt 0 ] && timeout_bin=$(ralph_timeout_cmd 2>/dev/null || command -v timeout 2>/dev/null); then
    limiter=("$timeout_bin" "$RALPH_SESSION_TIMEOUT_SECONDS")
  fi
  if [[ "$mode" == "verify" ]]; then
    OPENCODE_CONFIG_CONTENT='{"permission":{"*":"deny","read":"allow","glob":"allow","grep":"allow"}}' \
      "${limiter[@]}" opencode run --format default "${ENGINE_MODEL_ARGS[@]}" < "$prompt_file" 2>&1 | tee "$log_file" || rc=$?
  else
    $DASHBOARD && quiet=1
    if "${limiter[@]}" opencode run --auto --format json "${ENGINE_MODEL_ARGS[@]}" < "$prompt_file" 2>&1 | tee "$log_file" \
         | stream_watch "$LIVE_STATE" "${RALPH_PHASE_NUM:-0}" "$quiet" "$CURRENT_PHASE_FILE"; then rc=0; else rc=$?; fi
  fi
  return "$rc"
}

adapter_gate0_validate() {
  local log_file="$1"
  if [ ! -s "$log_file" ]; then GATE_CAUSE="OpenCode terminou sem emitir nenhuma saida."; return 1; fi
  if grep -qE '^\{.*"type"[[:space:]]*:[[:space:]]*"error"' "$log_file"; then GATE_CAUSE="OpenCode publicou um evento de erro."; return 1; fi
  if ! grep -qE '^\{.*"type"[[:space:]]*:[[:space:]]*"step_finish"' "$log_file"; then GATE_CAUSE="OpenCode terminou sem publicar o evento step_finish."; return 1; fi
  return 0
}
