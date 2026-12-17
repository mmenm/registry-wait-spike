#!/usr/bin/env bash
# Publishes the staged tarball unless the registry already has the version.
# An existing version must carry the staged tarball's SHA-512 integrity.
set -euo pipefail
NPM="$1" STAGED="$2" dir="$3" delay="$4"
source scripts/npm-lib.sh
archive="$dir/$file"
actual="$(sha256sum "$archive" | cut -d' ' -f1)"
if [[ "$actual" != "$staged_sha256" ]]; then
  echo "::error::$file is $actual, not the staged $staged_sha256."
  exit 1
fi
integrity="sha512-$(openssl dgst -sha512 -binary "$archive" | base64 -w0)"
doc="$(mktemp)"
status="$(packument "$doc")"
present=false
if [[ "$status" == 200 ]] && jq -e --arg v "$version" '.versions[$v] != null' "$doc" >/dev/null; then present=true; fi
if [[ "$present" == true ]]; then
  if jq -e --arg v "$version" --arg i "$integrity" '.versions[$v].dist.integrity | split(" ") | index($i) != null' "$doc" >/dev/null; then
    echo "$(now) $package@$version is already on $registry with the staged tarball's integrity. Not publishing again."
    exit 0
  fi
  echo "::error::$package@$version is already on $registry with integrity $(jq -r --arg v "$version" '.versions[$v].dist.integrity' "$doc"), not the staged $integrity."
  exit 1
fi
if [[ "$status" != 200 && "$status" != 404 ]]; then
  echo "::error::$registry returned HTTP $status for $package."
  exit 1
fi
if [[ "$registry" != https://npm.pkg.github.com ]]; then
  echo "::error::$package@$version is not on $registry. This spike publishes nothing there."
  exit 1
fi
if [[ "$delay" != 0 ]]; then echo "$(now) waiting $delay s before publishing"; sleep "$delay"; fi
npmrc="$(mktemp)"
printf '//npm.pkg.github.com/:_authToken=%s\n' "$GH_TOKEN" >"$npmrc"
echo "$(now) publishing $package@$version to $registry"
NPM_CONFIG_USERCONFIG="$npmrc" npm publish --ignore-scripts --registry="$registry" --tag=latest -- "$archive"
echo "$(now) npm publish returned"
