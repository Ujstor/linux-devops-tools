#!/usr/bin/env bash
# meta: name=ai
# meta: desc=the T3 Code agent CLIs (claude, codex, opencode, pi, muse, agy) as base installs, plus the opt-in crush
# meta: profiles=devops,full,ai
# meta: os=any
# meta: needs=
# meta: root=no
#
# USER REQUIREMENT #5 and MUST-FIX P4, verified on the live box:
#
#   ~/.local/bin/claude -> ~/.local/share/claude/versions/2.1.267
#   ~/.local/share/claude/versions/ holds 2.1.259 .260 .263 .266 .267
#   `npm ls -g @anthropic-ai/claude-code` -> EMPTY
#
# Claude Code is installed here by its NATIVE installer and it is part of the
# DEFAULT profile, not an opt-in. The old scripts/tools.sh installed it with
# `npm install -g @anthropic-ai/claude-code` (and fell back to `sudo npm -g`,
# which drops root-owned files into a system prefix with no uninstall story) —
# that is the wrong path and it is gone.
#
# This module INSTALLS IF ABSENT and then leaves it alone. Claude Code updates
# itself: the five versions in versions/ are its own doing. Nothing here ever
# runs `claude update`, and nothing here ever wraps the installer in sudo — the
# installer itself refuses that, because under sudo everything would land in
# root's home and the `claude` command would not work from the user's shell.
#
# opencode is a BASE install on exactly the same terms: its vendor installer,
# install if absent, never upgraded or sudo-wrapped here. It was opt-in until it
# joined the default profile beside Claude Code. crush is still opt-in: it needs
# INSTALL_AI_AGENTS=1, which `--profile ai` sets.
#
# THE T3 CODE PROVIDER SET. T3 Code drives an agent CLI that is installed and
# signed in ON THE MACHINE ITS SERVER RUNS ON, and it looks the CLI up on a
# non-interactive LOGIN shell's PATH (`sh -lc 'command -v codex'`). So every
# server this repository configures carries all six built-in providers T3 Code
# is used with here:
#
#   claude    Claude Code   native installer -> ~/.local/bin/claude
#   codex     Codex         native installer -> ~/.local/bin/codex
#   opencode  OpenCode      native installer -> ~/.opencode/bin/opencode
#   pi        Pi            npm (nvm's node) + a ~/.local/bin/pi launcher
#   muse      Muse Code     native installer -> ~/.local/bin/muse
#   agy       Antigravity   native installer -> ~/.local/bin/agy
#
# All of them update themselves (`codex`, `muse` and `agy` in the background,
# `pi update`), so the native ones are INSTALL IF ABSENT, like Claude Code. Pi is
# the exception that is version-gated: it is an npm package, so a box below
# PI_VERSION is moved up to it on the next run.
#
# Signing in is NEVER done here — every one of them needs a browser or a device
# code. docs/t3code.md lists the one command per CLI. The `t3code` module wires
# the shared LLM_API_KEY into OpenCode and Pi so those two need no login at all.
#
# No vendor installer is allowed to edit a dotfile (D4): each one either skips
# its PATH step when its directory is already on PATH, takes a flag, or — agy,
# whose installer hard-codes `agy install` — runs with a throwaway HOME so the
# profile it edits is not yours.
set -euo pipefail
source "${DEVENV_HOME:?}/lib/common.sh"

LOCAL_BIN="$HOME/.local/bin"
OPENCODE_BIN="$HOME/.opencode/bin"
PI_NPM_PACKAGE="@earendil-works/pi-coding-agent"

# ---------------------------------------------------------------------------
# Claude Code — base
# ---------------------------------------------------------------------------

claude_present() {
  have claude && return 0
  [ -x "$LOCAL_BIN/claude" ]
}

install_claude() {
  if claude_present; then
    local v=''
    v=$(bin_version "${LOCAL_BIN}/claude" --version 2>/dev/null) || v=''
    log_skip "claude is already installed${v:+ ($v)} — it self-updates, so this repo leaves it alone"
    return 0
  fi

  # The installer takes ONE optional positional argument: stable | latest | X.Y.Z.
  # CLAUDE_CODE_CHANNEL in versions.env is that argument.
  sh_installer_run "https://claude.ai/install.sh" \
    --reason 'Anthropic serves this installer from a rolling URL and it verifies the sha256 of the binary it downloads against a signed manifest; there is no stable per-release digest of the wrapper to pin' \
    -- "${CLAUDE_CODE_CHANNEL:-stable}" \
    || {
      log_error "the Claude Code installer failed"
      return 1
    }
  changed "claude code (${CLAUDE_CODE_CHANNEL:-stable})"
  return 0
}

