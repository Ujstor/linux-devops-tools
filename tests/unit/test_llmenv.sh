#!/usr/bin/env bash
# Literal $… in single quotes is the point of several cases below.
# shellcheck disable=SC2016,SC2086
#
# tests/unit/test_llmenv.sh — lib/llmenv.sh, ~/.bashrc.d/56-llm.sh and
# modules/66-t3code.sh: the one owner-only file that holds the shared LLM key.
#
# The properties under test, in the order they would hurt:
#   * the key never appears in anything the module prints,
#   * the file is 0600 from creation, whatever the umask,
#   * a re-run changes nothing, and a user's other lines and configs survive,
#   * a missing key is a warning and a clean exit, never a failure,
#   * the shell loader exports only the LLM_* names and executes nothing.
#
# The key below is synthetic, and shaped so that nothing else in a log could
# contain it by accident.

set -euo pipefail
# shellcheck source=tests/unit/assert.bash
. "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd)/assert.bash"

sandbox=$T_SANDBOX
KEY='unit-test-key-Zq7xW4pL9vN2'
f="$sandbox/conf/t3code.env"

t_section 'envfile_set / envfile_get'

(umask 022 && envfile_set "$f" LLM_API_KEY "$KEY") >/dev/null 2>&1
assert_file "$f" 'envfile_set creates the file'
assert_eq '600' "$(stat -c '%a' "$f")" 'mode 0600 even under umask 022'
assert_eq '700' "$(stat -c '%a' "$sandbox/conf")" 'and a directory it had to create is 0700'
assert_eq "$KEY" "$(envfile_get "$f" LLM_API_KEY)" 'envfile_get reads the value back'

printf '# mine\nOTHER=keep me\nLLM_API_KEY=old\nLLM_API_KEY=older\n' >"$f"
chmod 0600 "$f"
envfile_set "$f" LLM_API_KEY "$KEY" >/dev/null 2>&1
assert_eq "$(printf '# mine\nOTHER=keep me\nLLM_API_KEY=%s' "$KEY")" "$(cat "$f")" \
  'replaces the first assignment, drops the duplicate, keeps comments and other keys'

before=$(stat -c '%Y %i' "$f")
sleep 1
envfile_set "$f" LLM_API_KEY "$KEY" >/dev/null 2>&1
assert_eq "$before" "$(stat -c '%Y %i' "$f")" 'an identical value does not rewrite the file'

assert_fail 'a value with a newline is refused' envfile_set "$f" LLM_MODEL_NAME $'a\nb'
assert_fail 'a value with a $ is refused' envfile_set "$f" LLM_MODEL_NAME 'a$b'
assert_fail 'an empty value is refused' envfile_set "$f" LLM_MODEL_NAME ''
assert_ok 'a space inside a value is fine' envfile_set "$f" LLM_MODEL_NAME 'Model 7B'
assert_eq 'Model 7B' "$(envfile_get "$f" LLM_MODEL_NAME)" 'and reads back verbatim'

printf 'export LLM_PROVIDER_NAME=exported\n' >>"$f"
assert_eq 'exported' "$(envfile_get "$f" LLM_PROVIDER_NAME)" 'an `export KEY=` line reads the same'
printf 'LLM_BASE_URL="https://llm.example.com/v1"\n' >>"$f"
assert_eq 'https://llm.example.com/v1' "$(envfile_get "$f" LLM_BASE_URL)" 'one layer of quotes is removed'
assert_fail 'an absent key is status 1' envfile_get "$f" LLM_NOPE

chmod 0644 "$f"
envfile_secure "$f" >/dev/null 2>&1
assert_eq '600' "$(stat -c '%a' "$f")" 'envfile_secure tightens a wider mode'

t_section '--dry-run writes nothing'

(
  export DEVENV_DRY_RUN=1
  envfile_set "$sandbox/dry/t3code.env" LLM_API_KEY "$KEY"
  printf 'x\n' | envfile_create "$sandbox/dry/created.env"
) >"$sandbox/dry.log" 2>&1
assert_no_file "$sandbox/dry/t3code.env" 'envfile_set created nothing'
assert_no_file "$sandbox/dry/created.env" 'envfile_create created nothing'
if grep -qF "$KEY" "$sandbox/dry.log"; then t_not_ok 'the dry-run log names the key'; else t_ok 'the dry-run log does not contain the key'; fi

