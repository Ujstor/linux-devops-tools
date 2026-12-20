# shellcheck shell=bash
# lib/llmenv.sh — the one owner-only file that holds the shared LLM endpoint
# settings and its API key, ~/.config/t3code.env.
#
# WHY ONE FILE. Three consumers need the same key and none of them shares an
# environment with another:
#   * interactive shells           ~/.bashrc.d/56-llm.sh exports the LLM_* keys
#   * login shells (sh -lc)        ~/.profile's managed block sources the same
#                                  fragment — T3 Code resolves providers there
#   * t3code.service and every     a systemd drop-in, EnvironmentFile=-<file>
#     agent it starts              (systemd hands the unit's environment down to
#                                  the server, its process launcher and each
#                                  provider it spawns)
# OpenCode's config says {env:LLM_API_KEY} and Pi's says "$LLM_API_KEY" (Pi
# interpolates `$NAME` / `${NAME}`; a bare name is a literal since Pi 0.77), so
# the key itself is in exactly ONE place and never in a config file.
#
# FORMAT: KEY=VALUE, one per line, literal — no quotes needed, no expansion, `#`
# comments. That is the common subset of what systemd's EnvironmentFile= and the
# POSIX loader in 56-llm.sh both read the same way, so values are restricted to
# characters both agree on (envfile_valid_value).
#
# THE SECRET NEVER REACHES A LOG. No function here prints a value it was given
# or read, except envfile_get to its own stdout, which callers capture. The file
# is created 0600 from the first byte (mktemp, in the same directory, then
# rename), and a re-run that changes nothing does not touch it.

[ -n "${_DEVENV_LLMENV:-}" ] && return 0
_DEVENV_LLMENV=1

# The keys this repository reads and writes. Anything else in the file is the
# user's and is preserved untouched, but it is not exported by 56-llm.sh.
# shellcheck disable=SC2034  # read by modules/66-t3code.sh
LLMENV_KEYS='LLM_API_KEY LLM_BASE_URL LLM_PROVIDER_ID LLM_PROVIDER_NAME LLM_MODEL_ID LLM_MODEL_NAME LLM_CONTEXT_WINDOW LLM_MAX_TOKENS'

# llmenv_file
#   Prints the path of the shared file. T3CODE_ENV_FILE overrides it.
llmenv_file() {
  printf '%s\n' "${T3CODE_ENV_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/t3code.env}"
}

# llmenv_managed_file
#   Prints the path of the per-host key file the provisioning pipeline writes on
#   the hosts it manages (LLM_API_KEY, LLM_API_BASE). Each value it HAS is
#   PREFERRED over llmenv_file's: it is loaded after it by the shells and the
#   service. Whether the pipeline also owns the OpenCode config is
#   llmenv_pipeline_configured's question, not this file's existence.
#   T3CODE_MANAGED_ENV_FILE overrides the path.
llmenv_managed_file() {
  printf '%s\n' "${T3CODE_MANAGED_ENV_FILE:-$HOME/.config/a2a/env.local}"
}

# llmenv_pipeline_configured
#   0 when the provisioning pipeline configured this host's LLM access: its
#   per-host file exists AND holds a non-empty LLM_API_KEY. A file without a key
#   is the pipeline's for other settings (telemetry keys, say) and does not make
#   the host pipeline-configured: the module then still owns opencode.json, and
#   our own key is the one in use. Read-only.
llmenv_pipeline_configured() {
  envfile_get "$(llmenv_managed_file)" LLM_API_KEY >/dev/null 2>&1
}

# llmenv_pi_marker
#   Prints the path of the marker the provisioning pipeline leaves where IT owns
#   Pi's models.json and settings.json. While it exists the module writes neither
#   and seeds nothing from them: one owner per file. T3CODE_PI_MANAGED_MARKER
#   overrides the path.
llmenv_pi_marker() {
  printf '%s\n' "${T3CODE_PI_MANAGED_MARKER:-$HOME/.config/a2a/pi.managed}"
}

# llmenv_get KEY
#   KEY's EFFECTIVE value: the managed file's (LLM_BASE_URL also as its
#   LLM_API_BASE) when it has one, else llmenv_file's. Status 1 when neither does.
llmenv_get() {
  local key=${1:?llmenv_get: KEY required} m
  m=$(llmenv_managed_file)
  envfile_get "$m" "$key" 2>/dev/null && return 0
  if [ "$key" = LLM_BASE_URL ]; then
    envfile_get "$m" LLM_API_BASE 2>/dev/null && return 0
  fi
  envfile_get "$(llmenv_file)" "$key" 2>/dev/null
}

