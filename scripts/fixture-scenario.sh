#!/usr/bin/env bash
# Runs one scenario of the release chain's npm or crates.io publisher against
# the fixture registry: stages the fixture package, runs the publisher as a
# first attempt and, when that fails, again as the retry Re-run failed jobs
# would run, then the served check, and for npm a hook that installs from the
# registry. Ends with RESULT: PASS only when the scenario's expectation holds.
set -uo pipefail
scenario="$1"
root="$(pwd)"
port=4873
base="http://127.0.0.1:$port"
work="$(mktemp -d)"
log="$work/registry.log"
export REGISTRY="{\"index\": \"$base/crates/index\", \"cargo\": \"fixture\", \"workspace\": \"$root/fixtures/crates\"}"
export CARGO_REGISTRIES_FIXTURE_INDEX="sparse+$base/crates/index/" CARGO_REGISTRIES_FIXTURE_TOKEN=fixture
export CARGO_HOME="$work/cargo-home"
mkdir -p "$CARGO_HOME" "$work/staged"
expect=finish
case "$scenario" in
  npm-unlisted-retry) flags=(--delay 30); first=(env INJECT_FAIL_AFTER_UPLOAD=1) ;;
  npm-lost-reply) flags=(--delay 30 --lose-first-reply @mmenm/registry-wait-fixture); first=() ;;
  npm-client-duplicate) flags=(--delay 0 --hide-from-curl 3); first=(env INJECT_FAIL_AFTER_UPLOAD=1) ;;
  npm-tarball-late) flags=(--delay 0 --tarball-delay 20); first=() ;;
  crates-delayed-first) flags=(--delay 75); first=() ;;
  crates-second-fails) flags=(--delay 5 --refuse-first spike-cli); first=() ;;
  crates-unlisted-retry) flags=(--delay 40 --lose-first-reply spike-core); first=() ;;
  crates-dependent-unlisted) flags=(--delay 600 --lose-first-reply spike-core); first=(); expect=refuse ;;
  crates-tampered-download) flags=(--delay 0 --tamper-download spike-core); first=(); expect=refuse ;;
  *) echo "unknown scenario $scenario"; exit 2 ;;
esac
python3 -I fixtures/registry.py --port "$port" "${flags[@]}" >"$log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null; echo "--- fixture registry log"; cat "$log"' EXIT
for _ in $(seq 50); do curl -s -o /dev/null "$base/npm/x" && break; sleep 0.1; done
now() { date -u +%FT%T.%3NZ; }
result=PASS
if [[ "$scenario" == npm-* ]]; then
  (cd fixtures/npm && npm pack --silent --pack-destination "$work/staged" >/dev/null)
  file=mmenm-registry-wait-fixture-0.1.0.tgz
  NPM="{\"registry\": \"$base/npm\", \"package\": \"@mmenm/registry-wait-fixture\", \"version\": \"0.1.0\", \"file\": \"$file\"}"
  STAGED="$(cd "$work/staged" && sha256sum -- * | jq -Rnc '[inputs | capture("^(?<sha256>[0-9a-f]{64})  (?<name>.+)$")]')"
  echo "$(now) staged $STAGED"
  echo "=== attempt 1: publish"
  if "${first[@]}" bash scripts/npm-publish.sh "$NPM" "$STAGED" "$work/staged" 0; then
    echo "$(now) attempt 1 publish succeeded"
  else
    echo "$(now) attempt 1 publish failed; === attempt 2 (Re-run failed jobs): publish"
    bash scripts/npm-publish.sh "$NPM" "$STAGED" "$work/staged" 0 || result=FAIL
  fi
  echo "=== served"
  bash scripts/npm-served.sh "$NPM" "$STAGED" 600 || result=FAIL
  echo "=== hook installs from the registry"
  printf '@mmenm:registry=%s/npm/\n' "$base" >"$work/npmrc"
  (NPM_CONFIG_USERCONFIG="$work/npmrc" npm install --ignore-scripts --no-audit --no-fund --prefix "$work/hook" @mmenm/registry-wait-fixture@0.1.0 >/dev/null 2>&1 \
    && echo "$(now) hook installed @mmenm/registry-wait-fixture@$(jq -r .version "$work/hook/node_modules/@mmenm/registry-wait-fixture/package.json")") || result=FAIL
else
  (cd fixtures/crates && rm -rf target/package && cargo package --locked --no-verify --registry fixture -p spike-core -p spike-cli >/dev/null 2>&1 && cp target/package/*.crate "$work/staged/")
  CRATES='[{"name": "spike-core", "version": "0.1.0", "file": "spike-core-0.1.0.crate"}, {"name": "spike-cli", "version": "0.1.0", "file": "spike-cli-0.1.0.crate"}]'
  STAGED="$(cd "$work/staged" && sha256sum -- * | jq -Rnc '[inputs | capture("^(?<sha256>[0-9a-f]{64})  (?<name>.+)$")]')"
  echo "$(now) staged $STAGED"
  if [[ "$scenario" == crates-dependent-unlisted ]]; then
    # Without the publisher's wait: Cargo packages the dependent crate while
    # the registry holds its dependency and does not list it yet.
    echo "=== cargo publish spike-core, whose reply is lost"
    (cd fixtures/crates && cargo publish --locked --no-verify --registry fixture -p spike-core 2>&1 | grep -E 'Uploaded|error|responded')
    echo "=== cargo publish spike-cli at once, without waiting for spike-core to be listed"
    if (cd fixtures/crates && cargo publish --locked --no-verify --registry fixture -p spike-cli 2>&1 | tee "$work/cli.log" | grep -E 'Uploaded|error|required by|failed to select|location searched' ; exit "${PIPESTATUS[0]}"); then
      result=FAIL
    fi
    echo "RESULT: $result ($scenario, expected Cargo to refuse the dependent crate)"
    [[ "$result" == PASS ]]; exit
  fi
  echo "=== attempt 1: publish"
  if "${first[@]}" bash scripts/crates-publish.sh "$CRATES" "$STAGED"; then
    echo "$(now) attempt 1 publish succeeded"
  else
    echo "$(now) attempt 1 publish failed; === attempt 2 (Re-run failed jobs): publish"
    bash scripts/crates-publish.sh "$CRATES" "$STAGED" || result=FAIL
  fi
  echo "=== served"
  if bash scripts/crates-served.sh "$CRATES" "$STAGED" 600; then
    [[ "$expect" == finish ]] || result=FAIL
  else
    [[ "$expect" == refuse ]] || result=FAIL
  fi
fi
echo "RESULT: $result ($scenario, expected the release to ${expect})"
[[ "$result" == PASS ]]