t_section '56-llm.sh — the shell loader'

printf 'LLM_API_KEY=%s\nLLM_MODEL_NAME=Model 7B\nNOT_OURS=x\nLLM_BASE_URL=$(touch %s/pwned)\n' \
  "$KEY" "$sandbox" >"$sandbox/loader.env"
chmod 0600 "$sandbox/loader.env"
out=$(env -i HOME="$HOME" PATH=/usr/bin:/bin T3CODE_ENV_FILE="$sandbox/loader.env" \
  sh -c '. "$1"; printf "%s|%s|%s|%s" "$LLM_API_KEY" "$LLM_MODEL_NAME" "${NOT_OURS-unset}" "$LLM_BASE_URL"; env | grep -c "^LLM_"' \
  sh "$DEVENV_HOME/config/bashrc.d/56-llm.sh")
assert_contains "$out" "$KEY|Model 7B|unset|" 'POSIX sh exports the LLM_* keys and nothing else'
assert_no_file "$sandbox/pwned" 'a value is data, never executed'
out=$(env -i HOME="$HOME" PATH=/usr/bin:/bin T3CODE_ENV_FILE="$sandbox/nope.env" \
  bash -c '. "$1"; printf "%s" "${LLM_API_KEY-unset}"' bash "$DEVENV_HOME/config/bashrc.d/56-llm.sh")
assert_eq 'unset' "$out" 'a missing file is a silent no-op'

t_section 'modules/66-t3code.sh — fresh box, missing key'

# systemctl and loginctl are shims: the module must never reach the real user
# manager of the machine running the tests (and must never restart anything).
shim="$sandbox/shim"
mkdir -p "$shim"
printf '#!/bin/sh\necho "$*" >>"%s/systemctl.calls"\nexit 0\n' "$sandbox" >"$shim/systemctl"
printf '#!/bin/sh\necho no\n' >"$shim/loginctl"
chmod 0755 "$shim/systemctl" "$shim/loginctl"

run_module() {
  env -u LLM_API_KEY -u LLM_BASE_URL -u LLM_PROVIDER_ID -u LLM_MODEL_ID \
    HOME="$HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" PATH="$shim:$PATH" \
    HAS_SYSTEMD=1 DEVENV_T3_VERIFY=0 DEVENV_QUIET=0 "$@" \
    bash "$DEVENV_HOME/modules/66-t3code.sh"
}

env_file="$XDG_CONFIG_HOME/t3code.env"
rc=0
run_module >"$sandbox/m1.log" 2>&1 || rc=$?
assert_eq 0 "$rc" 'a missing key is not a failure'
assert_eq '600' "$(stat -c '%a' "$env_file" 2>/dev/null || echo none)" 'the key file is created 0600'
assert_contains "$(cat "$sandbox/m1.log")" 'no LLM_API_KEY yet' 'and the missing key is reported'
assert_no_file "$XDG_CONFIG_HOME/opencode/opencode.json" 'no provider is written without an endpoint'
assert_eq 1 "$(grep -cx 'LLM_API_KEY=' "$env_file")" 'the new file has an empty LLM_API_KEY= placeholder to fill in'
assert_eq 1 "$(grep -cx 'LLM_MODEL_ID=' "$env_file")" 'and one for every other key'
assert_contains "$(cat "$sandbox/m1.log")" 'still to fill in' 'the run lists what is still empty'
out=$(env -i HOME="$HOME" PATH=/usr/bin:/bin T3CODE_ENV_FILE="$env_file" \
  sh -c '. "$1"; env | grep -c "^LLM_" || true' sh "$DEVENV_HOME/config/bashrc.d/56-llm.sh")
assert_eq 0 "$out" 'an empty placeholder exports nothing'

t_section 'placeholders — a file from the older, all-commented template'

