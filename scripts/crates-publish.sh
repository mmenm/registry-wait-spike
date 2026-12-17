#!/usr/bin/env bash
# Publishes each crate in dependency order. A version the index lists must
# carry the staged crate's SHA-256; one it does not list is published once
# Cargo, packaging every crate at the tagged commit, gives the staged bytes.
# When the registry refuses an upload because it already holds the version,
# accepted by an earlier attempt and not listed yet, the job leaves it. Before
# it goes on to the next crate, it waits until the index lists the one it
# published, because Cargo packages the next crate against the registry.
# INJECT_FAIL_AFTER_UPLOAD=<crate> fails the job right after that crate's
# upload, as a runner lost after the registry accepted it.
set -euo pipefail
CRATES="$1" STAGED="$2" bound="${3:-600}"
source scripts/crates-lib.sh
cargo_registry="$(jq -er .cargo <<<"$REGISTRY")"
workspace="$(jq -r '.workspace // ""' <<<"$REGISTRY")"
mapfile -t rows < <(jq -r '.[] | [.name, .version, .file] | @tsv' <<<"$CRATES")
staged_of() { jq -er --arg f "$1" '.[] | select(.name == $f) | .sha256' <<<"$STAGED"; }

missing=()
for row in "${rows[@]}"; do
  IFS=$'\t' read -r name version file <<<"$row"
  staged="$(staged_of "$file")"
  state="$(crate_state "$name" "$version")"
  case "$state" in
    "listed $staged") echo "$(now) $name $version is already in the index with the staged checksum." ;;
    listed*|yanked*) echo "::error::$name $version is on crates.io as ${state%% *} with checksum ${state#* }, not the staged $staged."; exit 1 ;;
    missing) missing+=("$name") ;;
    *) echo "::error::The index returned $state for $name."; exit 1 ;;
  esac
done
if (( ${#missing[@]} == 0 )); then exit 0; fi
if [[ -z "$workspace" ]]; then
  echo "::error::${missing[*]} not on $index_url. This spike publishes nothing there."
  exit 1
fi

# Package every crate the plan names, as the build did, and compare before
# anything is published.
packages=()
for row in "${rows[@]}"; do packages+=(-p "${row%%$'\t'*}"); done
(cd "$workspace" && rm -rf target/package && cargo package --locked --no-verify --registry "$cargo_registry" "${packages[@]}" >/dev/null 2>&1) || {
  echo "::error::cargo package failed in $workspace."; exit 1; }
for row in "${rows[@]}"; do
  IFS=$'\t' read -r name version file <<<"$row"
  [[ " ${missing[*]} " == *" $name "* ]] || continue
  packaged="$(sha256sum "$workspace/target/package/$name-$version.crate" | cut -d' ' -f1)"
  staged="$(staged_of "$file")"
  if [[ "$packaged" != "$staged" ]]; then
    echo "::error::Cargo packages $name $version as $packaged, not the staged $staged. Nothing was published."
    exit 1
  fi
done
echo "$(now) Cargo packages ${missing[*]} as the staged bytes."

for row in "${rows[@]}"; do
  IFS=$'\t' read -r name version file <<<"$row"
  [[ " ${missing[*]} " == *" $name "* ]] || continue
  staged="$(staged_of "$file")"
  out="$(mktemp)"
  echo "$(now) publishing $name $version"
  if (cd "$workspace" && cargo publish --locked --no-verify --registry "$cargo_registry" --package "$name") >"$out" 2>&1; then
    grep -E 'Uploaded|Published|warning|timed out' "$out" || true
  elif grep -Eq 'is already uploaded|already exists on' "$out"; then
    grep -E 'error' "$out" || true
    echo "$(now) the registry already holds $name $version from an earlier upload. Not publishing again."
  else
    cat "$out"
    echo "::error::cargo publish of $name $version failed."
    exit 1
  fi
  if [[ "${INJECT_FAIL_AFTER_UPLOAD:-}" == "$name" ]]; then
    echo "::error::Injected failure after the upload of $name, as a runner lost after the registry accepted it."
    exit 1
  fi
  wait_listed "$name" "$version" "$staged"
done
