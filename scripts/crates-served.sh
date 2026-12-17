#!/usr/bin/env bash
# Waits until the index lists each crate version, checks its checksum against
# the staged crate's SHA-256, then downloads the crate from the path Cargo
# downloads it from and checks the downloaded bytes against the same digest.
set -euo pipefail
CRATES="$1" STAGED="$2" bound="$3"
source scripts/crates-lib.sh
while IFS=$'\t' read -r name version file; do
  staged="$(jq -er --arg f "$file" '.[] | select(.name == $f) | .sha256' <<<"$STAGED")"
  wait_listed "$name" "$version" "$staged"
  url="$(download_url "$name" "$version")"
  crate="$(mktemp)"
  polls=0
  while :; do
    polls=$((polls + 1))
    code="$(curl --silent --show-error --location --retry 3 --max-time 120 --output "$crate" --write-out '%{http_code}' "$url")"
    if [[ "$code" == 200 ]]; then break; fi
    if past_bound; then echo "::error::$url did not serve $name $version within $bound s (last HTTP $code)."; exit 1; fi
    echo "$(now) $url answered HTTP $code, poll $polls"
    sleep 5
  done
  downloaded="$(sha256sum "$crate" | cut -d' ' -f1)"
  if [[ "$downloaded" != "$staged" ]]; then
    echo "::error::$url serves $name $version as $downloaded, not the staged $staged."
    exit 1
  fi
  echo "$(now) $name $version downloads as the staged SHA-256 $staged from $url"
done < <(jq -r '.[] | [.name, .version, .file] | @tsv' <<<"$CRATES")
