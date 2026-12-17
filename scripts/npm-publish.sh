#!/usr/bin/env bash
# Publishes the staged tarball unless the registry already has the version.
# A version the installer path lists must carry the staged tarball's SHA-512
# integrity. A version it does not list yet is published; when the registry
# refuses that upload because it already holds the version, accepted by an
# earlier attempt and not listed yet, the job leaves it, and served checks
# the bytes the registry serves once it lists them.
# INJECT_FAIL_AFTER_UPLOAD=1 fails the job right after an upload, as a runner
# lost after the registry accepted it.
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
if [[ "$present" == true && "${FORCE_PUBLISH:-}" != 1 ]]; then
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
case "$registry" in
  https://npm.pkg.github.com|http://127.0.0.1:*) ;;
  *) echo "::error::$package@$version is not on $registry. This spike publishes nothing there."; exit 1 ;;
esac
if [[ "$delay" != 0 ]]; then echo "$(now) waiting $delay s before publishing"; sleep "$delay"; fi
npmrc="$(mktemp)" out="$(mktemp)"
if [[ "$registry" == https://npm.pkg.github.com ]]; then
  printf '//npm.pkg.github.com/:_authToken=%s\n' "$GH_TOKEN" >"$npmrc"
else
  printf '//%s/:_authToken=fixture\n' "${registry#http://}" >"$npmrc"
fi
echo "$(now) publishing $package@$version to $registry (installer path: HTTP $status, listed: $present)"
if NPM_CONFIG_USERCONFIG="$npmrc" npm publish --ignore-scripts --registry="$registry/" --tag=latest -- "$archive" >"$out" 2>&1; then
  cat "$out"
  echo "$(now) npm publish returned"
else
  cat "$out"
  # npm refuses a version it already holds with this message for that exact
  # version: its client before uploading, when its own read lists the version,
  # and the registry with 403 when it holds the version and did not list it.
  if grep -Fq "You cannot publish over the previously published versions: $version." "$out"; then
    echo "$(now) $registry already holds $package@$version from an earlier upload. Not publishing again: served checks the bytes it serves."
  else
    echo "::error::npm publish of $package@$version failed."
    exit 1
  fi
fi
if [[ "${INJECT_FAIL_AFTER_UPLOAD:-}" == 1 ]]; then
  echo "::error::Injected failure after the upload, as a runner lost after the registry accepted it."
  exit 1
fi
