# Shared by the crates.io scripts. REGISTRY names the sparse index Cargo
# reads, its name for Cargo, and the Cargo workspace that publishes:
# {"index": "https://index.crates.io", "cargo": "crates-io", "workspace": ""}.
index_url="$(jq -er .index <<<"${REGISTRY:-null}" 2>/dev/null)" || index_url=https://index.crates.io
index_path() {
  local lower="${1,,}"
  case "${#lower}" in
    1|2) echo "${#lower}/$lower" ;;
    3) echo "3/${lower:0:1}/$lower" ;;
    *) echo "${lower:0:2}/${lower:2:2}/$lower" ;;
  esac
}
now() { date -u +%FT%T.%3NZ; }
# Writes the index entry for $1 to $2 and prints the HTTP status.
index_entry() {
  curl --silent --show-error --retry 3 --max-time 60 --header 'Cache-Control: no-cache' \
    --output "$2" --write-out '%{http_code}' "$index_url/$(index_path "$1")"
}
# The URL Cargo downloads crate $1 version $2 from, by the index's config.json.
download_url() {
  local dl
  dl="$(curl --fail --silent --show-error --retry 3 --max-time 60 "$index_url/config.json" | jq -er .dl)"
  if [[ "$dl" == *"{"* ]]; then
    local lower="${1,,}" prefix
    prefix="$(index_path "$1")"; prefix="${prefix%/*}"
    dl="${dl//\{crate\}/$1}"; dl="${dl//\{version\}/$2}"; dl="${dl//\{prefix\}/$prefix}"; dl="${dl//\{lowerprefix\}/${prefix,,}}"
    echo "$dl"
  else
    echo "$dl/$1/$2/download"
  fi
}
# Prints listed, missing or yanked for crate $1 version $2, and its checksum.
crate_state() {
  local entry status
  entry="$(mktemp)"
  status="$(index_entry "$1" "$entry")"
  if [[ "$status" == 404 ]]; then echo "missing"; return; fi
  if [[ "$status" != 200 ]]; then echo "error $status"; return; fi
  jq -sr --arg v "$2" 'map(select(.vers == $v)) | first
    | if . == null then "missing" elif .yanked then "yanked " + .cksum else "listed " + .cksum end' "$entry"
}
# Seconds since $start, and whether $bound seconds have passed.
elapsed() { awk -v s="$start" -v n="$(date +%s.%N)" 'BEGIN { printf "%.2f", n - s }'; }
past_bound() { awk -v s="$start" -v n="$(date +%s.%N)" -v b="$bound" 'BEGIN { exit !(n - s >= b) }'; }
# Waits until the index lists crate $1 version $2 unyanked, every five seconds
# up to $bound seconds, and checks its checksum against $3.
wait_listed() {
  local state polls=0
  start="$(date +%s.%N)"
  while :; do
    polls=$((polls + 1))
    state="$(crate_state "$1" "$2")"
    case "$state" in
      "listed $3") echo "$(now) $1 $2 listed with the staged checksum after $(elapsed) s, poll $polls"; return 0 ;;
      listed*|yanked*) echo "::error::crates.io lists $1 $2 as ${state%% *} with checksum ${state#* }, not the staged $3."; return 1 ;;
    esac
    if past_bound; then echo "::error::The index did not list $1 $2 within $bound s ($polls polls, last: $state)."; return 1; fi
    echo "$(now) $1 $2 not listed yet ($state), poll $polls"
    sleep 5
  done
}
