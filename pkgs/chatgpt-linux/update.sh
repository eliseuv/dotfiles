#!/usr/bin/env bash
# Re-pins default.nix to the release behind the unversioned "latest" .deb.
# default.nix fetches the same file from the versioned apt pool, so the hash of
# the latest download is the hash of that pool file.
set -euo pipefail

url="https://persistent.oaistatic.com/codex-app-prod/linux/deb/latest/chatgpt_amd64.deb"
nix_file="$(dirname "$(readlink -f "$0")")/default.nix"

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

curl -fsSL -o "$workdir/chatgpt_amd64.deb" "$url"
hash="$(nix hash file --type sha256 --sri "$workdir/chatgpt_amd64.deb")"
version="$(nix shell nixpkgs#dpkg -c dpkg-deb -f "$workdir/chatgpt_amd64.deb" Version)"

sed -i \
  -e "s|^\(\s*version = \)\"[^\"]*\";|\1\"$version\";|" \
  -e "s|^\(\s*sha256 = \)\"[^\"]*\";|\1\"$hash\";|" \
  "$nix_file"

echo "chatgpt-linux pinned to $version ($hash)"
