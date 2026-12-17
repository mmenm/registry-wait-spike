#!/usr/bin/env bash
# Waits until the registry lists the version and serves its tarball, then
# checks the tarball against the staged digest and the registry's own SHA-512
# integrity. A listing whose tarball is not served yet, like a version not
# listed yet, is read again every five seconds until the bound; bytes that
# differ fail at once.
set -euo pipefail
NPM="$1" STAGED="$2" bound="$3"
source scripts/npm-lib.sh
doc="$(mktemp)" tarball="$(mktemp)"
start="$(date +%s.%N)" polls=0
while :; do
  polls=$((polls + 1))
  status="$(packument "$doc")"
  url="" download=""
  if [[ "$status" == 200 ]]; then url="$(jq -r --arg v "$version" '.versions[$v].dist.tarball // empty' "$doc")"; fi
  if [[ -n "$url" ]]; then
    download="$(curl --silent --show-error --location --max-time 120 "${auth[@]}" --output "$tarball" --write-out '%{http_code}' "$url" || true)"
  fi
  if [[ "$download" == 200 ]]; then
    echo "$(now) $package@$version served after $(elapsed) s, poll $polls (document HTTP $status, tarball HTTP 200)"
    sha256="$(sha256sum "$tarball" | cut -d' ' -f1)"
    integrity="sha512-$(openssl dgst -sha512 -binary "$tarball" | base64 -w0)"
    if [[ "$sha256" != "$staged_sha256" ]]; then
      echo "::error::$registry serves $package@$version as $sha256, not the staged $staged_sha256."
      exit 1
    fi
    if ! jq -e --arg v "$version" --arg i "$integrity" '.versions[$v].dist.integrity | split(" ") | index($i) != null' "$doc" >/dev/null; then
      echo "::error::$registry's integrity for $package@$version does not match its tarball."
      exit 1
    fi
    echo "$(now) $package@$version tarball matches the staged SHA-256 $sha256 and the registry's integrity."
    exit 0
  fi
  if past_bound; then
    echo "::error::$registry did not serve $package@$version within $bound s ($polls polls, last document HTTP $status, tarball HTTP ${download:-none})."
    exit 1
  fi
  if [[ -n "$url" ]]; then
    echo "$(now) listed, tarball not served yet (HTTP ${download:-none}), poll $polls"
  else
    echo "$(now) not listed yet (HTTP $status), poll $polls"
  fi
  sleep 5
done