old_tpl="$sandbox/old-tpl.env"
printf '#LLM_API_KEY=\n#LLM_BASE_URL=https://llm.example.com/v1\nLLM_MODEL_ID=kept\n' >"$old_tpl"
chmod 0600 "$old_tpl"
envfile_ensure_keys "$old_tpl" $LLMENV_KEYS >/dev/null 2>&1
assert_eq 1 "$(grep -cx 'LLM_API_KEY=' "$old_tpl")" 'a key that was only commented gets a placeholder'
assert_eq 1 "$(grep -c '^LLM_MODEL_ID=' "$old_tpl")" 'a key that was already set gets none'
assert_eq 'kept' "$(envfile_get "$old_tpl" LLM_MODEL_ID)" 'and keeps its value'
assert_eq '600' "$(stat -c '%a' "$old_tpl")" 'the file stays 0600'
before=$(stat -c '%Y %i' "$old_tpl")
envfile_ensure_keys "$old_tpl" $LLMENV_KEYS >/dev/null 2>&1
assert_eq "$before" "$(stat -c '%Y %i' "$old_tpl")" 'a second pass changes nothing'
envfile_set "$old_tpl" LLM_API_KEY "$KEY" >/dev/null 2>&1
assert_eq 1 "$(grep -c '^LLM_API_KEY=' "$old_tpl")" 'seeding fills the placeholder in place, no second line'

t_section 'modules/66-t3code.sh — key and endpoint from the environment'

rc=0
run_module LLM_API_KEY="$KEY" LLM_BASE_URL=https://llm.example.com/v1 LLM_PROVIDER_ID=example \
  LLM_MODEL_ID=default >"$sandbox/m2.log" 2>&1 || rc=$?
assert_eq 0 "$rc" 'the module succeeds'
assert_eq "$KEY" "$(envfile_get "$env_file" LLM_API_KEY)" 'the key is seeded into the file'
oc="$XDG_CONFIG_HOME/opencode/opencode.json"
assert_eq '{env:LLM_API_KEY}' "$(jq -r '.providers.example.settings.apiKey' "$oc")" 'OpenCode names the variable'
assert_eq 'example/default' "$(jq -r '.model' "$oc")" 'and defaults to the model'
assert_eq '$LLM_API_KEY' "$(jq -r '.providers.example.apiKey' "$HOME/.pi/agent/models.json")" \
  'Pi references the variable as $LLM_API_KEY (a bare name is a literal since Pi 0.77)'
assert_eq 'example' "$(jq -r '.defaultProvider' "$HOME/.pi/agent/settings.json")" "Pi's default provider is set"
dropin="$XDG_CONFIG_HOME/systemd/user/t3code.service.d/50-linux-devops-tools-llm.conf"
assert_contains "$(cat "$dropin")" "EnvironmentFile=-$env_file" 'the drop-in points the unit at the file'
assert_contains "$(cat "$HOME/.profile")" '56-llm.sh' 'the ~/.profile block loads the keys for login shells'
assert_contains "$(cat "$sandbox/systemctl.calls" 2>/dev/null)" '--user daemon-reload' 'the unit definitions are reloaded'
if grep -q 'restart\|stop' "$sandbox/systemctl.calls" 2>/dev/null; then
  t_not_ok 'the module restarted or stopped a unit'
else
  t_ok 'nothing is restarted or stopped'
fi
for g in "$sandbox"/m1.log "$sandbox"/m2.log "$oc" "$HOME/.pi/agent/models.json" "$dropin" "$HOME/.profile"; do
  if grep -qF "$KEY" "$g"; then t_not_ok "${g#"$sandbox"/} contains the key"; else t_ok "${g#"$sandbox"/} does not contain the key"; fi
done

t_section 'modules/66-t3code.sh — a re-run changes nothing'

snap() { find "$HOME" -path "$sandbox/shim" -prune -o -path "$XDG_STATE_HOME" -prune -o -path "$XDG_CACHE_HOME" -prune \
  -o -type f ! -name '*.log' ! -name systemctl.calls -printf '%P %s %T@ %m\n' | sort; }
before=$(snap)
run_module LLM_API_KEY="$KEY" >"$sandbox/m3.log" 2>&1
assert_eq "$before" "$(snap)" 'the second run writes nothing'

t_section "modules/66-t3code.sh — migrating a hand-made Pi config"

pi="$HOME/.pi/agent/models.json"
jq --arg k "$KEY" '.providers.example.apiKey = $k | .providers.mine = {"baseUrl":"https://other.example.org/v1","apiKey":"MINE"}' \
  "$pi" >"$sandbox/pi.json" && cp "$sandbox/pi.json" "$pi"
