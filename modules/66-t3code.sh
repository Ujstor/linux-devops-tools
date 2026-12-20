#!/usr/bin/env bash
# meta: name=t3code
# meta: desc=make this box a T3 Code host: one owner-only LLM key file for shells and t3code.service, the OpenCode and Pi providers, login-shell PATH
# meta: profiles=devops,full,ai
# meta: os=any
# meta: needs=
# meta: root=no
#
# T3 Code (t3.codes) runs its server ON THE BOX THE AGENTS RUN ON. The desktop
# app reaches it over SSH: Settings -> Environments -> Add environment -> SSH,
# with your key, and T3 downloads its own runtime to ~/.t3/runtime, starts or
# reuses a server and forwards the port. Nothing has to be installed for that and
# no port has to be opened — this module does not install T3 Code itself. What a
# server DOES need, and what this module owns, is:
#
#   1. The provider CLIs on a LOGIN shell's PATH. T3 looks them up with
#      `sh -lc 'command -v <cli>'`, and a login shell never reads ~/.bashrc.d. A
#      managed block in ~/.profile puts ~/.local/bin and ~/.opencode/bin there.
#      (The CLIs themselves are installed by the `ai` module.)
#
#   2. ONE API key for the OpenAI-compatible endpoint that OpenCode and Pi use,
#      in ONE owner-only file, ~/.config/t3code.env (lib/llmenv.sh), read by
#        * interactive and login shells    ~/.bashrc.d/56-llm.sh
#        * t3code.service                  a systemd drop-in, EnvironmentFile=-
#      systemd hands the unit's environment to the server, its process launcher
#      and every agent it starts (checked on a live server: the unit's own
#      Environment= keys reach the agent processes). Only the file's keys are
#      added; the shell environment is NOT imported into the service.
#      Seeded once, never overwritten: from the file itself, else from
#      $LLM_API_KEY in the environment of this run, else from a literal apiKey
#      already in Pi's models.json for the same provider.
#
#   3. The provider in OpenCode and Pi, referencing the key by name:
#        ~/.config/opencode/opencode.json   "apiKey": "{env:LLM_API_KEY}"
#        ~/.pi/agent/models.json            "apiKey": "$LLM_API_KEY"
#        ~/.pi/agent/settings.json          defaultProvider / defaultModel
#      Written only when LLM_BASE_URL, LLM_PROVIDER_ID and LLM_MODEL_ID are known
#      (from the file or Pi's existing config). An existing config is never
#      replaced: a missing provider is added, a missing default is filled in, and
#      a literal key in Pi's models.json is swapped for the variable reference
#      ONLY when it equals the key in the file — so the swap cannot break it.
#      The bare "LLM_API_KEY" older releases wrote is a literal since Pi 0.77, so
#      it is rewritten to "$LLM_API_KEY" too.
#
# It NEVER restarts t3code.service — that would end every live session — and it
# never runs a login. Both are printed as next steps. No value of the key is ever
# logged; files that hold or held it are rewritten owner-only and never backed
# up (a .bak of a secret is a second copy of it).
#
# PRECEDENCE. A host the provisioning pipeline configures carries its own
# owner-only per-host file, ~/.config/a2a/env.local (LLM_API_KEY, LLM_API_BASE;
# T3CODE_MANAGED_ENV_FILE overrides the path). Each value it has is PREFERRED:
# the shells and the drop-in load it after ours, so its key and base URL win.
# When it holds an LLM_API_KEY the host is pipeline-configured
# (llmenv_pipeline_configured): that key is never copied into ours, and the
# pipeline owns opencode.json, which is then not touched (the pipeline rewrites
# it byte-exact, so a merge here would only make the two fight). A file WITHOUT
# a key configures nothing here. Pi's models.json and settings.json are the
# pipeline's only where it left its marker, ~/.config/a2a/pi.managed
# (llmenv_pi_marker; T3CODE_PI_MANAGED_MARKER overrides the path): then neither
# is written, nor read for seeding. Without the marker Pi gets this module's
# provider and reads whichever key wins through $LLM_API_KEY. Everywhere else,
# this module's file and templates are the configuration.
#
# Everything is env-driven: no endpoint, provider or model name of any real
# estate is in this repository (tests/policy/privacy.sh).
set -euo pipefail
# shellcheck source=lib/common.sh
source "${DEVENV_HOME:?}/lib/common.sh"

