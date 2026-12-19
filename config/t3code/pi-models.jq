# config/t3code/pi-models.jq — linux-devops-tools :: Pi provider template
# (~/.pi/agent/models.json).
#
# Same non-secret --arg/--argjson set as opencode.jq. "apiKey": "LLM_API_KEY" is
# Pi's documented environment-variable form: a value that names a variable is
# resolved to that variable's value at request time (docs/models.md in
# @earendil-works/pi-coding-agent). Into an existing models.json only
# .providers[$prov] is merged, and only when it is absent.
{
  "$schema": "https://pi.dev/schemas/models.schema.json",
  "providers": {
    ($prov): {
      "baseUrl": $url,
      "api": "openai-completions",
      "apiKey": "LLM_API_KEY",
      "models": [
        {
          "id": $model,
          "name": $mname,
          "reasoning": true,
          "input": ["text"],
          "contextWindow": $ctx,
          "maxTokens": $out
        }
      ]
    }
  }
}