# report_npm_claude
#   If a previous run of the OLD repo left the npm package behind, both are on
#   PATH and it is not obvious which one runs. Reported, never removed (S9).
report_npm_claude() {
  have npm || return 0
  # Captured into a variable rather than piped into `grep -q`: grep would exit on
  # the first match, npm would die of SIGPIPE, and `set -o pipefail` would turn a
  # genuine hit into a miss.
  local globals=''
  globals=$(npm ls -g --depth=0 --parseable 2>/dev/null) || globals=''
  case $globals in
    *'/@anthropic-ai/claude-code'*) ;;
    *) return 0 ;;
  esac
  log_warn "@anthropic-ai/claude-code is ALSO installed as a global npm package."
  log_warn "  That is the old scripts/tools.sh path. The native install in ~/.local/bin is"
  log_warn "  the supported one and the only one that self-updates."
  log_warn "  To remove the npm copy:  npm uninstall -g @anthropic-ai/claude-code"
  return 0
}

# ---------------------------------------------------------------------------
# opencode — base
# ---------------------------------------------------------------------------

# install_opencode
#   Claude Code's terms exactly: the vendor installer when opencode is absent,
#   nothing at all once it is present — `opencode upgrade` moves it on, this
#   repository never does. Returns 1 when the installer fails, which fails the
#   module the same way a failed Claude Code install does.
install_opencode() {
  if have opencode || [ -x "$OPENCODE_BIN/opencode" ]; then
    local v='' scratch
    # `opencode --version` creates ~/.config/opencode and ~/.local/{share,state}/
    # opencode on its first start, so a second run that only REPORTS the version
    # changed the home directory (fedora:44, pipeline 65171). The probe gets a
    # throwaway HOME and XDG tree under the run's scratch directory.
    scratch=$(devenv_tmpdir 2>/dev/null) || scratch=''
    if [ -n "$scratch" ]; then
      v=$(HOME="$scratch" XDG_CONFIG_HOME="$scratch/config" XDG_DATA_HOME="$scratch/data" \
        XDG_STATE_HOME="$scratch/state" XDG_CACHE_HOME="$scratch/cache" \
        bin_version "$OPENCODE_BIN/opencode" --version 2>/dev/null) || v=''
    fi
    log_skip "opencode is already installed${v:+ ($v)} — 'opencode upgrade' moves it, so this repo leaves it alone"
    return 0
  fi
  local args=(--no-modify-path) want=${OPENCODE_VERSION:-latest} tag
  # `latest` is resolved HERE, through github.com/<repo>/releases/latest — a
  # redirect, not the API. Left to itself the installer asks api.github.com,
  # whose unauthenticated limit is 60 requests an hour per address: thirteen CI
  # jobs behind one egress address exhausted it and the installer died with
  # "Failed to fetch version information" (pipeline 65170, Fedora 43/44). A
  # failed resolution falls back to the installer's own lookup.
  case $want in
    latest | '')
      if ! is_dry_run && tag=$(gh_latest_tag anomalyco/opencode 2>/dev/null) && [ -n "$tag" ]; then
        args+=(--version "${tag#v}")
      fi
      ;;
    *) args+=(--version "${want#v}") ;;
  esac
  # --no-modify-path: the installer would otherwise append its PATH line to
  # ~/.bashrc and ~/.zshrc. ~/.bashrc.d/70-tools.sh already adds
  # ~/.opencode/bin, [ -d ]-guarded (D4: nothing appends to a dotfile).
  # The vendor URL redirects to the current upstream repository; it is
  # deliberately not resolved to a github.com/<owner>/<repo> here, because that
  # owner has already changed once.
  sh_installer_run "https://opencode.ai/install" \
    --reason 'opencode publishes only this installer URL, with no per-release digest of it, and the installer does not checksum the archive it downloads' \
    -- "${args[@]}" \
    || {
      log_error "the opencode installer failed"
      return 1
    }
  changed "opencode ${OPENCODE_VERSION:-latest}"
  return 0
}