T3_ENV_FILE=$(llmenv_file)
T3_MANAGED_FILE=$(llmenv_managed_file)
T3_PI_MARKER=$(llmenv_pi_marker)
T3_UNIT=t3code.service
T3_DROPIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$T3_UNIT.d"
T3_DROPIN="$T3_DROPIN_DIR/50-$DEVENV_TAG-llm.conf"
OPENCODE_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/opencode/opencode.json"
PI_AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
PI_MODELS="$PI_AGENT_DIR/models.json"
PI_SETTINGS="$PI_AGENT_DIR/settings.json"
T3_PROVIDERS='claude codex opencode pi muse agy'

T3_RESTART_HINT=0
# Under --dry-run nothing reaches the file, so what WOULD have been seeded is
# kept here (in memory only) for the rest of the plan to read.
declare -A T3_DRY=()

# ---------------------------------------------------------------------------
# Owner-only JSON writes
# ---------------------------------------------------------------------------

# _t3_write_private DEST   (private)
#   Payload on stdin. write_if_changed's contract — identical bytes do nothing —
#   but owner-only from the first byte and WITHOUT a backup, because the file may
#   hold (or have held) a key. A symlinked DEST is written through. Honours
#   --dry-run. Returns 1 on failure.
_t3_write_private() {
  local dest=$1 dir tmp
  dir=$(dirname -- "$dest")
  tmp=$(devenv_tmpfile) || return 1
  cat >"$tmp"
  if [ -f "$dest" ] && cmp -s -- "$tmp" "$dest"; then
    return 0
  fi
  # A merge into a file of yours re-serialises it. When the JSON means the same
  # thing, your formatting is kept and nothing is written.
  if [ -f "$dest" ] && have jq \
    && [ "$(jq -S . "$tmp" 2>/dev/null || echo a)" = "$(jq -S . "$dest" 2>/dev/null || echo b)" ]; then
    return 0
  fi
  if is_dry_run; then
    log_dryrun "write $dest (mode 0600)"
    changed "write $dest"
    return 0
  fi
  if [ ! -d "$dir" ]; then
    (umask 077 && mkdir -p -- "$dir") || return 1
  fi
  if [ -L "$dest" ]; then
    cat -- "$tmp" >"$dest" || return 1
  else
    local stage
    stage=$(mktemp "$dir/.${dest##*/}.XXXXXX") || return 1
    if ! cat -- "$tmp" >"$stage" || ! chmod 0600 -- "$stage" || ! mv -f -- "$stage" "$dest"; then
      rm -f -- "$stage"
      return 1
    fi
  fi
  log_success "wrote $dest"
  changed "write $dest"
  return 0
}

