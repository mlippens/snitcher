# Helper functions for ./snitcher. Sourced, not executed. The entrypoint owns the
# orchestration story and the teardown trap; these are the mechanical pieces.
#
# Functions append to the entrypoint's global arrays (mounts, nix_mounts, extra_env,
# extra_containers) and set globals (workdir, cfg_copy, env_script, nix_setup). Kept as
# plain globals: this is one launcher's internals, not a reusable library.

# Latest version of an npm package ($1), from the registry. The sealed agent cannot reach npm, so the host asks.
latest_npm_version() {
  local metadata version
  if ! metadata="$(curl -fsSL --max-time 10 "https://registry.npmjs.org/$1/latest")"; then
    return 1
  fi
  version="$(printf '%s' "$metadata" | grep -o '"version":"[^"]*"' | head -n 1 | cut -d '"' -f 4)"
  if [ -z "$version" ]; then
    return 1
  fi
  printf '%s\n' "$version"
}

# The build log shows only when a build fails: a cached build is quick and says nothing new.
quiet_build() {
  local log status=0
  log="$(mktemp)"
  podman build "$@" >"$log" 2>&1 || status=$?
  if [ "$status" -ne 0 ]; then cat "$log" >&2; fi
  rm -f "$log"
  return "$status"
}

build_images() {
  quiet_build -t snitcher-proxy -f "${here}/Containerfile.proxy" "${here}"

  local version_args=()
  local version
  if version="$(latest_npm_version @anthropic-ai/claude-code)"; then
    version_args+=(--build-arg "CLAUDE_CODE_VERSION=${version}")
  else
    echo "snitcher: warning: could not query the latest claude-code version, using the cached image" >&2
  fi
  if version="$(latest_npm_version @openai/codex)"; then
    version_args+=(--build-arg "CODEX_VERSION=${version}")
  else
    echo "snitcher: warning: could not query the latest codex version, using the cached image" >&2
  fi

  if ! podman image exists snitcher-agent; then
    echo "snitcher: building the agent image (first run, takes a few minutes)..." >&2
  fi
  quiet_build -t snitcher-agent "${version_args[@]}" \
    -f "${here}/Containerfile.agent" "${here}"
}

setup_networks() {
  podman network create --internal "$net_internal" >/dev/null
  podman network create "$net_egress" >/dev/null
}

# Proxy: dual-homed, the only path off-net. DNS is pinned to public resolvers — see README
# (on a VPN'd host the inherited nameservers are private IPs unroutable from the netns).
# With egress_open set, run the unfiltered config (no hostname allowlist) by overriding the
# image command; otherwise the image default applies the filtered allowlist.
start_proxy() {
  local proxy_cmd=()
  local filter_mount=()
  if [ "${egress_open:-0}" = "1" ]; then
    proxy_cmd=(tinyproxy -d -c /etc/tinyproxy/tinyproxy-open.conf)
  else
    local filter_file="${XDG_CONFIG_HOME:-${HOME}/.config}/snitcher/tinyproxy-filter"
    if [ ! -f "$filter_file" ]; then
      echo "error: allowlist not found: ${filter_file} (run install.sh to create it)" >&2
      exit 1
    fi
    filter_mount=(-v "${filter_file}:/etc/tinyproxy/filter:ro")
  fi
  podman run -d --name "$proxy" --network "$net_internal" \
    --dns=1.1.1.1 --dns=8.8.8.8 \
    "${filter_mount[@]}" \
    snitcher-proxy "${proxy_cmd[@]}" >/dev/null
  podman network connect "$net_egress" "$proxy"
}

# Mount each folder at its SAME absolute path (so baked-in absolute paths keep resolving,
# e.g. a .venv's pyvenv.cfg). First folder becomes the working dir.
compute_mounts() {
  for f in "${folders[@]}"; do
    local abs
    abs="$(cd "$f" && pwd)"
    mounts+=(-v "${abs}:${abs}")
    if [ -z "$workdir" ]; then
      workdir="$abs"
    fi
  done
}

# Claude's account/onboarding state lives at ~/.claude.json (outside ~/.claude) and
# interactive Claude gates login on it. Mount a throwaway COPY rw so the container does
# not fight the live host session. Credentials still come from the real ~/.claude mount.
cfg_copy_mount() {
  if [ -f "${HOME}/.claude.json" ]; then
    cfg_copy="$(mktemp)"
    cp "${HOME}/.claude.json" "$cfg_copy"
    cfg_mount+=(-v "${cfg_copy}:/home/agent/.claude.json")
  fi
  if [ -d "${HOME}/.config/glab-cli" ]; then
    glab_cfg_copy="$(mktemp -d)"
    cp -dpRa "${HOME}/.config/glab-cli/." "$glab_cfg_copy"
    cfg_mount+=(-v "${glab_cfg_copy}:/home/agent/.config/glab-cli")
  fi
}

# If the host uses /nix/store, expose it read-only (plus NixOS profile symlink hops) so
# store-backed interpreters/tools resolve at their original paths. No-op off nix.
nix_store_mounts() {
  if [ ! -d /nix/store ]; then
    return
  fi
  nix_mounts+=(-v /nix/store:/nix/store:ro)
  if [ -e /etc/NIXOS ]; then
    local p
    for p in /etc/profiles /etc/static; do
      if [ -e "$p" ]; then
        nix_mounts+=(-v "${p}:${p}:ro")
      fi
    done
  fi
}

# --flake overrides; else a flake.nix in the first folder. When present, realise the
# devShell on the host and arrange to source its env before the in-container command.
# Clears PYTHONPATH (see README) so store packages do not shadow a project's own .venv.
flake_env() {
  local first_abs flake_ref=""
  first_abs="$(cd "${folders[0]}" && pwd)"
  if [ -n "$flake_override" ]; then
    flake_ref="$flake_override"
  elif [ -f "${first_abs}/flake.nix" ]; then
    flake_ref="$first_abs"
  fi
  if [ -z "$flake_ref" ]; then
    return
  fi
  # A non-Linux host would realise a devShell for its own platform (e.g. darwin), which
  # the Linux container cannot run.
  if [ "$(uname -s)" != "Linux" ]; then
    echo "warning: skipping flake ${flake_ref}: its devShell is only usable from a Linux host" >&2
    return
  fi
  if ! command -v nix >/dev/null 2>&1; then
    echo "error: flake detected but 'nix' is not installed on the host" >&2
    exit 1
  fi
  env_script="$(mktemp)"
  nix --extra-experimental-features 'nix-command flakes' print-dev-env "$flake_ref" >"$env_script"
  nix_mounts+=(-v "${env_script}:/nix-env.sh:ro")
  nix_setup='source /nix-env.sh; unset PYTHONPATH; export PATH="$PATH:/usr/local/bin:/usr/bin:/bin"; '
}

# Per-repo .snitcher.toml in the first folder: declares sidecar services (run on the
# internal net, reachable by name like GitLab CI service containers — see README) and env
# to inject. Parsed by parse-snitcher-toml.py into a NUL-delimited, type-tagged token
# stream; absent file is a no-op.
load_snitcher_toml() {
  local first_abs snitcher_cfg
  first_abs="$(cd "${folders[0]}" && pwd)"
  snitcher_cfg="${first_abs}/.snitcher.toml"
  if [ ! -f "$snitcher_cfg" ]; then
    return
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "error: ${snitcher_cfg} present but python3 is not available to parse it" >&2
    exit 1
  fi

  local tokens=()
  mapfile -d '' tokens < <(python3 "${here}/parse-snitcher-toml.py" "$snitcher_cfg")

  local i=0
  while [ "$i" -lt "${#tokens[@]}" ]; do
    case "${tokens[$i]}" in
    env)
      extra_env+=(-e "${tokens[$((i + 1))]}")
      i=$((i + 2))
      ;;
    service)
      local svc_name="${tokens[$((i + 1))]}"
      local svc_image="${tokens[$((i + 2))]}"
      local nenv="${tokens[$((i + 3))]}"
      i=$((i + 4))
      local svc_env_flags=()
      local j=0
      while [ "$j" -lt "$nenv" ]; do
        svc_env_flags+=(-e "${tokens[$((i + j))]}")
        j=$((j + 1))
      done
      i=$((i + nenv))
      local svc_container="snitcher-${id}-svc-${svc_name}"
      podman run -d --name "$svc_container" \
        --network "$net_internal" --network-alias "$svc_name" \
        "${svc_env_flags[@]}" "$svc_image" >/dev/null
      extra_containers+=("$svc_container")
      ;;
    *)
      echo "error: unexpected token from parse-snitcher-toml.py: ${tokens[$i]}" >&2
      exit 1
      ;;
    esac
  done
}
