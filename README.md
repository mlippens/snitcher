# snitcher

Run a command sealed in a [podman](https://podman.io/) container that can reach **only**
the hosts on an egress allowlist — and nothing else off-net. A tinyproxy sidecar is the
container's single route out, enforces the allowlist, and **logs every outbound CONNECT**
(allowed and denied), so you can see exactly what the workload phones home to.

Each run mounts your project folders, runs the command (or an interactive shell) in the
first one, and tears everything down on exit.

> The bundled agent image ships with [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code)
> preinstalled and the default allowlist (`filter`) permits Anthropic's API, so out of the
> box `snitcher .` drops you into a shell with `claude` ready to go. None of that is
> required — swap the image, edit the allowlist, and run anything.

## Install

```sh
./install.sh   # copies the bundle to ~/.local/share/snitcher, symlinks ~/.local/bin/snitcher{,-claude,-codex}
```

Assumes `~/.local/bin` is on `PATH`. Re-run to update; uninstall with
`rm ~/.local/bin/snitcher ~/.local/bin/snitcher-claude ~/.local/bin/snitcher-codex && rm -rf ~/.local/share/snitcher`.

## Usage

```sh
snitcher [--flake REF] [--open] FOLDER [FOLDER...] [-- command args...]
```

- Each `FOLDER` is mounted at its **same absolute path** inside the container. The first
  folder is the working directory.
- With no trailing args you drop into an interactive bash shell.
- Anything after `--` is run as the command instead.

Examples:

```sh
./snitcher ~/code/myproject                       # interactive shell, sealed
./snitcher ~/code/myproject ~/code/shared-lib     # mount two folders
./snitcher . -- claude -p "summarize this repo"   # headless one-shot
./snitcher . -- ./run-tests.sh                    # run anything
```

Requires `podman` on the host. The bundled image expects an authed Claude
(`~/.claude` must exist) — credentials come from the real `~/.claude` mount, and
`~/.claude.json` is mounted as a throwaway **copy** so the container does not fight the
live host session over that file.

On macOS, Claude Code keeps its login in the Keychain, so `~/.claude` has no credentials.
Create a long-lived token with `claude setup-token` and export it as
`CLAUDE_CODE_OAUTH_TOKEN`; snitcher forwards it into the container. Do not copy the Keychain
login into the container: refresh tokens work only once, so a refresh in the container logs
out the host session.

## Egress allowlist

The proxy denies all hosts by default and permits only hosts that match the allowlist in
`${XDG_CONFIG_HOME:-~/.config}/snitcher/tinyproxy-filter`: a list of POSIX extended
regexes, one per line, edited by hand. `install.sh` creates it from the repo's `filter` on
first install and never overwrites it afterwards. The default list:

```
^api\.anthropic\.com$
^platform\.claude\.com$
^mcp\.slack\.com$
^api\.openai\.com$
^chatgpt\.com$
^auth\.openai\.com$
```

The last three are for Codex (its API, the ChatGPT backend it uses with a ChatGPT login, and the login
refresh). An allowlist installed before Codex support does not have them: `install.sh` never changes an
existing file, so add them by hand.

Add a line per host you want reachable. The file is mounted read-only into the proxy
container at `/etc/tinyproxy/filter` (the path `tinyproxy.conf` reads), so changes apply on
the next run without an image rebuild. snitcher refuses to start if the file is missing. To
reset it to the default, delete it and re-run `install.sh`. Only HTTPS CONNECT on port 443
is allowed through.
Every CONNECT target is logged by the proxy regardless of verdict.

Pass `--open` to drop the hostname allowlist entirely — all hosts become reachable (still
443-only, still logged). The container remains sealed to its `--internal` network with the
proxy as its only route out and only the mounted folders inside, so it still isolates the
workload from the host; it just no longer restricts *which* hosts it can reach.

## Editor integration

### Zed (ACP)

The image ships the Claude Code ACP adapter (`claude-code-acp`), so Zed's agent panel can
drive a sealed agent over stdio — no port, no SSH. Register snitcher as a custom agent in
Zed's `settings.json`:

```json
"agent_servers": {
  "Claude (snitcher)": {
    "type": "custom",
    "command": "/home/<user>/.local/bin/snitcher",
    "args": [".", "--", "claude-code-acp"]
  }
}
```

Zed starts the agent server in the project root, so `.` resolves to the open project. Use
the absolute path for `command`: Zed started from a desktop launcher may not have
`~/.local/bin` on `PATH`. Run `snitcher . -- true` once beforehand so the first session does
not wait for the image build.

Zed spawns one sealed run per agent session; it is torn down when the session ends. Edit
the project locally as usual — folders are mounted at the same absolute path, so paths in
the agent's edits line up. Anything snitcher prints besides the protocol (build logs,
warnings) goes to stderr, keeping stdout clean for ACP.

### VS Code