# install_opencode_cli_config
#   config/opencode/cli.json holds the fleet's opencode TUI defaults:
#   "mouse": false, so a drag reaches tmux-yank and the wheel reaches tmux's
#   OpenCode scroll bindings instead of OpenCode's own mouse capture, and
#   session.permissions "autoaccept", so no session stops on a permission
#   prompt (configured deny rules and policies still apply).
#   Absent -> written verbatim. Present -> OpenCode rewrites this file itself
#   (its settings dialog), so only the keys shipped here are merged in with jq,
#   and only when one differs. DEVENV_KEEP_LOCAL=1 leaves an existing file
#   alone. A file jq cannot parse is reported, never rewritten. Always returns 0.
install_opencode_cli_config() {
  local src="$DEVENV_HOME/config/opencode/cli.json" dest merged
  dest="${XDG_CONFIG_HOME:-$HOME/.config}/opencode/cli.json"
  [ -f "$src" ] || {
    log_warn "$src is missing from this checkout"
    return 0
  }

  if [ ! -f "$dest" ]; then
    ensure_dir "${dest%/*}" 0755 || return 0
    write_if_changed "$dest" 0644 <"$src" || log_warn "could not write $dest"
    return 0
  fi

  if [ "${DEVENV_KEEP_LOCAL:-0}" = 1 ]; then
    log_skip "DEVENV_KEEP_LOCAL=1 — leaving $dest exactly as it is"
    return 0
  fi
  if ! have jq; then
    log_warn "jq is not installed — cannot merge the shipped settings into $dest"
    log_warn "  merge $src into it by hand"
    return 0
  fi

  if jq -e --slurpfile want "$src" '. == (. * ($want[0] | del(."$schema")))' \
    "$dest" >/dev/null 2>&1; then
    log_debug "$dest already carries every setting this repo ships"
    return 0
  fi
  merged=$(devenv_tmpfile) || return 0
  if ! jq --slurpfile want "$src" '. * ($want[0] | del(."$schema"))' "$dest" >"$merged" 2>/dev/null \
    || [ ! -s "$merged" ]; then
    log_warn "$dest is not JSON that jq can read — leaving it alone"
    log_warn "  merge $src into it by hand"
    return 0
  fi
  write_if_changed "$dest" 0644 <"$merged" || log_warn "could not write $dest"
  return 0
}

# ---------------------------------------------------------------------------
# The rest of the T3 Code provider set — base
# ---------------------------------------------------------------------------

# _ai_path_env   (private)
#   Prints PATH=<~/.local/bin first>:$PATH. Handed to the native installers that
#   skip their dotfile PATH edit when their directory is already on PATH (codex,
#   muse): ~/.bashrc.d/10-path.sh puts ~/.local/bin there in every shell anyway.
_ai_path_env() {
  case ":$PATH:" in
    *":$LOCAL_BIN:"*) printf 'PATH=%s\n' "$PATH" ;;
    *) printf 'PATH=%s:%s\n' "$LOCAL_BIN" "$PATH" ;;
  esac
}

# _ai_present NAME
#   0 when NAME is on PATH or already sits in ~/.local/bin.
_ai_present() {
  have "$1" && return 0
  [ -x "$LOCAL_BIN/$1" ]
}

# install_codex
#   OpenAI's native installer, into ~/.local/bin. CODEX_VERSION is `latest` or
#   X.Y.Z (the installer's --release). Install if absent: Codex updates itself.
install_codex() {
  if _ai_present codex; then
    log_skip "codex is already installed — it self-updates, so this repo leaves it alone"
    return 0
  fi
  local args=()
  case ${CODEX_VERSION:-latest} in
    latest | '') ;;
    *) args=(--release "${CODEX_VERSION#v}") ;;
  esac
  ensure_dir "$LOCAL_BIN" 0755 || return 1
  sh_installer_run "https://chatgpt.com/codex/install.sh" \
    --reason 'OpenAI serves this installer from a rolling URL with no per-release digest of the script; it verifies the binary it downloads itself' \
    --shell sh \
    --env "$(_ai_path_env)" --env CODEX_NON_INTERACTIVE=1 --env "CODEX_INSTALL_DIR=$LOCAL_BIN" \
    -- ${args[0]+"${args[@]}"} \
    || {
      log_error "the Codex installer failed"
      return 1
    }
  changed "codex ${CODEX_VERSION:-latest}"
  return 0
}

# install_muse
#   Meta's Muse Code installer, into ~/.local/bin. Install if absent: the
#   launcher carries its own updater.
install_muse() {
  if _ai_present muse; then
    log_skip "muse is already installed — it self-updates, so this repo leaves it alone"
    return 0
  fi
  ensure_dir "$LOCAL_BIN" 0755 || return 1
  sh_installer_run "https://dev.meta.ai/install.sh" \
    --reason 'Meta publishes only this installer URL; the installer checks the launcher against the digest the server advertises' \
    --env "$(_ai_path_env)" --env "MUSE_INSTALL_DIR=$LOCAL_BIN" \
    || {
      log_error "the Muse Code installer failed"
      return 1
    }
  changed "muse code"
  return 0
}