# _t3_json_ok FILE   (private) — 0 when jq can parse FILE as one JSON document.
_t3_json_ok() {
  jq -e . "$1" >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# 1. The key file
# ---------------------------------------------------------------------------

# _t3_get KEY   (private) — KEY from OUR file, else nothing. For seeding.
_t3_get() {
  if [ -n "${T3_DRY[$1]:-}" ]; then
    printf '%s\n' "${T3_DRY[$1]}"
    return 0
  fi
  envfile_get "$T3_ENV_FILE" "$1" 2>/dev/null || true
}

# _t3_eff KEY   (private) — KEY's effective value: the pipeline's file first.
_t3_eff() {
  if ! llmenv_get "$1" 2>/dev/null; then
    printf '%s' "${T3_DRY[$1]:-}"
    [ -n "${T3_DRY[$1]:-}" ] && printf '\n'
  fi
  return 0
}

# _t3_pipeline_key   (private) — 0 when the pipeline's file provides the key,
#   i.e. the host is pipeline-configured (llmenv_pipeline_configured).
_t3_pipeline_key() {
  llmenv_pipeline_configured
}

# _t3_pi_managed   (private) — 0 when the pipeline owns Pi's config here.
_t3_pi_managed() {
  [ -e "$T3_PI_MARKER" ]
}

# _t3_seed KEY VALUE WHERE   (private)
#   Writes KEY to the file when the file has no value for it yet. The file is the
#   source of truth: a value already there is never replaced from elsewhere.
_t3_seed() {
  local key=$1 val=$2 where=$3
  [ -n "$val" ] || return 0
  [ -z "$(_t3_get "$key")" ] || return 0
  if envfile_set "$T3_ENV_FILE" "$key" "$val"; then
    is_dry_run && T3_DRY[$key]=$val
    log_info "  $key taken from $where"
    T3_RESTART_HINT=1
  else
    log_warn "could not take $key from $where"
  fi
  return 0
}

# _t3_pi_value FILE FILTER [PROV [MODEL]]   (private)
#   A string from Pi's existing config, or nothing. FILTER sees $prov and $model
#   as jq arguments — never spliced into the program. Never used to print the key.
_t3_pi_value() {
  local file=$1 filter=$2 prov=${3-} model=${4-}
  [ -f "$file" ] && have jq || return 0
  jq -r --arg prov "$prov" --arg model "$model" "$filter // empty" "$file" 2>/dev/null | head -n1 || true
}

# setup_env_file
#   Creates the file from the shipped template when absent, tightens a wider
#   mode, and seeds each LLM_* key that is still empty: from this run's
#   environment first, then from Pi's existing provider definition.
setup_env_file() {
  envfile_create "$T3_ENV_FILE" <"$DEVENV_HOME/config/t3code/t3code.env.example" || {
    log_error "could not create $T3_ENV_FILE"
    return 1
  }
  envfile_secure "$T3_ENV_FILE" || return 1
  # A file from an older, all-commented template gets the placeholders too.
  # shellcheck disable=SC2086  # deliberate word-splitting: a list of key names
  envfile_ensure_keys "$T3_ENV_FILE" $LLMENV_KEYS || log_warn "could not add placeholders to $T3_ENV_FILE"

  if _t3_pipeline_key; then
    log_info "$T3_MANAGED_FILE has an LLM_API_KEY: this host is configured by the provisioning pipeline,"
    log_info "  and its LLM_API_KEY / LLM_API_BASE are preferred over $T3_ENV_FILE"
  elif [ -f "$T3_MANAGED_FILE" ]; then
    log_info "$T3_MANAGED_FILE has no LLM_API_KEY: not a pipeline-configured LLM host,"
    log_info "  so the key in $T3_ENV_FILE is used and $OPENCODE_CONFIG is managed here"
  fi
  if _t3_pi_managed; then
    log_info "$T3_PI_MARKER exists: Pi's config on this host is the provisioning pipeline's"
  fi

  local k
  for k in $LLMENV_KEYS; do
    # The pipeline's key is never copied: one key, one file.
    [ "$k" = LLM_API_KEY ] && _t3_pipeline_key && continue
    _t3_seed "$k" "${!k:-}" "this run's environment"
  done

  # Pi already configured by hand, and the file names no provider yet? Then Pi's
  # default provider describes the endpoint — taken over once, on that first
  # run only, so a later run never copies back what this module wrote itself.
  # Not where Pi's config is the pipeline's: nothing of it is ours to take over.
  local prov from_pi=0
  prov=$(_t3_get LLM_PROVIDER_ID)
  if [ -z "$prov" ] && ! _t3_pi_managed; then
    prov=$(_t3_pi_value "$PI_SETTINGS" '.defaultProvider')
    from_pi=1
  fi
  if [ -n "$prov" ] && [ -f "$PI_MODELS" ] && [ "$from_pi" = 1 ]; then
    _t3_seed LLM_PROVIDER_ID "$prov" "$PI_SETTINGS"
    # shellcheck disable=SC2016  # a jq program: $prov is jq's, not the shell's
    _t3_seed LLM_BASE_URL "$(_t3_pi_value "$PI_MODELS" '.providers[$prov].baseUrl' "$prov")" "$PI_MODELS"
    local model
    model=$(_get_or LLM_MODEL_ID "$(_t3_pi_value "$PI_SETTINGS" '.defaultModel')")
    _t3_seed LLM_MODEL_ID "$model" "$PI_SETTINGS"
    if [ -n "$model" ]; then
      # shellcheck disable=SC2016  # a jq program: $prov and $model are jq's
      local sel='.providers[$prov].models[]? | select(.id == $model)'
      _t3_seed LLM_MODEL_NAME "$(_t3_pi_value "$PI_MODELS" "$sel | .name" "$prov" "$model")" "$PI_MODELS"
      _t3_seed LLM_CONTEXT_WINDOW "$(_t3_pi_value "$PI_MODELS" "$sel | .contextWindow | tostring" "$prov" "$model")" "$PI_MODELS"
      _t3_seed LLM_MAX_TOKENS "$(_t3_pi_value "$PI_MODELS" "$sel | .maxTokens | tostring" "$prov" "$model")" "$PI_MODELS"
    fi
  fi
  # A literal key in Pi's file becomes the file's key — moved, not copied: the
  # Pi side is switched to the variable name by setup_pi.
  if [ -n "$prov" ] && [ -f "$PI_MODELS" ] && [ -z "$(_t3_get LLM_API_KEY)" ] && ! _t3_pipeline_key \
    && ! _t3_pi_managed; then
    local lit
    # shellcheck disable=SC2016  # a jq program: $prov is jq's, not the shell's
    lit=$(_t3_pi_value "$PI_MODELS" '.providers[$prov].apiKey' "$prov")
    if [ -n "$lit" ] && _t3_is_literal_key "$lit"; then
      _t3_seed LLM_API_KEY "$lit" "the literal apiKey in $PI_MODELS"
    fi
  fi

  local empty=() k2
  for k2 in LLM_API_KEY LLM_BASE_URL LLM_PROVIDER_ID LLM_MODEL_ID; do
    [ -n "$(_t3_eff "$k2")" ] || empty+=("$k2")
  done
  if [ ${#empty[@]} -gt 0 ]; then
    log_warn "still to fill in, in $T3_ENV_FILE: ${empty[*]}"
    log_warn "  edit the file (the values go after '='), then:  devenv --only t3code"
  fi
  if [ -z "$(_t3_eff LLM_API_KEY)" ]; then
    log_warn "no LLM_API_KEY yet — OpenCode and Pi cannot reach the endpoint until it is set."
    log_warn "  To set it without it landing in your shell history (docs/t3code.md#the-api-key):"
    log_warn "    read -rsp 'LLM API key: ' LLM_API_KEY && export LLM_API_KEY && devenv --only t3code"
  elif [ -n "${LLM_API_KEY:-}" ] && [ "$LLM_API_KEY" != "$(_t3_eff LLM_API_KEY)" ]; then
    log_warn "the LLM_API_KEY in this shell differs from the one T3 Code and new shells use"
    log_warn "  (the pipeline's file if present, else $T3_ENV_FILE). Remove any old"
    log_warn "  'export LLM_API_KEY=' from ~/.bashrc."
  fi
  return 0
}

# _get_or KEY FALLBACK   (private) — KEY from the file, else FALLBACK.
_get_or() {
  local v
  v=$(_t3_get "$1")
  printf '%s\n' "${v:-${2-}}"
}

# _t3_is_literal_key VALUE   (private)
#   0 when VALUE looks like a key itself: not one of Pi's indirections (a
#   `$NAME` / `${NAME}` reference or a `!command`), and not a bare UPPER_CASE
#   variable name. Pi before 0.77 read a bare name as a variable; 0.77 and later
#   send it as a literal, but it is still not a key worth moving into the file.
_t3_is_literal_key() {
  case $1 in
    '!'* | '$'*) return 1 ;;
  esac
  [[ $1 =~ ^[A-Z_][A-Z0-9_]*$ ]] && return 1
  return 0
}

# ---------------------------------------------------------------------------
# 2. Shells and the service
# ---------------------------------------------------------------------------

setup_shells() {
  bashrc_dropin 56-llm.sh <"$DEVENV_HOME/config/bashrc.d/56-llm.sh" \
    || log_warn "could not install ~/.bashrc.d/56-llm.sh"

  # A login shell — `sh -lc`, how T3 Code looks providers up, and every ssh
  # login — reads ~/.profile and never ~/.bashrc.d. POSIX sh, because dash reads
  # this file too.
  ensure_block_in_file "$HOME/.profile" t3code <<'EOF' || log_warn "could not update ~/.profile"
# Agent CLIs on a login shell's PATH, and the shared LLM_* keys — T3 Code finds
# providers with `sh -lc 'command -v <cli>'`, which never reads ~/.bashrc.d.
for _devenv_d in "$HOME/.opencode/bin" "$HOME/.local/bin"; do
  case ":$PATH:" in *":$_devenv_d:"*) ;; *) [ -d "$_devenv_d" ] && PATH="$_devenv_d:$PATH" ;; esac
done
unset _devenv_d
export PATH
[ -r "$HOME/.bashrc.d/56-llm.sh" ] && . "$HOME/.bashrc.d/56-llm.sh"
EOF
  return 0
}

