# Shared by the crates.io scripts: the sparse index path Cargo reads.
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
    --output "$2" --write-out '%{http_code}' "https://index.crates.io/$(index_path "$1")"
}
# Seconds since $start, and whether $bound seconds have passed.
elapsed() { awk -v s="$start" -v n="$(date +%s.%N)" 'BEGIN { printf "%.2f", n - s }'; }
past_bound() { awk -v s="$start" -v n="$(date +%s.%N)" -v b="$bound" 'BEGIN { exit !(n - s >= b) }'; }
