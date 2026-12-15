#!/usr/bin/env bash
# Installs dependencies for the local Pi package, sets up pinned & patched
# third-party Pi packages, and merges owned settings into ~/.pi/agent/settings.json.
#
# @setup name: pi
# @setup inputs: package.json package-lock.json settings.base.json patches/*.patch
# @setup check: test -d "$HOME/dotfiles/pi/node_modules/shiki" && test "$(git -C "$HOME/.pi/agent/packages/pi-automode" rev-parse HEAD~1 2>/dev/null)" = "820d7f2df583210307f4c870cdf67b8eaf6cf7d2" && test -d "$HOME/.pi/agent/packages/pi-automode/node_modules" && test "$(git -C "$HOME/.pi/agent/packages/pi-subagents" rev-parse HEAD~1 2>/dev/null)" = "9bb6c822bae9f4fe8d33384b715a5e2e96d5df10" && test -d "$HOME/.pi/agent/packages/pi-subagents/node_modules" && jq -e -n --slurpfile cur "$HOME/.pi/agent/settings.json" --slurpfile base "$HOME/dotfiles/pi/settings.base.json" '$base[0] | to_entries | all($cur[0][.key] == .value)'
set -euo pipefail

PI_DIR="$(dirname "$(readlink -f "$0")")"
AGENT_DIR="$HOME/.pi/agent"

mkdir -p "$AGENT_DIR/extensions/pi-automode" "$AGENT_DIR/packages"

if [[ -d "$PI_DIR/node_modules" ]]; then
  chmod -R u+w "$PI_DIR/node_modules"
fi
(cd "$PI_DIR" && npm ci --omit=peer --ignore-scripts --no-fund --no-audit)
chmod -R a-w "$PI_DIR/node_modules"

install_package() {
  local name="$1" url="$2" commit="$3" patch="$4"
  local dir="$AGENT_DIR/packages/$name"

  if [[ -d "$dir" ]]; then
    chmod -R u+w "$dir"
  fi

  if [[ ! -d "$dir/.git" ]]; then
    rm -rf "$dir"
    git clone --origin upstream "$url" "$dir"
  fi

  if ! git -C "$dir" cat-file -e "${commit}^{commit}" 2>/dev/null; then
    git -C "$dir" fetch upstream
  fi

  git -C "$dir" checkout -B local "$commit"
  git -C "$dir" clean -fdx -e node_modules
  git -C "$dir" -c user.name="local" -c user.email="local@localhost" am --no-3way "$patch"

  (cd "$dir" && npm ci --omit=dev --omit=peer --ignore-scripts --no-fund --no-audit)
  chmod -R a-w "$dir"
}

install_package \
  pi-automode \
  https://github.com/czottmann/pi-automode.git \
  820d7f2df583210307f4c870cdf67b8eaf6cf7d2 \
  "$PI_DIR/patches/pi-automode.patch"

install_package \
  pi-subagents \
  https://github.com/tintinweb/pi-subagents.git \
  9bb6c822bae9f4fe8d33384b715a5e2e96d5df10 \
  "$PI_DIR/patches/pi-subagents.patch"

if [[ -f "$AGENT_DIR/settings.json" ]]; then
  tmp="$(mktemp "$AGENT_DIR/settings.json.XXXXXX")"
  jq -s '.[0] * .[1]' "$AGENT_DIR/settings.json" "$PI_DIR/settings.base.json" > "$tmp"
  mv "$tmp" "$AGENT_DIR/settings.json"
else
  cp "$PI_DIR/settings.base.json" "$AGENT_DIR/settings.json"
fi