run_module >"$sandbox/m4.log" 2>&1
assert_eq '$LLM_API_KEY' "$(jq -r '.providers.example.apiKey' "$pi")" 'a literal equal to the file key becomes the reference'
assert_eq 'MINE' "$(jq -r '.providers.mine.apiKey' "$pi")" "another provider of yours is untouched"
assert_eq '600' "$(stat -c '%a' "$pi")" 'the file that held the key is 0600'
if find "$HOME/.pi" -name '*.bak' | grep -q .; then t_not_ok 'a backup copy of the key was left'; else t_ok 'no backup copy of the key is left'; fi
if grep -qF "$KEY" "$sandbox/m4.log"; then t_not_ok 'the migration log contains the key'; else t_ok 'the migration log does not contain the key'; fi

jq '.providers.example.apiKey = "a-different-literal"' "$pi" >"$sandbox/pi.json" && cp "$sandbox/pi.json" "$pi"
run_module >"$sandbox/m5.log" 2>&1
assert_eq 'a-different-literal' "$(jq -r '.providers.example.apiKey' "$pi")" 'a literal that differs is left alone'
assert_contains "$(cat "$sandbox/m5.log")" 'not the shared LLM_API_KEY' 'and reported'

t_section 'modules/66-t3code.sh — a box with only a hand-made Pi config'

# The shape this module was written for: Pi holds a literal key, nothing else
# knows it, and there is no key file yet. One run must move the key into the
# file and leave Pi naming the variable — with the key in no log.
rm -f -- "${env_file:?}"
jq --arg k "$KEY" '.providers.example.apiKey = $k | .providers.example.models[0].name = "Hand Made"' \
  "$pi" >"$sandbox/pi.json" && cp "$sandbox/pi.json" "$pi"
rc=0
run_module >"$sandbox/m6.log" 2>&1 || rc=$?
assert_eq 0 "$rc" 'the module succeeds'
assert_eq "$KEY" "$(envfile_get "$env_file" LLM_API_KEY)" "the key moves from Pi's file into the key file"
assert_eq 'example' "$(envfile_get "$env_file" LLM_PROVIDER_ID)" 'with the provider'
assert_eq 'https://llm.example.com/v1' "$(envfile_get "$env_file" LLM_BASE_URL)" 'its base URL'
assert_eq 'Hand Made' "$(envfile_get "$env_file" LLM_MODEL_NAME)" 'and the model it describes'
assert_eq '$LLM_API_KEY' "$(jq -r '.providers.example.apiKey' "$pi")" 'Pi now references the variable'
assert_eq 'Hand Made' "$(jq -r '.providers.example.models[0].name' "$pi")" "and the rest of Pi's provider is as it was"
if grep -qF "$KEY" "$sandbox/m6.log"; then t_not_ok 'the log contains the key'; else t_ok 'the log does not contain the key'; fi
before=$(snap)
run_module >"$sandbox/m7.log" 2>&1
assert_eq "$before" "$(snap)" 'and a second run writes nothing'

t_section "L1 — the bare \"LLM_API_KEY\" older releases wrote"

# Pi 0.77+ sends a bare name as the literal key. The exact value this module
# used to write is migrated to the reference; it can never be a real key.
jq '.providers.example.apiKey = "LLM_API_KEY" | .providers.mine.apiKey = "MINE"' \
  "$pi" >"$sandbox/pi.json" && cp "$sandbox/pi.json" "$pi"
run_module >"$sandbox/l1.log" 2>&1
assert_eq '$LLM_API_KEY' "$(jq -r '.providers.example.apiKey' "$pi")" 'the legacy bare name becomes "$LLM_API_KEY"'
assert_eq 'MINE' "$(jq -r '.providers.mine.apiKey' "$pi")" "another provider's value is untouched"
assert_contains "$(cat "$sandbox/l1.log")" 'a literal since Pi 0.77' 'and the migration is reported'
before=$(snap)
run_module >"$sandbox/l1b.log" 2>&1
assert_eq "$before" "$(snap)" 'a second run writes nothing'
jq '.providers.example.apiKey = "OTHER_KEY_VAR"' "$pi" >"$sandbox/pi.json" && cp "$sandbox/pi.json" "$pi"
run_module >"$sandbox/l1c.log" 2>&1
assert_eq 'OTHER_KEY_VAR' "$(jq -r '.providers.example.apiKey' "$pi")" 'another bare name is left alone'
assert_contains "$(cat "$sandbox/l1c.log")" 'Set it to "$OTHER_KEY_VAR"' 'and the fix is named'
jq '.providers.example.apiKey = "$LLM_API_KEY"' "$pi" >"$sandbox/pi.json" && cp "$sandbox/pi.json" "$pi"