The Claude Code extension starts the `claude` CLI itself and talks to it over stdio, so no
ACP adapter is needed. Its `claudeCode.claudeProcessWrapper` setting replaces the executable
it launches. `install.sh` installs a wrapper for this, `snitcher-claude`, next to
`snitcher` in `~/.local/bin`:

```json
"claudeCode.claudeProcessWrapper": "/home/<user>/.local/bin/snitcher-claude"
```

Use the absolute path: VS Code started from a desktop launcher may not have `~/.local/bin`
on `PATH`. The extension may pass the path of its bundled `claude` binary as the first
argument; `snitcher-claude` drops it and runs the `claude` inside the image with the
remaining arguments.

The extension's working directory (the VS Code workspace folder) stays the working
directory of the run, so Claude treats it as the current project. When that folder is a git
checkout, `snitcher-claude` also mounts the parent directory of the main checkout and passes
it to `claude --add-dir`. Example: for `~/workspace/snitcher` or a worktree in
`~/workspace/worktrees/x`, it mounts `~/workspace`. Claude can then create and edit
worktrees next to the repository, and git works inside worktrees, because their `.git` file
points into the main checkout. This gives the agent read-write access to every folder in
that parent directory. It refuses to widen the mount to `/` or `$HOME`. Outside git, only the
working directory is mounted.

Known limits:

- With `claudeCode.useTerminal` enabled, the extension ignores the wrapper.
- With a wrapper set, new tabs can start in the `default` permission mode instead of the
  configured one (anthropics/claude-code#99263).
- The `/ide` integration (running `claude` in a terminal) does not work: it connects to a
  websocket on the host, which the sealed container cannot reach.

## Codex

Before the first sealed Codex run on a machine:

1. Run `install.sh` from a checkout with Codex support. It installs `snitcher-codex` and the new image files.
2. Add the Codex hosts to your allowlist (`~/.config/snitcher/tinyproxy-filter`). `install.sh` does not change an
   existing allowlist, so an allowlist from before Codex support does not have them:

   ```
   ^api\.openai\.com$
   ^chatgpt\.com$
   ^auth\.openai\.com$
   ```

3. Make Codex keep its login in `~/.codex/auth.json` (see below), and log in with `codex login`.

The image also ships the [Codex CLI](https://www.npmjs.com/package/@openai/codex), refreshed on every
launch like Claude Code. `~/.codex` (login, config, sessions) is mounted read-write when it exists, at
`/home/agent/.codex` and at its host path, as `~/.claude` is. So the container uses the host's login and
config, and writes its session files next to the host's.

Codex must keep its login in `~/.codex/auth.json`, not in the macOS Keychain: set
`cli_auth_credentials_store = "file"` in `~/.codex/config.toml` and log in again. Unlike Claude Code's
Keychain login, the file is shared with the container, so a token refresh in the container also updates
the host's login.

Codex's SQLite databases (sessions of newer Codex versions, memories, goals) are not shared: in the
container they are in `~/.codex/snitcher` (`CODEX_SQLITE_HOME`), which only containers use. SQLite's locks and
WAL index do not work between the host and the podman VM, so a sealed Codex and the host's Codex writing the same
database could damage it. As a result, the host's `codex resume` does not find a session that started sealed, and
the reverse: resume each session the way it started. Sealed runs do share their databases with each other; on
macOS they all run in the same podman VM, where SQLite's locks work.

`snitcher-codex` runs `codex` sealed, like `snitcher-claude` runs `claude` (same script, same mounts).
It passes `--sandbox danger-full-access`: Codex's own sandbox (bubblewrap) cannot start in a container
without capabilities, and every command would fail. The container is the sandbox instead: Codex sees
only the mounted folders and reaches only the allowlisted hosts. For the same reason it passes no
`--add-dir`. `CODEX_INTERNAL_ORIGINATOR_OVERRIDE` is forwarded when set (a launcher such as Moderateset
uses it to recognise the session it started).

## Files

| File | Role |
| --- | --- |
| `snitcher` | Entrypoint: arg parsing, preconditions, orchestration, teardown trap. |
| `snitcher-claude` | VS Code `claudeProcessWrapper`: runs `claude` sealed in the workspace folder, with the repository's parent directory mounted. |
| `snitcher-codex` | Symlink to `snitcher-claude`: the same, for `codex` (see Codex). |
| `lib.bash` | Sourced helpers (build, networks, mounts, nix, `.snitcher.toml`). |
| `parse-snitcher-toml.py` | Parses `.snitcher.toml` into a token stream for `lib.bash`. |
| `Containerfile.agent` | The agent image (Debian + nodejs + claude-code + the ACP adapter + codex). |
| `Containerfile.proxy` | The egress proxy image (tinyproxy). |
| `tinyproxy.conf` / `filter` | Proxy config + the default hostname allowlist (seeded once to `~/.config/snitcher/tinyproxy-filter`). |
| `bashrc` | Interactive shell setup inside the agent container. |

## Per-repo config: `.snitcher.toml`

If the first folder contains a `.snitcher.toml`, it declares what the project needs inside
the sealed container: **sidecar services** and **environment variables**.

```toml
# Sidecars run on the internal (no-egress) network and are reachable from the agent by
# name — e.g. this one answers at postgres:5432. Mirrors GitLab CI service containers.
[[services]]
name = "postgres"
image = "docker.io/library/postgres:16"
env = { POSTGRES_PASSWORD = "secret", POSTGRES_DB = "app" }

# Env injected into the agent container.
[env]
DATABASE_URL = "postgres://postgres:secret@postgres:5432/app"
```

Values may contain spaces. The host never becomes reachable from the agent — a rootless
bridge network cannot route to it.

## Nix

On a nix host, `/nix/store` (and, on NixOS, the `/etc/profiles` + `/etc/static` symlink
hops) is mounted read-only so store-backed interpreters and venvs resolve at their
original paths — e.g. a `.venv` whose `python` points into the store. This is why folders
are mounted at their same absolute path rather than under a fixed `/workspace`.

If the first folder has a `flake.nix` (or you pass `--flake REF`, which overrides), its
devShell env is realised on the host with `nix print-dev-env` and sourced before the
command, so its tools land on `PATH`. On a non-Linux host (e.g. macOS) the flake is skipped with a
warning: `nix` there would realise a darwin devShell, which the Linux container cannot run. Two adjustments are made when sourcing it:

- **`PYTHONPATH` is unset** — the dev env points it at store python packages that would
  otherwise shadow a project's own `.venv` (e.g. a flake-provided pytest hiding the
  venv's pinned one). This mirrors what a repo `.envrc` does after `use flake`.
- **The shell binary is pinned to `/bin/bash`** — a flake devShell puts Nix's minimal bash
  (no completion/progcomp) first on `PATH`, so a bare `exec bash` would launch a crippled
  shell. Only the shell binary is pinned; the flake's other tools stay on `PATH`.

## Design notes

- **Per-instance isolation.** Each run gets a random id, its own internal + egress
  networks (subnets auto-assigned, so instances never collide), its own proxy, and its own
  agent. Any number of instances can run at once.
- **The proxy is the only path out.** The agent sits on an `--internal` network with no
  route off-net. The proxy is dual-homed (internal + egress) and enforces the default-deny
  allowlist (`tinyproxy-filter`) over HTTPS CONNECT only.
- **DNS is pinned** to public resolvers (`1.1.1.1` / `8.8.8.8`). podman's aardvark-dns
  forwards to the host's upstream nameservers, but on a VPN'd host those are private IPs
  routable only over the VPN — not from the container netns — so external lookups would
  fail with "Temporary failure in name resolution". If your egress firewall blocks those
  resolvers, point the `--dns` flags in `lib.bash` (`start_proxy`) at one it can reach.
- **tinyproxy lives at `/usr/local/bin`** in the proxy image. Ubuntu hosts ship an AppArmor
  profile attached to the path `/usr/bin/tinyproxy`. Rootless podman containers run
  unconfined, so the host kernel applies that profile to the containerized binary too. The
  profile denies reading `/etc/tinyproxy/filter`, tinyproxy exits, and the agent gets
  `Could not resolve proxy`. Moving the binary off that path avoids the profile.
- **`~/.claude` is mounted twice**: at `/home/agent/.claude` (the container `HOME`) and at
  its host path. Host `settings.json` hooks, statusline, and plugin entries use absolute
  host paths such as `/home/<user>/.claude/hooks/...`, and those only resolve if the
  directory also exists at the host path. Hooks that depend on files outside `~/.claude`
  (e.g. `~/.hindsight`) must guard themselves with `if [ -f ... ]`.
- **Host-only plugins are disabled** via `/etc/claude-code/managed-settings.json` in the
  agent image. `gitkraken-hooks` calls `~/.local/share/GitKrakenCLI/gk`, which is not
  mounted, and its blocking `PermissionRequest` hook would need the GitKraken app anyway.
  Add other host-only plugins to `enabledPlugins` there.
- **Node.js and Claude Code versions.** Node.js is pinned to the 24 LTS line via
  `NODE_VERSION` in `Containerfile.agent`; bump the patch version there. Claude Code is
  refreshed on every launch:
  `build_images` asks the npm registry for the latest version on the host and passes it as
  `CLAUDE_CODE_VERSION`, so only the Claude Code layer rebuilds when a new release exists.
  The update happens on the host because the sealed agent cannot reach the npm registry.
  If the query fails, the cached image is used with a warning.
- **Hardening.** The agent runs with `--cap-drop=ALL` and `--userns=keep-id` (so the
  host uid owns mounted files).

## Development

```sh
python3 parse-snitcher-toml.py --selftest   # checks the toml → token-stream contract
bash -n snitcher && bash -n lib.bash         # syntax check
```