# _t3_user_manager   (private) — 0 when a systemd user manager answers.
_t3_user_manager() {
  os_has_systemd || return 1
  have systemctl || return 1
  systemctl --user show-environment >/dev/null 2>&1
}

# setup_service
#   The drop-in is written wherever systemd runs, whether or not t3code.service
#   exists yet: T3 Code creates the unit itself (`t3 service install`, or the
#   desktop app over SSH), and a drop-in waiting in its .d/ directory applies the
#   moment it does. `t3 service install` rewrites the unit file, never the .d/.
setup_service() {
  if ! os_has_systemd; then
    log_skip "no systemd here — no $T3_UNIT drop-in (a T3 Code server started by hand inherits your shell's LLM_* instead)"
    return 0
  fi
  ensure_dir "$T3_DROPIN_DIR" 0755 || return 0
  write_if_changed "$T3_DROPIN" 0644 <<EOF || {
# $DEVENV_TAG: the shared LLM_* keys for T3 Code and the agents it starts.
# The leading '-' makes a missing file harmless. Only these files' keys are
# added to the unit; the login shell's environment is not imported. The
# provisioning pipeline's per-host file comes LAST, so where it exists it wins.
[Service]
EnvironmentFile=-$T3_ENV_FILE
EnvironmentFile=-$T3_MANAGED_FILE
EOF
    log_warn "could not write $T3_DROPIN"
    return 0
  }
  if [ "${DEVENV_CHANGED_LAST:-0}" = 1 ]; then
    T3_RESTART_HINT=1
    if _t3_user_manager; then
      # Reloads unit definitions only. It restarts nothing.
      run systemctl --user daemon-reload || log_warn "systemctl --user daemon-reload failed"
    fi
  fi
  return 0
}