t_section 'L4 — a pipeline file WITHOUT an LLM_API_KEY configures nothing'

# The pipeline may leave a per-host file that holds only its other keys. That
# does not make the host pipeline-configured: opencode.json stays ours, and the
# key in our own file is the one that is used.
nokey="$XDG_CONFIG_HOME/a2a/env.nokey"
mkdir -p "${nokey%/*}"
printf 'LENS_TRACING_KEY=not-an-llm-key\n' >"$nokey"
chmod 0600 "$nokey"
printf '{}\n' >"$oc"
rc=0
run_module T3CODE_MANAGED_ENV_FILE="$nokey" >"$sandbox/l4.log" 2>&1 || rc=$?
assert_eq 0 "$rc" 'the module succeeds'
assert_eq '{env:LLM_API_KEY}' "$(jq -r '.providers.example.settings.apiKey' "$oc")" 'opencode.json gets the provider: it is still ours'
assert_contains "$(cat "$sandbox/l4.log")" 'has no LLM_API_KEY: not a pipeline-configured LLM host' 'the run says why'
if grep -q 'owned by the provisioning pipeline' "$sandbox/l4.log"; then
  t_not_ok 'opencode.json was reported as pipeline-owned'
else
  t_ok 'opencode.json is not reported as pipeline-owned'
fi
assert_fail 'llmenv_pipeline_configured is false for it' env T3CODE_MANAGED_ENV_FILE="$nokey" \
  bash -c '. "$DEVENV_HOME/lib/common.sh"; llmenv_pipeline_configured'
printf 'LLM_API_KEY=\n' >>"$nokey"
assert_fail 'and so is it for an empty LLM_API_KEY=' env T3CODE_MANAGED_ENV_FILE="$nokey" \
  bash -c '. "$DEVENV_HOME/lib/common.sh"; llmenv_pipeline_configured'

t_section 'precedence — a host the provisioning pipeline configured'

# The pipeline writes its own per-host 0600 file. Where it exists, its key and
# base URL win over ours everywhere, its key is never copied, and the
# pipeline-owned opencode.json is not touched.
PKEY='unit-pipeline-key-Hk3mR8sT1yU6'
managed="$XDG_CONFIG_HOME/a2a/env.local"
mkdir -p "${managed%/*}"
printf 'LLM_API_KEY=%s\nLLM_API_BASE=https://gateway.example.net/v1\n' "$PKEY" >"$managed"
chmod 0600 "$managed"
out=$(env -i HOME="$HOME" PATH=/usr/bin:/bin T3CODE_ENV_FILE="$env_file" T3CODE_MANAGED_ENV_FILE="$managed" \
  sh -c '. "$1"; printf "%s|%s" "$LLM_API_KEY" "$LLM_BASE_URL"' sh "$DEVENV_HOME/config/bashrc.d/56-llm.sh")
assert_eq "$PKEY|https://gateway.example.net/v1" "$out" "the shell loader prefers the pipeline's key and base URL"

printf '// pipeline-owned JSONC\n{}\n' >"$oc"
oc_before=$(sha256sum "$oc")
jq --arg k "$PKEY" '.providers.example.apiKey = $k' "$pi" >"$sandbox/pi.json" && cp "$sandbox/pi.json" "$pi"
rc=0
run_module T3CODE_MANAGED_ENV_FILE="$managed" >"$sandbox/m8.log" 2>&1 || rc=$?
assert_eq 0 "$rc" 'the module succeeds'
assert_eq "$oc_before" "$(sha256sum "$oc")" 'the pipeline-owned opencode.json is not touched'
assert_eq "$KEY" "$(envfile_get "$env_file" LLM_API_KEY)" "our file keeps its own key — the pipeline's is not copied"
assert_eq '$LLM_API_KEY' "$(jq -r '.providers.example.apiKey' "$pi")" "Pi's literal copy of the pipeline key becomes the reference"
assert_eq "EnvironmentFile=-$managed" "$(grep '^EnvironmentFile=' "$dropin" | tail -n1)" 'the drop-in loads the pipeline file last, so it wins'
for g in "$sandbox/m8.log" "$pi" "$dropin" "$env_file"; do
  if grep -qF "$PKEY" "$g"; then t_not_ok "${g#"$sandbox"/} contains the pipeline key"; else t_ok "${g#"$sandbox"/} does not contain the pipeline key"; fi
