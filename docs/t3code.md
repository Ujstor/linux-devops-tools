# T3 Code hosts

[T3 Code](https://t3.codes) is a GUI for coding agents. Its **server runs on the box where the
agents run**, and the desktop app connects to that box over SSH. Every box this repository
configures with the default `devops` profile is ready to be such a host. Two modules do it:

| module | what it does |
|---|---|
| `ai` (65) | installs the agent CLIs T3 Code drives: `claude`, `codex`, `opencode`, `pi`, `muse`, `agy` |
| `t3code` (66) | the shared LLM key file, shell and login-shell wiring, the `t3code.service` drop-in, and the OpenCode/Pi provider |

Neither module installs T3 Code itself, opens a port, signs in an agent or restarts a running
T3 Code server.

## Connecting from the desktop app

1. Make sure your SSH key gets you in: `ssh user@host` works with no password prompt.
2. In T3 Code: **Settings → Environments → Add environment → SSH**, enter `user@host` (or an
   `~/.ssh/config` alias).

T3 Code then downloads its own runtime to `~/.t3/runtime` on the host, starts or reuses a server
there and forwards the port itself. Nothing needs to be installed for that, and no port needs
to be open. The host must be Linux (x64 or arm64) or an Apple Silicon Mac. Never run T3 Code as
root.

On a host where SSH logins need a second factor, turn on `ControlMaster` in your local
`~/.ssh/config` and open one terminal SSH session first.

To keep the server running after your last session ends, a systemd user service needs
lingering. `devenv` reports when it is off, but never turns it on:

```bash
sudo loginctl enable-linger "$(id -un)"
```

## The providers

| T3 Code provider | CLI | installed by | where it lands | updates | sign in once, on the host |
|---|---|---|---|---|---|
| Claude | `claude` | Anthropic's native installer | `~/.local/bin` | itself | `claude auth login` |
| Codex | `codex` | OpenAI's native installer | `~/.local/bin` | itself | `codex login` (`codex login --device-auth` over SSH) |
| OpenCode | `opencode` | its vendor installer (2.x) | `~/.opencode/bin` | `opencode upgrade` | **none** for the shared endpoint (see below); `opencode auth login` for anything else |
| Pi | `pi` | npm, into nvm's node (`PI_VERSION`) | nvm prefix + `~/.local/bin/pi` launcher | rerun `devenv` | **none** for the shared endpoint; `pi`, then `/login`, for anything else |
| Muse Code | `muse` | Meta's installer | `~/.local/bin` | itself | `muse login` (or `META_API_KEY` in T3's Muse settings) |
| Antigravity | `agy` | Google's installer | `~/.local/bin` | itself | `agy login --no-browser` |

T3 Code enables Codex and Claude by default. Turn the others on under **Settings → Providers**.

Each CLI has to be signed in **on the host**, as the user T3 Code runs as. A login needs a
browser or a device code, so `devenv` never runs one. Over SSH, use the `--no-browser` or device
forms above, or the browser-less login helpers in [sso.md](sso.md).

T3 Code finds a CLI the way a non-interactive login shell does. Check from your workstation:

```bash
ssh user@host 'sh -lc "command -v claude codex opencode pi muse agy"'
```

A login shell never reads `~/.bashrc.d`. The `t3code` module therefore adds a managed block to
`~/.profile` that puts `~/.local/bin` and `~/.opencode/bin` on its PATH. Pi lives under nvm,
which a login shell never loads, so `~/.local/bin/pi` is a three-line launcher that runs it with
its own node. At the end of every run the module repeats the `sh -lc` check and names any CLI
that is still missing. You can also point T3 at a CLI directly with **Binary path** in that
provider's settings.

## The API key

OpenCode and Pi talk to one OpenAI-compatible endpoint (a LiteLLM gateway, vLLM, …). For that
endpoint there is exactly **one secret**, `LLM_API_KEY`. It lives in exactly **one file**:

```
~/.config/t3code.env          mode 0600, owned by you, never in git
```