# install_agy
#   Google's Antigravity CLI, into ~/.local/bin. Its installer always ends with
#   `agy install`, which appends to the shell profile and purges aliases there,
#   and it forwards none of agy's own --skip-path/--skip-aliases. So it runs with
#   HOME pointed at a throwaway directory and --dir naming the real ~/.local/bin:
#   the binary lands where it belongs, the profile it edits is the scratch one.
#   Install if absent: agy updates itself in the background.
install_agy() {
  if _ai_present agy; then
    log_skip "agy is already installed — it self-updates, so this repo leaves it alone"
    return 0
  fi
  local fakehome
  fakehome=$(devenv_tmpdir) || return 1
  ensure_dir "$LOCAL_BIN" 0755 || return 1
  sh_installer_run "https://antigravity.google/cli/install.sh" \
    --reason 'Google publishes only this installer URL; the installer checks the binary it downloads against its release manifest' \
    --env "HOME=$fakehome" --env "$(_ai_path_env)" \
    -- --dir "$LOCAL_BIN" \
    || {
      log_error "the Antigravity CLI installer failed"
      return 1
    }
  # Its closing "installed successfully at …" line comes from `agy install` and
  # names the throwaway HOME. What counts is the binary --dir put in place.
  if ! is_dry_run; then
    if [ ! -x "$LOCAL_BIN/agy" ]; then
      log_error "the Antigravity installer reported success, but $LOCAL_BIN/agy is not there"
      return 1
    fi
    log_success "agy is at $LOCAL_BIN/agy (the installer's own message names its throwaway HOME)"
  fi
  changed "antigravity cli (agy)"
  return 0
}

# _pi_npm   (private)
#   Prints the npm to install Pi with: the one in nvm's newest node of the
#   NODE_VERSION line (lang-node installs it earlier in this same run, after the
#   shell that launched us computed its PATH, and nvm is never loaded in a
#   module), else whatever npm is on PATH. Returns 1 when there is none.
_pi_npm() {
  local dir=${NVM_DIR:-${NVM_DIR_DEFAULT:-$HOME/.config/nvm}} found=''
  if [ -d "$dir/versions/node" ]; then
    found=$(find "$dir/versions/node" -mindepth 1 -maxdepth 1 -type d -name "v${NODE_VERSION:-}*" 2>/dev/null \
      | sort -V | tail -n1) || found=''
  fi
  if [ -n "$found" ] && [ -x "$found/bin/npm" ]; then
    printf '%s\n' "$found/bin/npm"
    return 0
  fi
  command -v npm 2>/dev/null
}

# _pi_installed_version NPM   (private)
#   Prints the globally installed version of Pi's npm package, or nothing.
_pi_installed_version() {
  local npm=$1 out=''
  # npm is a node script: its own node has to be first on PATH.
  out=$(PATH="${npm%/*}:$PATH" "$npm" ls -g --depth=0 --json "$PI_NPM_PACKAGE" 2>/dev/null) || out=${out:-}
  [ -n "$out" ] || return 0
  if have jq; then
    printf '%s\n' "$out" | jq -r --arg p "$PI_NPM_PACKAGE" '.dependencies[$p].version // empty' 2>/dev/null || true
  fi
}

# _pi_launcher NODE_BIN   (private)
#   Writes ~/.local/bin/pi: a three-line launcher that runs the npm-installed Pi
#   with its own node first on PATH. nvm's bin directory is only on PATH in a
#   shell that loaded nvm, and T3 Code resolves providers through a login shell
#   that never does — without this, `pi` is "Not found" there. A ~/.local/bin/pi
#   that is NOT ours (Pi's own managed install, say) is left alone.
_pi_launcher() {
  local nodebin=$1 dest="$LOCAL_BIN/pi"
  if [ -e "$dest" ] && ! grep -q "$DEVENV_TAG" "$dest" 2>/dev/null; then
    log_skip "$dest exists and is not ours — leaving it as the pi command"
    return 0
  fi
  ensure_dir "$LOCAL_BIN" 0755 || return 0
  write_if_changed "$dest" 0755 <<EOF || log_warn "could not write $dest"
#!/bin/sh
# $DEVENV_TAG: Pi from nvm's node, for shells that never load nvm (T3 Code over SSH).
PATH='$nodebin':\$PATH
export PATH
exec '$nodebin/pi' "\$@"
EOF
  return 0
}