# ---------------------------------------------------------------------------
# 3. OpenCode and Pi
# ---------------------------------------------------------------------------

# _t3_have_provider_settings   (private) — 0 when the file names an endpoint.
_t3_have_provider_settings() {
  [ -n "$(_t3_eff LLM_BASE_URL)" ] && [ -n "$(_t3_eff LLM_PROVIDER_ID)" ] && [ -n "$(_t3_eff LLM_MODEL_ID)" ]
}

# _t3_num KEY DEFAULT   (private) — a numeric key from the file, else DEFAULT.
_t3_num() {
  local v
  v=$(_t3_eff "$1")
  case $v in '' | *[!0-9]*) v=$2 ;; esac
  printf '%s\n' "$v"
}

# _t3_provider_args   (private) — the jq --arg/--argjson list for the templates.
#   Every value here is non-secret; the key is only ever named, never passed.
_t3_provider_args() {
  local prov pname mname
  prov=$(_t3_eff LLM_PROVIDER_ID)
  pname=$(_t3_eff LLM_PROVIDER_NAME)
  mname=$(_t3_eff LLM_MODEL_NAME)
  T3_JQ_ARGS=(
    --arg prov "$prov"
    --arg pname "${pname:-$prov}"
    --arg url "$(_t3_eff LLM_BASE_URL)"
    --arg model "$(_t3_eff LLM_MODEL_ID)"
    --arg mname "${mname:-$(_t3_eff LLM_MODEL_ID)}"
    --argjson ctx "$(_t3_num LLM_CONTEXT_WINDOW 128000)"
    --argjson out "$(_t3_num LLM_MAX_TOKENS 32768)"
    --argjson plugins "$T3_OPENCODE_PLUGINS"
  )
}