done
assert_ok 'llmenv_pipeline_configured is true for it' env T3CODE_MANAGED_ENV_FILE="$managed" \
  bash -c '. "$DEVENV_HOME/lib/common.sh"; llmenv_pipeline_configured'

t_section "L3 — the pipeline's Pi marker: Pi's config is not ours"

# Where the pipeline left ~/.config/a2a/pi.managed, it owns models.json and
# settings.json: neither is written, and nothing is seeded from them. The
# session extension is a file of its own and stays ours.
marker="$XDG_CONFIG_HOME/a2a/pi.managed"
: >"$marker"
pset="$HOME/.pi/agent/settings.json"
ext="$HOME/.pi/agent/extensions/litellm-session.ts"
jq -n '{providers: {"estate-pi": {baseUrl: "https://gateway.example.net/v1", api: "openai-completions",
  apiKey: "!cat ~/.config/a2a/pi.key", models: [{id: "estate-model"}]}}}' >"$pi"
printf '{"defaultProvider":"estate-pi","defaultModel":"estate-model"}\n' >"$pset"
rm -f -- "${ext:?}"
pi_before=$(sha256sum "$pi" "$pset")
rc=0
run_module T3CODE_MANAGED_ENV_FILE="$managed" T3CODE_PI_MANAGED_MARKER="$marker" >"$sandbox/l3.log" 2>&1 || rc=$?
assert_eq 0 "$rc" 'the module succeeds'
assert_eq "$pi_before" "$(sha256sum "$pi" "$pset")" 'models.json and settings.json are untouched'
assert_contains "$(cat "$sandbox/l3.log")" 'owned by the provisioning pipeline on this host ('"$marker"')' 'and the run says whose they are'
assert_file "$ext" 'the session extension is still installed'
before=$(snap)
run_module T3CODE_MANAGED_ENV_FILE="$managed" T3CODE_PI_MANAGED_MARKER="$marker" >"$sandbox/l3b.log" 2>&1
assert_eq "$before" "$(snap)" 'a second run writes nothing'

# A key file with no provider yet must not take the pipeline's Pi provider over.
cp "$env_file" "$sandbox/env.keep"
rm -f -- "${env_file:?}"
run_module T3CODE_MANAGED_ENV_FILE="$managed" T3CODE_PI_MANAGED_MARKER="$marker" >"$sandbox/l3c.log" 2>&1
assert_fail "nothing is seeded from the pipeline's Pi settings" envfile_get "$env_file" LLM_PROVIDER_ID
assert_eq "$pi_before" "$(sha256sum "$pi" "$pset")" 'and Pi is still untouched'
cp "$sandbox/env.keep" "$env_file"
rm -f -- "${marker:?}"

t_section 'the LiteLLM session plugins'

if ! command -v node >/dev/null 2>&1; then
  t_skip 'node is not installed — the plugin behaviour is not exercised'
elif ! node --experimental-strip-types -e '' >/dev/null 2>&1; then
  t_skip 'this node cannot strip TypeScript types — the plugin behaviour is not exercised'
else
  out=$(cd "$sandbox" && LLM_PROVIDER_ID=example LLM_MODEL_ID=default \
    node --experimental-strip-types --no-warnings "$DEVENV_HOME/tests/unit/fixtures/session-plugins.mjs" \
    "$DEVENV_HOME/config/pi/extensions/litellm-session.ts" "$DEVENV_HOME/config/opencode/litellm-session/index.js" 2>&1) || true
  while IFS= read -r line; do
    case $line in
      'ok '*) t_ok "${line#ok }" ;;
      'not ok '*) t_not_ok "${line#not ok }" ;;
    esac
  done <<<"$out"
  assert_contains "$out" 'ok all plugin checks ran' 'every plugin check ran'
fi

t_summary