| key | needed for | example |
|---|---|---|
| `LLM_API_KEY` | **the secret**: the gateway's virtual key | — |
| `LLM_BASE_URL` | the OpenCode/Pi provider (keep the `/v1`) | `https://llm.example.com/v1` |
| `LLM_PROVIDER_ID` | the provider's id in both configs | `my-llm` |
| `LLM_MODEL_ID` | the model id the gateway serves | `default` |
| `LLM_PROVIDER_NAME` | optional display name (defaults to the id) | `my-llm` |
| `LLM_MODEL_NAME` | optional display name (defaults to the id) | `Default model` |
| `LLM_CONTEXT_WINDOW` | optional, defaults to 128000 | `384000` |
| `LLM_MAX_TOKENS` | optional, defaults to 32768 | `65536` |

The installer creates the file with an empty placeholder line for every key (`LLM_API_KEY=`,
`LLM_BASE_URL=`, …), so the usual order is: install, open the file, fill in the values after
`=`, run `devenv --only t3code`. An empty value counts as unset, and a run lists every required
key that is still empty. A file made by an older version of the installer, with the keys only
commented, gets the missing placeholder lines appended on the next run.

The format is one literal `KEY=VALUE` per line: no quotes, no `$`, no `#`. systemd and the shell
loader read the file the same way. The real values for our endpoint are in the team's secret
store, never in this repository.

The file is read by three things. Each one picks up only these keys, never the rest of your
environment:

| reader | how |
|---|---|
| interactive shells | `~/.bashrc.d/56-llm.sh` *reads* the file (it never sources it) and exports the `LLM_*` keys |
| login shells (`sh -lc`, ssh) | the `~/.profile` block loads the same fragment |
| `t3code.service` and every agent it starts | `~/.config/systemd/user/t3code.service.d/50-linux-devops-tools-llm.conf`: `EnvironmentFile=-~/.config/t3code.env` |

The unit's environment is inherited by T3 Code's server, its process launcher and every agent
it spawns. This was checked on a live server: the unit's own `Environment=` keys reach the agent
processes. T3 Code creates the unit itself (`t3 service install`, or the desktop app), and
`t3 service install` rewrites the unit file but never its `.d/` directory, so the drop-in can be
written before the unit exists.

**Setting the key without it landing in your shell history:**

```bash
read -rsp 'LLM API key: ' LLM_API_KEY && export LLM_API_KEY
LLM_BASE_URL=https://llm.example.com/v1 LLM_PROVIDER_ID=my-llm LLM_MODEL_ID=default \
  devenv --only t3code
unset LLM_API_KEY
```

`devenv --only t3code` copies any `LLM_*` value set in its environment into the file, **but only
when the file does not have one yet**. The file is the source of truth, and a rerun never
overwrites it. To change a value later, edit the file. The key is never printed, logged or
backed up. A wider mode on the file is tightened to 0600, and a file owned by someone else is
refused.

**Migrating a box that already has a key somewhere else:**

* An `export LLM_API_KEY=…` line in `~/.bashrc` is picked up on the first `devenv` run from that
  shell. Then delete the line. While it is still there, `devenv` warns when it disagrees with the
  file.
* A literal `apiKey` in Pi's `~/.pi/agent/models.json` for the configured provider is **moved**:
  it goes into the file, and Pi's entry becomes `"apiKey": "$LLM_API_KEY"`. This only happens when
  the file has no key of its own yet, or holds the same key, so the swap can never break Pi. A
  literal that differs from the file's key is left alone and reported. The provider, base URL
  and model are taken from Pi's config too, on that first run.

### When the provisioning pipeline configured the host

Hosts managed by our Ansible pipeline carry their own per-host owner-only
`~/.config/a2a/env.local` (`LLM_API_KEY`, `LLM_API_BASE`). When that file holds an
`LLM_API_KEY`, the host is **pipeline-configured**, the pipeline owns its
`~/.config/opencode/opencode.json`, and **the pipeline's configuration is preferred** over this
repository's:

* the shell loader and the drop-in read the pipeline's file **after** ours, so its key and base
  URL win;
* its key is never copied into `~/.config/t3code.env`;
* `opencode.json` is not touched. The pipeline rewrites that file byte for byte, so a merge here
  would only make the two fight.

An `~/.config/a2a/env.local` **without** an `LLM_API_KEY` (one that carries only the pipeline's
other keys) does not make the host pipeline-configured: the key in `~/.config/t3code.env` is used
and `opencode.json` is handled as on any other box. A value it does have still wins in the shells and
the drop-in.