# _t3_opencode_major   (private)
#   Prints OpenCode's major version, or nothing. The probe gets a throwaway HOME,
#   as in the ai module: `opencode --version` creates its config tree on first start.
_t3_opencode_major() {
  local bin scratch v=''
  bin=$(command -v opencode 2>/dev/null) || bin="$HOME/.opencode/bin/opencode"
  [ -x "$bin" ] || return 0
  scratch=$(devenv_tmpdir 2>/dev/null) || return 0
  v=$(HOME="$scratch" XDG_CONFIG_HOME="$scratch/config" XDG_DATA_HOME="$scratch/data" \
    XDG_STATE_HOME="$scratch/state" XDG_CACHE_HOME="$scratch/cache" \
    "$bin" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -n1) || v=''
  printf '%s\n' "${v%%.*}"
}

# setup_session_plugins
#   The two LiteLLM session-id plugins, both no-ops for every provider but the
#   shared one (they read LLM_PROVIDER_ID at runtime). The Pi extension is ours
#   even where the pipeline owns Pi's models.json: it is a file of its own.
#     ~/.pi/agent/extensions/litellm-session.ts      metadata.session_id
#     ~/.config/opencode/litellm-session/            x-litellm-session-id header
#   The OpenCode one uses the 2.x plugin API, so it is installed — and listed in
#   opencode.json — only when OpenCode is 2.x or not installed yet (the vendor
#   installer ships 2.x). T3_OPENCODE_PLUGINS is what the template lists.
T3_OPENCODE_PLUGINS='[]'
setup_session_plugins() {
  local major
  ensure_dir "$PI_AGENT_DIR/extensions" 0755 || return 0
  write_if_changed "$PI_AGENT_DIR/extensions/litellm-session.ts" 0644 \
    <"$DEVENV_HOME/config/pi/extensions/litellm-session.ts" || log_warn "could not install the Pi session extension"

  major=$(_t3_opencode_major)
  if [ -n "$major" ] && [ "$major" -lt 2 ] 2>/dev/null; then
    log_skip "OpenCode $major.x — the session plugin needs the 2.x plugin API, not installed"
    return 0
  fi
  local dir="${OPENCODE_CONFIG%/*}/litellm-session" f
  ensure_dir "$dir" 0755 || return 0
  for f in index.js package.json; do
    write_if_changed "$dir/$f" 0644 <"$DEVENV_HOME/config/opencode/litellm-session/$f" \
      || log_warn "could not install $dir/$f"
  done
  T3_OPENCODE_PLUGINS='["./litellm-session"]'
  return 0
}

