# config/t3code/opencode.jq — linux-devops-tools :: OpenCode (2.x) provider template.
#
# Rendered by modules/66-t3code.sh with `jq -n` and these --arg/--argjson, all
# non-secret, all from ~/.config/t3code.env:
#   $prov $pname   provider id / display name    LLM_PROVIDER_ID / LLM_PROVIDER_NAME
#   $url           OpenAI-compatible base URL    LLM_BASE_URL (keep the /v1)
#   $model $mname  model id / display name       LLM_MODEL_ID / LLM_MODEL_NAME
#   $ctx $out      context window / max output   LLM_CONTEXT_WINDOW / LLM_MAX_TOKENS
#   $plugins       ["./litellm-session"] on OpenCode 2.x, [] otherwise
# The key is NAMED, never written: OpenCode resolves {env:LLM_API_KEY} itself.
# Into an existing opencode.json only .providers[$prov] (if absent), .model (if
# unset) and the plugin entry (if missing) are merged.
{
  "$schema": "https://opencode.ai/config.json",
  "model": "\($prov)/\($model)",
  "plugins": $plugins,
  "providers": {
    ($prov): {
      "name": $pname,
      "env": ["LLM_API_KEY"],
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {
        "baseURL": $url,
        "apiKey": "{env:LLM_API_KEY}",
        # Reasoning models can sit silent for minutes before the first token.
        "headerTimeout": 600000,
        "chunkTimeout": 900000
      },
      "models": {
        ($model): {
          "name": $mname,
          "capabilities": {
            "tools": true,
            "input": ["text"],
            "output": ["text"],
            "reasoning": { "supported": true }
          },
          "limit": { "context": $ctx, "output": $out }
        }
      }
    }
  }
}