Pi's `~/.pi/agent/models.json` and `settings.json` are the pipeline's only where it left the
marker `~/.config/a2a/pi.managed`. There, neither file is written and nothing is seeded from them
(the session extension is still installed: it is a file of its own). Without the marker Pi gets
this repository's provider and reads whichever key wins through `$LLM_API_KEY`.

`T3CODE_MANAGED_ENV_FILE` overrides the pipeline file's path, `T3CODE_PI_MANAGED_MARKER` the
marker's, and `T3CODE_ENV_FILE` ours.

## OpenCode

When `LLM_BASE_URL`, `LLM_PROVIDER_ID` and `LLM_MODEL_ID` are all known, `devenv` renders
[`config/t3code/opencode.jq`](../config/t3code/opencode.jq) into
`~/.config/opencode/opencode.json` (0600). That is an OpenCode 2.x provider with
`"apiKey": "{env:LLM_API_KEY}"`, so the key never appears in the file.

* **No file yet:** it is written as rendered.
* **A plain-JSON file of yours:** the provider is added only if it is missing, `model` is set
  only if unset, and the plugin entry is appended only if absent. Everything else stays as it
  is.
* **A JSONC file** (with comments, as OpenCode itself writes it): left alone. To use the shared
  key, set that provider's `apiKey` to `"{env:LLM_API_KEY}"`.
* **A host the pipeline configured:** never touched (see above).

## Pi

[`config/t3code/pi-models.jq`](../config/t3code/pi-models.jq) renders the same provider into
`~/.pi/agent/models.json`, with `"apiKey": "$LLM_API_KEY"`. That is Pi's environment-variable
form: `$NAME` or `${NAME}` is resolved to the variable's value at request time. Since Pi 0.77 a
bare `"LLM_API_KEY"` is a **literal**, sent as the key itself; the bare name that older releases
of this repository wrote is rewritten to `"$LLM_API_KEY"` on the next run. Another bare
upper-case name is left alone and reported.
`~/.pi/agent/settings.json` gets `defaultProvider`/`defaultModel` only when they are unset. An
existing `models.json` gets the provider only if it is missing. Other providers in it are never
touched. On a host with the pipeline's Pi marker, neither file is touched (see above). Pi needs
Node.js 22.19+, and `NODE_VERSION` provides it.

## LiteLLM session ids

Two small plugins, both copied from this repository, give LiteLLM one stable id per agent
session:

| agent | file | what it sends |
|---|---|---|
| Pi | `~/.pi/agent/extensions/litellm-session.ts` | `metadata.session_id` = Pi's session id (a resumed session keeps it) |
| OpenCode 2.x | `~/.config/opencode/litellm-session/`, listed as `"./litellm-session"` in `plugins` | `x-litellm-session-id` = OpenCode's session id |

LiteLLM groups requests by that id, and can route on it when session affinity is enabled; see
[LiteLLM routing](https://docs.litellm.ai/docs/routing). Both plugins act only on the provider
named by `LLM_PROVIDER_ID`, for every model of it (and, for Pi, only on `openai-completions`
requests). Every other provider passes through untouched, as does a request
that already carries an id. Neither plugin reads or writes a credential. The OpenCode plugin
uses the 2.x plugin API, so on OpenCode 1.x it is not installed. On a JSONC or pipeline-owned
`opencode.json`, add `"./litellm-session"` to `plugins` yourself if you want it.

## After a change

```bash
exec bash -l                                  # this shell
systemctl --user restart t3code.service       # T3 Code; ends its live sessions
```

`devenv` runs `systemctl --user daemon-reload` when the drop-in changes, which reloads unit
definitions only. It **never** restarts `t3code.service`. Instead it reminds you when the
service is still running with its old environment.

## Verifying

`devenv --only t3code` ends with two read-only checks:

* `sh -lc 'command -v …'` for each of the six CLIs, run in a clean environment.
* `GET $LLM_BASE_URL/models` with the shared key, reporting only the HTTP status: 200 is good,
  and 401/403 means the key is wrong or revoked. The key is sent to curl on a file descriptor,
  never in its argv. `DEVENV_T3_VERIFY=0` skips this probe.

By hand, without printing the key:

```bash
systemctl --user cat t3code.service | grep EnvironmentFile
pid=$(systemctl --user show -p MainPID --value t3code.service)
tr '\0' '\n' </proc/"$pid"/environ | cut -d= -f1 | grep '^LLM_'    # names only
```
