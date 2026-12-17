#!/usr/bin/env bash
# Waits until the index lists each crate version, then checks its checksum
# against the staged crate's SHA-256.
set -euo pipefail
CRATES="$1" STAGED="$2" bound="$3"
source scripts/crates-lib.sh
entry="$(mktemp)"
start="$(date +%s.%N)"
while IFS=$'\t' read -r name version file; do
  staged="$(jq -er --arg f "$file" '.[] | select(.name == $f) | .sha256' <<<"$STAGED")"
  polls=0
  while :; do
    polls=$((polls + 1))
    status="$(index_entry "$name" "$entry")"
    cksum=""
    if [[ "$status" == 200 ]]; then cksum="$(jq -sr --arg v "$version" 'map(select(.vers == $v and (.yanked | not))) | first | .cksum // empty' "$entry")"; fi
    if [[ -n "$cksum" ]]; then
      if [[ "$cksum" != "$staged" ]]; then
        echo "::error::crates.io serves $name $version with checksum $cksum, not the staged $staged."; exit 1
      fi
      echo "$(now) $name $version served with the staged checksum after $(elapsed) s, poll $polls"
      break
    fi
    if past_bound; then
      echo "::error::crates.io did not serve $name $version within $bound s."; exit 1
    fi
    sleep 5
  done
done < <(jq -r '.[] | [.name, .version, .file] | @tsv' <<<"$CRATES")
