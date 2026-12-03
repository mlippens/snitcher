#!/usr/bin/env bash
set -euo pipefail

# Install snitcher: copy the runtime files into a data dir and symlink the launcher into
# ~/.local/bin (assumed on PATH). Re-run to update; uninstall is `rm` of the data dir and the three symlinks.

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
data_dir="${XDG_DATA_HOME:-${HOME}/.local/share}/snitcher"
bin_dir="${HOME}/.local/bin"
config_dir="${XDG_CONFIG_HOME:-${HOME}/.config}/snitcher"
filter_file="${config_dir}/tinyproxy-filter"

files=(
  snitcher
  snitcher-claude
  snitcher-codex
  lib.bash
  parse-snitcher-toml.py
  Containerfile.agent
  Containerfile.proxy
  tinyproxy.conf
  tinyproxy-open.conf
  bashrc
)

for f in "${files[@]}" filter; do
  if [ ! -f "${here}/${f}" ]; then
    echo "error: missing source file: ${here}/${f}" >&2
    exit 1
  fi
done

mkdir -p "$data_dir" "$bin_dir" "$config_dir"
for f in "${files[@]}"; do
  cp "${here}/${f}" "${data_dir}/${f}"
done
chmod +x "${data_dir}/snitcher" "${data_dir}/snitcher-claude" "${data_dir}/snitcher-codex" "${data_dir}/parse-snitcher-toml.py"
ln -sf "${data_dir}/snitcher" "${bin_dir}/snitcher"
ln -sf "${data_dir}/snitcher-claude" "${bin_dir}/snitcher-claude"
ln -sf "${data_dir}/snitcher-codex" "${bin_dir}/snitcher-codex"

echo "installed: ${bin_dir}/snitcher -> ${data_dir}/snitcher"
echo "installed: ${bin_dir}/snitcher-claude -> ${data_dir}/snitcher-claude"
echo "installed: ${bin_dir}/snitcher-codex -> ${data_dir}/snitcher-codex"

if [ -f "$filter_file" ]; then
  echo "kept: ${filter_file} (existing allowlist left untouched)"
else
  cp "${here}/filter" "$filter_file"
  echo "installed: ${filter_file} (default allowlist)"
fi

case ":${PATH}:" in
  *":${bin_dir}:"*) ;;
  *) echo "warning: ${bin_dir} is not on PATH — add it to use 'snitcher' directly" >&2 ;;
esac
