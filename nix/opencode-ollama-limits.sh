# Runs OpenCode with each pulled Ollama model's served context as limit.context.
# OpenCode takes the model's native maximum from /api/show (often 256K-1M) and so never
# compacts before Ollama's real window fills. Served context, first found: the loaded
# runner (/api/ps), the model's num_ctx parameter, then OLLAMA_CONTEXT_LENGTH; never above
# the native maximum. Models with none of these keep OpenCode's value. Limits already in
# OPENCODE_CONFIG_CONTENT win. If Ollama is unreachable, OpenCode runs unchanged.
# Env: OLLAMA_URL (http://host:port), OLLAMA_DEFAULT_CONTEXT (may be empty), OPENCODE_BIN.

limits() {
  local ps m
  ps=$(curl -sf --max-time 3 "$OLLAMA_URL/api/ps") || ps='{}'
  curl -sf --max-time 3 "$OLLAMA_URL/api/tags" | jq -r '.models[].model' | while read -r m; do
    curl -sf --max-time 3 "$OLLAMA_URL/api/show" -d "$(jq -nc --arg m "$m" '{model: $m}')" |
      jq -c --arg m "$m" --argjson ps "$ps" --argjson d "${OLLAMA_DEFAULT_CONTEXT:-null}" '
        ([.model_info // {} | to_entries[] | select(.key | endswith(".context_length")) | .value][0]) as $native
        | ([$ps.models[]? | select(.model == $m or .name == $m) | .context_length // empty][0]
           // ([(.parameters // "") | capture("(?m)^num_ctx\\s+(?<n>[0-9]+)") | .n | tonumber][0])
           // $d) as $ctx
        | select($ctx != null)
        | {($m): {limit: {context: (if $native then [$ctx, $native] | min else $ctx end)}}}'
  done | jq -sc 'add // {}'
}

if l=$(limits) && [ "$l" != "{}" ]; then
  c=$(jq -c --argjson l "$l" '.provider.ollama.models = ($l * (.provider.ollama.models // {}))' \
    <<<"${OPENCODE_CONFIG_CONTENT:-"{}"}") && export OPENCODE_CONFIG_CONTENT="$c"
fi
exec "$OPENCODE_BIN" "$@"