# install_pi
#   Pi (earendil-works/pi-coding-agent) from npm, into the nvm-owned global
#   prefix — the install T3 Code documents, with --ignore-scripts as it says.
#   Version-gated on PI_VERSION: absent or older -> npm install -g <pkg>@PI_VERSION.
#   T3 Code needs Node.js 22.19+, which NODE_VERSION (24) satisfies. Returns 1 when
#   npm exists and the install fails; a box with no npm yet is a skip.
install_pi() {
  local npm nodebin cur want=${PI_VERSION:?PI_VERSION is not set}
  if ! npm=$(_pi_npm); then
    log_skip "pi is installed with npm and there is no npm yet — run --only lang-node first"
    return 0
  fi
  case $npm in
    "${NVM_DIR:-$HOME/.config/nvm}"/* | "$HOME"/*) ;;
    *)
      log_warn "npm at $npm is not user-owned — not installing pi (this repo never runs 'sudo npm -g')"
      return 0
      ;;
  esac
  nodebin=$(dirname -- "$npm")
  cur=$(_pi_installed_version "$npm")
  if [ -n "$cur" ] && version_ge "$cur" "$want"; then
    log_skip "pi is already $cur"
  else
    [ -n "$cur" ] && log_info "pi $cur -> $want"
    run env "PATH=$nodebin:$PATH" "$npm" install -g --ignore-scripts "$PI_NPM_PACKAGE@$want" || {
      log_error "npm install -g $PI_NPM_PACKAGE@$want failed"
      return 1
    }
    changed "pi $want"
  fi
  [ -x "$nodebin/pi" ] || is_dry_run || {
    log_warn "pi is not at $nodebin/pi after the install — no launcher written"
    return 0
  }
  _pi_launcher "$nodebin"
  return 0
}

# ---------------------------------------------------------------------------
# The opt-in agents
# ---------------------------------------------------------------------------

install_crush() {
  if have crush; then
    log_skip "crush is already installed ($(command -v crush))"
    return 0
  fi
  # go_ensure_path, not `have go`: /usr/local/go may have been installed earlier in
  # this same run, after the shell that launched us computed its PATH.
  if ! go_ensure_path; then
    log_skip "crush is built with 'go install' and go is not on PATH — run --only lang-go first"
    return 0
  fi
  go_install "github.com/charmbracelet/crush@${CRUSH_VERSION:?}" crush \
    || log_warn "could not install crush"
  return 0
}

install_agents() {
  if [ "${INSTALL_AI_AGENTS:-0}" != 1 ]; then
    log_skip "crush is opt-in: use --profile ai, or INSTALL_AI_AGENTS=1"
    return 0
  fi
  install_crush
  return 0
}

module_main() {
  log_step "ai agents"

  # Every base install is attempted even when an earlier one fails: one vendor's
  # installer being down is no reason to go without the other agents.
  local failed=()
  install_claude || failed+=("Claude Code")
  report_npm_claude
  install_opencode || failed+=(opencode)
  install_opencode_cli_config
  install_codex || failed+=(Codex)
  install_pi || failed+=(Pi)
  install_muse || failed+=("Muse Code")
  install_agy || failed+=(Antigravity)
  install_agents

  # Both native installers put their binary somewhere the PATH this process
  # inherited may not reach yet — ~/.local/bin, which ~/.bashrc.d/10-path.sh
  # prepends, and ~/.opencode/bin, which 70-tools.sh does. Say so, because that is
  # the one confusing failure mode.
  if ! have claude && [ -x "$LOCAL_BIN/claude" ]; then
    log_info "claude is at $LOCAL_BIN/claude; open a new shell (or 'exec bash -l') to pick it up"
  fi
  if ! have opencode && [ -x "$OPENCODE_BIN/opencode" ]; then
    log_info "opencode is at $OPENCODE_BIN/opencode; open a new shell (or 'exec bash -l') to pick it up"
  fi

  log_step_end
  if [ ${#failed[@]} -gt 0 ]; then
    log_error "base install(s) failed: ${failed[*]}"
    # A deliberate failure exit: clear the ERR trap first, or lib/common.sh's trap
    # prints two more "failed (exit 1) … command: return 1" lines after the one
    # above and buries the real reason.
    trap - ERR
    exit 1
  fi
  return 0
}

module_main "$@"
