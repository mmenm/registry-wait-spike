#!/usr/bin/env bash
# For each crate in dependency order: a version already in the index must
# carry the staged crate's SHA-256; a missing one would be published.
set -euo pipefail
CRATES="$1" STAGED="$2"
source scripts/crates-lib.sh
entry="$(mktemp)"
while IFS=$'\t' read -r name version file; do
  staged="$(jq -er --arg f "$file" '.[] | select(.name == $f) | .sha256' <<<"$STAGED")"
  status="$(index_entry "$name" "$entry")"
  state="missing" cksum=""
  if [[ "$status" == 200 ]]; then
    state="$(jq -sr --arg v "$version" 'map(select(.vers == $v)) | first | if . == null then "missing" elif .yanked then "yanked" else "published" end' "$entry")"
    cksum="$(jq -sr --arg v "$version" 'map(select(.vers == $v)) | first | .cksum // empty' "$entry")"
  elif [[ "$status" != 404 ]]; then
    echo "::error::The crates.io index returned HTTP $status for $name."; exit 1
  fi
  case "$state" in
    yanked) echo "::error::$name $version is yanked on crates.io."; exit 1 ;;
    published)
      if [[ "$cksum" != "$staged" ]]; then
        echo "::error::$name $version is on crates.io with checksum $cksum, not the staged $staged."; exit 1
      fi
      echo "$(now) $name $version is already in the index with the staged checksum. Not publishing again." ;;
    missing) echo "::error::$name $version is not on crates.io. This spike publishes nothing there."; exit 1 ;;
  esac
done < <(jq -r '.[] | [.name, .version, .file] | @tsv' <<<"$CRATES")
