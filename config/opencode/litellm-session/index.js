// ~/.config/opencode/litellm-session/index.js — linux-devops-tools :: one
// LiteLLM session id per OpenCode session (OpenCode 2.x plugin API).
//
// Sets x-litellm-session-id to OpenCode's session id on requests to the shared
// LLM_* provider — LLM_PROVIDER_ID / LLM_MODEL_ID from ~/.config/t3code.env.
// LiteLLM groups requests by it, and can route on it when session affinity is
// enabled (https://docs.litellm.ai/docs/routing). Other providers, and a request
// that already has the header, are untouched. No credential is read or written.
// Listed as "./litellm-session" in opencode.json's plugins by modules/66-t3code.sh.
export default {
  id: "litellm-session",
  async setup(context) {
    const provider = process.env.LLM_PROVIDER_ID
    const modelID = process.env.LLM_MODEL_ID
    const hook = await context.session.hook("http.request", ({ request, sessionID, model }) => {
      if (provider && modelID && sessionID && model?.providerID === provider && model.id === modelID &&
          !request.headers.has("x-litellm-session-id"))
        request.headers.set("x-litellm-session-id", sessionID)
    })
    return () => hook.dispose()
  },
}
