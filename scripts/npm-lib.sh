# Shared by the npm scripts. Reads the abbreviated package document npm install
# reads, without cache, with the workflow token for GitHub Packages.
registry="$(jq -er .registry <<<"$NPM")"
package="$(jq -er .package <<<"$NPM")"
version="$(jq -er .version <<<"$NPM")"
file="$(jq -er .file <<<"$NPM")"
encoded="$(jq -rn --arg p "$package" '$p | @uri')"
auth=()
if [[ "$registry" == https://npm.pkg.github.com ]]; then auth=(--header "Authorization: Bearer $GH_TOKEN"); fi
# The fixture registry needs no token to read.
staged_sha256="$(jq -er --arg f "$file" '.[] | select(.name == $f) | .sha256' <<<"$STAGED")"
now() { date -u +%FT%T.%3NZ; }
# Writes the package document to $1 and prints the HTTP status.
packument() {
  curl --silent --show-error --retry 3 --max-time 60 "${auth[@]}" \
    --header 'Cache-Control: no-cache' --header 'Accept: application/vnd.npm.install-v1+json' \
    --output "$1" --write-out '%{http_code}' "$registry/$encoded"
}
# Seconds since $start, and whether $bound seconds have passed.
elapsed() { awk -v s="$start" -v n="$(date +%s.%N)" 'BEGIN { printf "%.2f", n - s }'; }
past_bound() { awk -v s="$start" -v n="$(date +%s.%N)" -v b="$bound" 'BEGIN { exit !(n - s >= b) }'; }
