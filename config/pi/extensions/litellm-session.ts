// ~/.pi/agent/extensions/litellm-session.ts — linux-devops-tools :: one LiteLLM
// session id per Pi conversation.
//
// Merges metadata.session_id (Pi's own session id, so a resumed session keeps
// it) into each request for the shared LLM_* provider — LLM_PROVIDER_ID from
// ~/.config/t3code.env, an openai-completions provider — whichever of that
// provider's models the request is for: a provider in models.json can list more
// than one, and /model switches between them inside a session. LiteLLM groups
// requests by it, and can route on it when session affinity is enabled
// (https://docs.litellm.ai/docs/routing). Every other provider, and a request
// that already carries a session_id, is passed through untouched. No credential
// is read or written here. Installed by modules/66-t3code.sh.
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function (pi: ExtensionAPI) {
  pi.on("before_provider_request", (event, ctx) => {
    const provider = process.env.LLM_PROVIDER_ID;
    if (!provider) return;
    if (ctx.model?.provider !== provider || ctx.model.api !== "openai-completions") return;
    const body = event.payload as { model?: string; metadata?: Record<string, unknown> };
    if (!body || typeof body !== "object" || body.metadata?.session_id) return;
    const session_id = ctx.sessionManager.getSessionId();
    if (session_id) return { ...body, metadata: { ...body.metadata, session_id } };
  });
}
