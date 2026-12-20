// tests/unit/fixtures/session-plugins.mjs — drives both LiteLLM session plugins
// against stand-ins for Pi's and OpenCode's plugin APIs. Prints TAP-ish lines
// ("ok …" / "not ok …") that tests/unit/test_llmenv.sh counts.
// Usage: LLM_PROVIDER_ID=example LLM_MODEL_ID=default \
//        node --experimental-strip-types session-plugins.mjs PI_TS OPENCODE_JS
import { pathToFileURL } from "node:url";

const [piPath, ocPath] = process.argv.slice(2);
const check = (cond, name) => console.log(`${cond ? "ok" : "not ok"} ${name}`);

// --- Pi: before_provider_request -------------------------------------------
const pi = (await import(pathToFileURL(piPath).href)).default;
let handler;
pi({ on: (ev, fn) => { if (ev === "before_provider_request") handler = fn; } });
check(typeof handler === "function", "pi: registers before_provider_request");

const ctx = (sid, provider = "example", api = "openai-completions") =>
  ({ model: { provider, api }, sessionManager: { getSessionId: () => sid } });
const req = (extra = {}) => ({ payload: { model: "default", messages: [], ...extra } });

const t1 = handler(req(), ctx("sess-A"));
const t2 = handler(req(), ctx("sess-A"));
check(t1?.metadata?.session_id === "sess-A" && t2?.metadata?.session_id === "sess-A",
  "pi: the same session id on every turn of one session");
const other = handler(req(), ctx("sess-B"));
check(other?.metadata?.session_id === "sess-B", "pi: a different session gets a different id");
const kept = handler(req({ metadata: { user: "u1" } }), ctx("sess-A"));
check(kept?.metadata?.user === "u1" && kept?.metadata?.session_id === "sess-A",
  "pi: existing metadata is preserved");
check(handler(req({ metadata: { session_id: "mine" } }), ctx("sess-A")) === undefined,
  "pi: a request that already has a session_id is left alone");
check(handler(req(), ctx("sess-A", "someone-else")) === undefined, "pi: another provider is untouched");
check(handler(req(), ctx("sess-A", "example", "anthropic-messages")) === undefined,
  "pi: another API on the same provider is untouched");
check(handler({ payload: { model: "second-model" } }, ctx("sess-A"))?.metadata?.session_id === "sess-A",
  "pi: every model of the provider gets the id, not only LLM_MODEL_ID");
{
  const saved = process.env.LLM_MODEL_ID;
  delete process.env.LLM_MODEL_ID;
  check(handler(req(), ctx("sess-A"))?.metadata?.session_id === "sess-A",
    "pi: LLM_MODEL_ID is not needed, LLM_PROVIDER_ID is enough");
  const savedProv = process.env.LLM_PROVIDER_ID;
  delete process.env.LLM_PROVIDER_ID;
  check(handler(req(), ctx("sess-A")) === undefined, "pi: no LLM_PROVIDER_ID, no change");
  process.env.LLM_PROVIDER_ID = savedProv;
  process.env.LLM_MODEL_ID = saved;
}

// --- OpenCode: session.hook("http.request") --------------------------------
const oc = (await import(pathToFileURL(ocPath).href)).default;
let ochook, disposed = false;
const dispose = await oc.setup({
  session: { hook: async (name, fn) => { if (name === "http.request") ochook = fn; return { dispose: () => { disposed = true; } }; } },
});
check(typeof ochook === "function", "opencode: hooks http.request");
const send = (sessionID, providerID = "example", id = "default", headers = {}) => {
  const request = { headers: new Headers(headers) };
  ochook({ request, sessionID, model: { providerID, id } });
  return request.headers.get("x-litellm-session-id");
};
check(send("ses-1") === "ses-1" && send("ses-1") === "ses-1", "opencode: the same header on every request of one session");
check(send("ses-2") === "ses-2", "opencode: a different session gets a different header");
check(send("ses-1", "example", "default", { "x-litellm-session-id": "mine" }) === "mine",
  "opencode: an existing header is kept");
check(send("ses-1", "someone-else") === null, "opencode: another provider is untouched");
check(send("ses-1", "example", "second-model") === "ses-1",
  "opencode: every model of the provider gets the header, not only LLM_MODEL_ID");
dispose();
check(disposed, "opencode: the hook is disposed on teardown");

console.log("ok all plugin checks ran");
