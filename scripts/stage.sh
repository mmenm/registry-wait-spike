#!/usr/bin/env bash
# Stages the files a release publishes, and outputs their digests.
# ghp: a new npm package version for GitHub Packages.
# public: the Intentional CLI 0.6.3 packages exactly as npmjs and crates.io
# serve them, standing in for staged files of a version already published.
# public-mismatch: older bytes under the 0.6.3 names, standing in for a
# staged file that differs from what the registry serves.
set -euo pipefail
scenario="$1" out="$2"
mkdir -p "$out"
fetch() { curl --fail --silent --show-error --retry 3 --location --output "$2" "$1"; }
case "$scenario" in
  ghp|ghp-duplicate)
    version="0.0.$GITHUB_RUN_ID"
    package="@mmenm/registry-wait-spike"
    dir="$(mktemp -d)"
    jq -n --arg name "$package" --arg version "$version" --arg repo "https://github.com/$GITHUB_REPOSITORY.git" '{
      name: $name, version: $version, description: "Scratch package for wyrd-company/intentional-release#123",
      main: "index.js", license: "UNLICENSED",
      repository: {type: "git", url: $repo},
      publishConfig: {registry: "https://npm.pkg.github.com"}
    }' >"$dir/package.json"
    printf 'module.exports = %s;\n' "$(jq -n --arg v "$version" '$v')" >"$dir/index.js"
    (cd "$dir" && npm pack --silent --pack-destination "$out" >/dev/null)
    npm="$(jq -nc --arg p "$package" --arg v "$version" '{registry: "https://npm.pkg.github.com", package: $p, version: $v, file: ("mmenm-registry-wait-spike-" + $v + ".tgz")}')"
    crates='[]'
    ;;
  public|public-mismatch)
    npm_version=0.6.3 npm_source=0.6.3 core_source=0.6.3
    if [[ "$scenario" == public-mismatch ]]; then npm_source=0.6.1 core_source=0.6.1; fi
    fetch "https://registry.npmjs.org/@wyrd-company/intentional/-/intentional-$npm_source.tgz" "$out/wyrd-company-intentional-$npm_version.tgz"
    fetch "https://static.crates.io/crates/intentional-core/intentional-core-$core_source.crate" "$out/intentional-core-0.6.3.crate"
    fetch "https://static.crates.io/crates/intentional-cli/intentional-cli-0.6.3.crate" "$out/intentional-cli-0.6.3.crate"
    npm="$(jq -nc '{registry: "https://registry.npmjs.org", package: "@wyrd-company/intentional", version: "0.6.3", file: "wyrd-company-intentional-0.6.3.tgz"}')"
    crates="$(jq -nc '[{name: "intentional-core", version: "0.6.3", file: "intentional-core-0.6.3.crate"}, {name: "intentional-cli", version: "0.6.3", file: "intentional-cli-0.6.3.crate"}]')"
    ;;
  *) echo "::error::Unknown scenario $scenario"; exit 1 ;;
esac
staged="$(cd "$out" && sha256sum -- * | jq -Rnc '[inputs | capture("^(?<sha256>[0-9a-f]{64})  (?<name>.+)$")]')"
echo "Staged: $staged"
{
  printf 'staged=%s\n' "$staged"
  printf 'npm=%s\n' "$npm"
  printf 'crates=%s\n' "$crates"
} >>"$GITHUB_OUTPUT"
