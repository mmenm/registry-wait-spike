#!/usr/bin/env bash
# A hook that follows npm: installs the release's package from the registry.
set -euo pipefail
NPM="$1"
registry="$(jq -er .registry <<<"$NPM")" package="$(jq -er .package <<<"$NPM")" version="$(jq -er .version <<<"$NPM")"
dir="$(mktemp -d)" npmrc="$(mktemp)"
if [[ "$registry" == https://npm.pkg.github.com ]]; then
  printf '//npm.pkg.github.com/:_authToken=%s\n@mmenm:registry=https://npm.pkg.github.com\n' "$GH_TOKEN" >"$npmrc"
fi
echo "$(date -u +%FT%T.%3NZ) installing $package@$version from $registry"
NPM_CONFIG_USERCONFIG="$npmrc" npm install --ignore-scripts --no-audit --no-fund --registry="$registry" --prefix "$dir" "$package@$version"
installed="$(jq -r .version "$dir/node_modules/$package/package.json")"
echo "$(date -u +%FT%T.%3NZ) installed $package@$installed"
[[ "$installed" == "$version" ]]