# envfile_valid_value VALUE
#   0 when VALUE is non-empty and made only of characters systemd and a POSIX
#   `read` treat identically when unquoted: no quotes, backslash, `$`, backtick,
#   `#`, tab or newline, and no space at either end (both strip those). A space
#   INSIDE is fine — a model's display name has them. API keys, URLs and model
#   ids all fit.
envfile_valid_value() {
  local v=${1-} nl=$'\n' tab=$'\t'
  [ -n "$v" ] || return 1
  case $v in
    ' '* | *' ' | *"$nl"* | *"$tab"* | *\"* | *\'* | *\\* | *\$* | *\`* | *'#'*) return 1 ;;
  esac
  return 0
}

# envfile_get FILE KEY
#   Prints KEY's value (the LAST assignment wins, as in systemd), with one layer
#   of matching surrounding quotes removed. Returns 1 when the file or the key is
#   absent or the value is empty. Read-only; runs under --dry-run.
envfile_get() {
  local f=${1:?envfile_get: FILE required} key=${2:?envfile_get: KEY required}
  local line v='' found=1
  [ -r "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line#"${line%%[![:space:]]*}"}
    # A shell-style `export KEY=…` line (files meant to be sourced) reads the same.
    line=${line#export }
    case $line in
      "$key="*)
        v=${line#"$key="}
        v=${v%"${v##*[![:space:]]}"}
        case $v in
          \"*\") v=${v#\"} v=${v%\"} ;;
          \'*\') v=${v#\'} v=${v%\'} ;;
        esac
        found=0
        ;;
    esac
  done <"$f"
  if [ "$found" != 0 ] || [ -z "$v" ]; then
    return 1
  fi
  printf '%s\n' "$v"
}

# envfile_secure FILE
#   Makes FILE 0600 when it is wider. Refuses (returns 1) when it is not owned by
#   the current user — a key file someone else owns is not ours to tighten or
#   fill. Honours --dry-run. Returns 0 when FILE is absent.
envfile_secure() {
  local f=${1:?envfile_secure: FILE required} mode
  [ -e "$f" ] || return 0
  if [ ! -O "$f" ]; then
    log_error "$f is not owned by $(id -un) — refusing to use it for a secret"
    return 1
  fi
  mode=$(stat -c '%a' -- "$f" 2>/dev/null) || mode=''
  if [ "$mode" != 600 ]; then
    run chmod 0600 -- "$f" || return 1
    log_info "tightened $f to mode 0600 (was ${mode:-unknown})"
  fi
  return 0
}

# envfile_set FILE KEY VALUE
#   Sets KEY=VALUE in FILE, keeping every other line — comments, the user's own
#   keys — exactly as it was. The first KEY= line is rewritten in place and any
#   later duplicate dropped; a missing key is appended. FILE and its directory are
#   created owner-only. Identical content -> nothing is written.
#   Logs the KEY, never the VALUE. Honours --dry-run. Returns 1 on an invalid
#   value or a write failure.
envfile_set() {
  local f=${1:?envfile_set: FILE required} key=${2:?envfile_set: KEY required} val=${3-}
  local dir tmp line done_=0
  if ! envfile_valid_value "$val"; then
    log_error "refusing to write $key to $f: the value is empty, has a quote, \\, \$, \`, #, a tab or a newline, or starts/ends with a space"
    return 1
  fi
  if [ "$(envfile_get "$f" "$key" 2>/dev/null || true)" = "$val" ]; then
    return 0
  fi
  if is_dry_run; then
    log_dryrun "set $key in $f (mode 0600)"
    changed "set $key in $f"
    return 0
  fi
  envfile_secure "$f" || return 1
  dir=$(dirname -- "$f")
  if [ ! -d "$dir" ]; then
    (umask 077 && mkdir -p -- "$dir") || return 1
  fi
  # mktemp creates 0600 — the secret is never in a file anyone else can read,
  # not even for the instant before a chmod.
  tmp=$(mktemp "$dir/.${f##*/}.XXXXXX") || return 1
  {
    if [ -f "$f" ]; then
      while IFS= read -r line || [ -n "$line" ]; do
        case ${line#"${line%%[![:space:]]*}"} in
          "$key="*)
            [ "$done_" = 1 ] && continue
            printf '%s=%s\n' "$key" "$val"
            done_=1
            ;;
          *) printf '%s\n' "$line" ;;
        esac
      done <"$f"
    fi
    [ "$done_" = 1 ] || printf '%s=%s\n' "$key" "$val"
  } >"$tmp" || {
    rm -f -- "$tmp"
    return 1
  }
  if ! chmod 0600 -- "$tmp" || ! mv -f -- "$tmp" "$f"; then
    rm -f -- "$tmp"
    return 1
  fi
  log_success "set $key in $f"
  changed "set $key in $f"
  return 0
}

# envfile_ensure_keys FILE KEY…
#   Appends an empty `KEY=` placeholder for every KEY that has no line at all in
#   FILE — commented example lines do not count — so a file created by an older
#   template still shows every key to fill in. Never changes an existing line.
#   Owner-only, atomic. Honours --dry-run. Returns 1 on a write failure.
envfile_ensure_keys() {
  local f=${1:?envfile_ensure_keys: FILE required} key line missing=() dir tmp
  shift
  [ -f "$f" ] || return 0
  for key in "$@"; do
    local found=0
    while IFS= read -r line || [ -n "$line" ]; do
      line=${line#"${line%%[![:space:]]*}"}
      line=${line#export }
      case $line in "$key="*) found=1 && break ;; esac
    done <"$f"
    [ "$found" = 1 ] || missing+=("$key")
  done
  [ ${#missing[@]} -gt 0 ] || return 0
  if is_dry_run; then
    log_dryrun "add empty placeholder(s) to $f: ${missing[*]}"
    changed "placeholders in $f"
    return 0
  fi
  envfile_secure "$f" || return 1
  dir=$(dirname -- "$f")
  tmp=$(mktemp "$dir/.${f##*/}.XXXXXX") || return 1
  if ! {
    cat -- "$f"
    printf '\n# Added by linux-devops-tools — fill in the values after =\n'
    for key in "${missing[@]}"; do printf '%s=\n' "$key"; done
  } >"$tmp" || ! chmod 0600 -- "$tmp" || ! mv -f -- "$tmp" "$f"; then
    rm -f -- "$tmp"
    return 1
  fi
  log_info "added empty placeholder(s) to $f: ${missing[*]}"
  changed "placeholders in $f"
  return 0
}

# envfile_create FILE
#   Payload on stdin: the commented template. Writes it ONLY when FILE is absent,
#   owner-only from creation. Honours --dry-run. Returns 0.
envfile_create() {
  local f=${1:?envfile_create: FILE required} dir tmp
  if [ -e "$f" ]; then
    cat >/dev/null
    return 0
  fi
  if is_dry_run; then
    cat >/dev/null
    log_dryrun "create $f (mode 0600)"
    changed "create $f"
    return 0
  fi
  dir=$(dirname -- "$f")
  if [ ! -d "$dir" ]; then
    (umask 077 && mkdir -p -- "$dir") || return 1
  fi
  tmp=$(mktemp "$dir/.${f##*/}.XXXXXX") || return 1
  if ! cat >"$tmp" || ! chmod 0600 -- "$tmp" || ! mv -f -- "$tmp" "$f"; then
    rm -f -- "$tmp"
    return 1
  fi
  log_success "created $f (mode 0600)"
  changed "create $f"
  return 0
}

# llmenv_probe BASE_URL
#   GET BASE_URL/models with the key from $LLMENV_PROBE_KEY and print the HTTP
#   status, or nothing when there was no answer. The Authorization header is fed
#   to curl on a file descriptor (`-H @fd`), so the key is never in an argv that
#   `ps` could show. Read-only; returns 1 when curl is absent.
llmenv_probe() {
  local url=${1:?llmenv_probe: BASE_URL required} code
  have curl || return 1
  [ -n "${LLMENV_PROBE_KEY:-}" ] || return 1
  code=$(curl -sS -o /dev/null -w '%{http_code}' --proto '=https,http' --max-time 15 \
    -H @/dev/fd/3 -- "${url%/}/models" 3<<<"Authorization: Bearer $LLMENV_PROBE_KEY" 2>/dev/null) || code=''
  case $code in 000 | '') return 0 ;; esac
  printf '%s\n' "$code"
}
