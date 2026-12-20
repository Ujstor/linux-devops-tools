# shellcheck shell=sh
# ~/.bashrc.d/56-llm.sh — linux-devops-tools :: the shared LLM_* settings.
#
# Exports the LLM_* keys of ~/.config/t3code.env (T3CODE_ENV_FILE overrides it):
# the one owner-only file that also feeds t3code.service through its systemd
# drop-in. OpenCode reads {env:LLM_API_KEY}, Pi reads "$LLM_API_KEY", so a key set
# there works in a terminal and under T3 Code alike.
#
# POSIX sh on purpose: ~/.profile's managed block sources this same file, so a
# non-interactive login shell (`sh -lc`, which is how T3 Code looks providers
# up) gets the key as well. Owned by modules/66-t3code.sh.
#
# PRECEDENCE: a host the provisioning pipeline configured has its own owner-only
# ~/.config/a2a/env.local (T3CODE_MANAGED_ENV_FILE overrides the path). It is
# read AFTER ours, so its LLM_API_KEY and LLM_API_BASE win; ours is the fallback
# for every box the pipeline does not manage.
#
# It READS the files, it never sources them: only the listed names are exported,
# nothing in them is executed, and a file owned by someone else is ignored. The
# file wins over an older `export LLM_API_KEY=` earlier in ~/.bashrc; one later in
# ~/.bashrc still wins over the file — remove it once the key is in the file.

# _devenv_llm_load FILE
#   Exports the allowed keys of FILE. Later files win, so the managed one is
#   loaded last.
_devenv_llm_load() {
  # -O is not in POSIX, but dash, bash, busybox ash and ksh all implement it.
  # shellcheck disable=SC3067
  [ -f "$1" ] && [ -r "$1" ] && [ -O "$1" ] || return 0
  while IFS= read -r _devenv_llm_line || [ -n "$_devenv_llm_line" ]; do
    # A file meant to be sourced may say `export KEY=…`; it reads the same.
    _devenv_llm_line=${_devenv_llm_line#export }
    case $_devenv_llm_line in
      LLM_API_KEY=* | LLM_BASE_URL=* | LLM_PROVIDER_ID=* | LLM_PROVIDER_NAME=* | \
        LLM_MODEL_ID=* | LLM_MODEL_NAME=* | LLM_CONTEXT_WINDOW=* | LLM_MAX_TOKENS=* | \
        LLM_API_BASE=*) ;;
      *) continue ;;
    esac
    _devenv_llm_key=${_devenv_llm_line%%=*}
    _devenv_llm_val=${_devenv_llm_line#*=}
    case $_devenv_llm_val in
      \"*\") _devenv_llm_val=${_devenv_llm_val#\"} _devenv_llm_val=${_devenv_llm_val%\"} ;;
      \'*\') _devenv_llm_val=${_devenv_llm_val#\'} _devenv_llm_val=${_devenv_llm_val%\'} ;;
    esac
    [ -n "$_devenv_llm_val" ] || continue
    eval "$_devenv_llm_key=\$_devenv_llm_val"
    # shellcheck disable=SC2163  # exporting the variable NAMED by the key, on purpose
    export "$_devenv_llm_key"
    # The pipeline's file names the endpoint LLM_API_BASE.
    if [ "$_devenv_llm_key" = LLM_API_BASE ]; then
      LLM_BASE_URL=$_devenv_llm_val
      export LLM_BASE_URL
    fi
  done <"$1"
}

_devenv_llm_load "${T3CODE_ENV_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/t3code.env}"
# A host configured by the provisioning pipeline carries its own per-host key
# file. When it exists it is preferred: its key and base URL override ours.
_devenv_llm_load "${T3CODE_MANAGED_ENV_FILE:-$HOME/.config/a2a/env.local}"
unset -f _devenv_llm_load
unset _devenv_llm_line _devenv_llm_key _devenv_llm_val