# setup_opencode
#   Absent -> config/t3code/opencode.jq rendered. Present and plain JSON -> the
#   provider added if it is missing, "model" set only if unset; nothing of yours
#   changes. Present and not plain JSON (opencode.json is often JSONC, with
#   comments) -> left alone, with a note on whether it already reads the key
#   from the environment.
setup_opencode() {
  local want out
  if _t3_pipeline_key; then
    log_skip "$OPENCODE_CONFIG is owned by the provisioning pipeline on this host — not touched"
    return 0
  fi
  want=$(devenv_tmpfile) || return 0
  out=$(devenv_tmpfile) || return 0
  jq -n "${T3_JQ_ARGS[@]}" -f "$DEVENV_HOME/config/t3code/opencode.jq" >"$want" || {
    log_warn "could not render config/t3code/opencode.jq"
    return 0
  }
  if [ ! -f "$OPENCODE_CONFIG" ]; then
    cat -- "$want" >"$out"
  elif _t3_json_ok "$OPENCODE_CONFIG"; then
    jq --slurpfile want "$want" \
      '.providers = ($want[0].providers + (.providers // {}))
       | .model = (.model // $want[0].model)
       | reduce $want[0].plugins[] as $p (.; if any(.plugins[]?; . == $p) then . else .plugins = ((.plugins // []) + [$p]) end)' \
      "$OPENCODE_CONFIG" >"$out" || {
      log_warn "could not merge the provider into $OPENCODE_CONFIG"
      return 0
    }
  else
    if grep -q '{env:LLM_API_KEY}' "$OPENCODE_CONFIG" 2>/dev/null; then
      log_skip "$OPENCODE_CONFIG is JSONC and already reads {env:LLM_API_KEY} — left as it is"
      if [ "$T3_OPENCODE_PLUGINS" != '[]' ] && ! grep -q '"./litellm-session"' "$OPENCODE_CONFIG"; then
        log_info "  to send LiteLLM a session id, add \"./litellm-session\" to its \"plugins\" list"
      fi
    else
      log_warn "$OPENCODE_CONFIG is not plain JSON (comments?) — left as it is; to use the shared key"
      log_warn "  set the provider's apiKey to \"{env:LLM_API_KEY}\" (docs/t3code.md#opencode)"
    fi
    return 0
  fi
  _t3_write_private "$OPENCODE_CONFIG" <"$out" || log_warn "could not write $OPENCODE_CONFIG"
  return 0
}

# setup_pi
#   models.json: absent -> the template; present -> the provider added if it is
#   missing, and a literal apiKey EQUAL to the file's key swapped for the
#   reference "$LLM_API_KEY" (Pi interpolates `$NAME`). So is the bare
#   "LLM_API_KEY" older releases wrote, which Pi 0.77+ sends as a literal. A
#   literal that differs is left and reported — it may be a different key on
#   purpose. settings.json: defaultProvider / defaultModel filled in only when
#   unset. Neither file is touched where the pipeline's Pi marker exists.
setup_pi() {
  local prov out key cur
  if _t3_pi_managed; then
    log_skip "$PI_MODELS and $PI_SETTINGS are owned by the provisioning pipeline on this host ($T3_PI_MARKER) — not touched"
    return 0
  fi
  prov=$(_t3_eff LLM_PROVIDER_ID)
  key=$(_t3_eff LLM_API_KEY)
  out=$(devenv_tmpfile) || return 0

  if [ ! -f "$PI_MODELS" ]; then
    jq -n "${T3_JQ_ARGS[@]}" -f "$DEVENV_HOME/config/t3code/pi-models.jq" >"$out" || {
      log_warn "could not render Pi's models.json"
      return 0
    }
    _t3_write_private "$PI_MODELS" <"$out" || log_warn "could not write $PI_MODELS"
  elif _t3_json_ok "$PI_MODELS"; then
    local want
    want=$(devenv_tmpfile) || return 0
    jq -n "${T3_JQ_ARGS[@]}" -f "$DEVENV_HOME/config/t3code/pi-models.jq" >"$want" || return 0
    cur=$(jq -r --arg prov "$prov" '.providers[$prov].apiKey // empty' "$PI_MODELS" 2>/dev/null) || cur=''
    # The key travels through the ENVIRONMENT of jq, never its argv (which any
    # user can read in /proc while it runs).
    if ! T3_KEY="$key" jq --slurpfile want "$want" --arg prov "$prov" '
        .providers = ($want[0].providers + (.providers // {}))
        | if .providers[$prov].apiKey == "LLM_API_KEY"
            or ((env.T3_KEY // "") != "" and .providers[$prov].apiKey == env.T3_KEY)
          then .providers[$prov].apiKey = "$LLM_API_KEY" else . end' \
      "$PI_MODELS" >"$out"; then
      log_warn "could not merge the provider into $PI_MODELS"
      return 0
    fi
    if [ "$cur" = LLM_API_KEY ]; then
      log_info "Pi's $prov provider: the bare name LLM_API_KEY (a literal since Pi 0.77) is now \"\$LLM_API_KEY\""
    elif [ -n "$cur" ] && _t3_is_literal_key "$cur"; then
      if [ -n "$key" ] && [ "$cur" = "$key" ]; then
        log_info "Pi's $prov provider now reads \$LLM_API_KEY instead of a literal key"
      else
        log_warn "$PI_MODELS has a literal apiKey for $prov that is not the shared LLM_API_KEY —"
        log_warn "  left as it is. Set it to \"\$LLM_API_KEY\" to use the shared key."
      fi
    elif [[ $cur =~ ^[A-Z_][A-Z0-9_]*$ ]]; then
      log_warn "$PI_MODELS: $prov's apiKey is the bare name $cur, which Pi 0.77+ sends as a literal —"
      log_warn "  left as it is. Set it to \"\$$cur\" to read the variable."
    fi
    _t3_write_private "$PI_MODELS" <"$out" || log_warn "could not write $PI_MODELS"
  else
    log_warn "$PI_MODELS is not JSON jq can read — left as it is"
  fi

  if [ ! -f "$PI_SETTINGS" ]; then
    printf '{}\n' >"$out"
  elif ! _t3_json_ok "$PI_SETTINGS"; then
    log_warn "$PI_SETTINGS is not JSON jq can read — left as it is"
    return 0
  else
    cat -- "$PI_SETTINGS" >"$out"
  fi
  local merged
  merged=$(devenv_tmpfile) || return 0
  jq "${T3_JQ_ARGS[@]}" '.defaultProvider = (.defaultProvider // $prov)
    | .defaultModel = (.defaultModel // $model)' "$out" >"$merged" || return 0
  _t3_write_private "$PI_SETTINGS" <"$merged" || log_warn "could not write $PI_SETTINGS"
  return 0
}

setup_providers() {
  if ! have jq; then
    log_skip "jq is not installed — not writing the OpenCode/Pi provider"
    return 0
  fi
  if ! _t3_have_provider_settings; then
    log_skip "LLM_BASE_URL, LLM_PROVIDER_ID and LLM_MODEL_ID are not all set (in $T3_ENV_FILE) — no OpenCode/Pi provider written"
    return 0
  fi
  setup_session_plugins
  _t3_provider_args
  setup_opencode
  setup_pi
  return 0
}

# ---------------------------------------------------------------------------
# 4. Verification — read-only, never fatal
# ---------------------------------------------------------------------------

verify() {
  is_dry_run && return 0
  local missing=() c
  for c in $T3_PROVIDERS; do
    env -i HOME="$HOME" USER="${USER:-$(id -un)}" PATH=/usr/local/bin:/usr/bin:/bin \
      sh -lc "command -v $c" >/dev/null 2>&1 || missing+=("$c")
  done
  if [ ${#missing[@]} -eq 0 ]; then
    log_success "a login shell finds every provider T3 Code uses ($T3_PROVIDERS)"
  else
    log_warn "a login shell (sh -lc) does not find: ${missing[*]} — T3 Code will show them as Not found"
    log_warn "  until they are installed (devenv --only ai) or their Binary path is set in T3's settings"
  fi

  local url key code
  url=$(_t3_eff LLM_BASE_URL)
  key=$(_t3_eff LLM_API_KEY)
  if [ -n "$url" ] && [ -n "$key" ] && [ "${DEVENV_T3_VERIFY:-1}" = 1 ]; then
    code=$(LLMENV_PROBE_KEY="$key" llmenv_probe "$url") || code=''
    case $code in
      200) log_success "$url/models answers 200 with the shared LLM_API_KEY" ;;
      401 | 403) log_warn "$url/models answers $code with the shared LLM_API_KEY — the key is wrong or revoked" ;;
      '') log_warn "$url/models did not answer (DEVENV_T3_VERIFY=0 skips this probe)" ;;
      *) log_warn "$url/models answers $code" ;;
    esac
  fi
  return 0
}

report() {
  if _t3_user_manager && systemctl --user is-active -q "$T3_UNIT" 2>/dev/null \
    && [ "$T3_RESTART_HINT" = 1 ]; then
    log_info "$T3_UNIT is running with its old environment. It was NOT restarted (that ends live"
    log_info "  sessions). When it suits you:  systemctl --user restart $T3_UNIT"
  fi
  if os_has_systemd && have loginctl \
    && [ "$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || true)" = no ]; then
    log_info "lingering is off: a T3 Code service stops when your last session ends. To keep it:"
    log_info "  sudo loginctl enable-linger $(id -un)"
  fi
  log_info "sign in to each agent once, on this box: docs/t3code.md#the-providers"
}

module_main() {
  log_step "t3code host"
  setup_env_file || {
    log_step_end
    return 1
  }
  setup_shells
  setup_service
  setup_providers
  verify
  report
  log_step_end
  return 0
}

module_main "$@"
