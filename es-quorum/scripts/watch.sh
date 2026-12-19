#!/usr/bin/env bash
# Show, once a second, what every Elasticsearch node believes: who the
# master is, the current term, and the voting configuration. One column per
# worker ("machine"). Each node is asked for its *local* view, so during a
# partition you can see nodes disagree.
#
# Usage: watch.sh [--once]
# Also appends every sample to out/watch-<start time>.csv for charts.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

once=no
[[ ${1:-} == --once ]] && once=yes

mkdir -p "$LAB_DIR/out"
csv="$LAB_DIR/out/watch-$(date +%Y%m%d-%H%M%S).csv"
[[ $once == no ]] && echo "time,worker,pod,container,network,master,term,voters" >"$csv"

mapfile -t ws < <(workers)
if ((${#ws[@]} == 0)); then
  echo "No workers found for kind cluster '$CLUSTER'. Run 'make up' first." >&2
  exit 1
fi

short() { echo "${1#"$CLUSTER"-}"; } # es-quorum-worker2 -> worker2, es-quorum-es-node-1 -> es-node-1

header() {
  printf '%-8s' time
  for w in "${ws[@]}"; do printf ' | %-36s' "$(short "$w")"; done
  printf '\n'
}

# Probe one worker; prints "<cell>\t<csv line>". Run in parallel per worker.
probe() {
  local now=$1 w=$2 pod=$3 state net view cell master="" term="" voters=""
  state=$(container_state "$w")
  net=$(on_network "$w")
  if [[ $state == paused ]]; then
    cell="PAUSED"
  elif [[ $state != running ]]; then
    cell="STOPPED"
  elif [[ -z $pod ]]; then
    cell="(no Elasticsearch)"
  elif view=$(local_view "$w" 2>/dev/null) && [[ -n $view ]]; then
    master=$(jq -r '.master // "none"' <<<"$view")
    term=$(jq -r '.term // "?"' <<<"$view")
    voters=$(jq -r '.voters | map(sub("^'"$CLUSTER"'-es-"; "")) | join(" ")' <<<"$view")
    master=${master#"$CLUSTER"-es-}
    cell="${pod#"$CLUSTER"-es-}: master=$master t$term"
  else
    cell="${pod#"$CLUSTER"-es-}: no answer"
  fi
  [[ $net == no ]] && cell="$cell [CUT OFF]"
  printf '%s\t%s\n' "$cell" "$now,$w,$pod,$state,$net,$master,$term,\"$voters\""
}

sample() {
  local now pods w i pod tmp line
  now=$(date +%H:%M:%S)
  pods=$(pods_by_worker)
  tmp=$(mktemp -d)
  for i in "${!ws[@]}"; do
    w=${ws[$i]}
    pod=$(awk -v w="$w" '$1 == w { print $2 }' <<<"$pods")
    probe "$now" "$w" "$pod" >"$tmp/$i" &
  done
  wait
  printf '%-8s' "$now"
  for i in "${!ws[@]}"; do
    line=$(<"$tmp/$i")
    printf ' | %-36s' "${line%%$'\t'*}"
    [[ $once == no ]] && echo "${line#*$'\t'}" >>"$csv"
  done
  printf '\n'
  rm -rf "$tmp"
}

if [[ $once == yes ]]; then
  header
  sample
  exit 0
fi

echo "Writing samples to $csv (Ctrl+C to stop)"
n=0
while true; do
  ((n % 20 == 0)) && header
  sample
  n=$((n + 1))
  sleep 0.5
done
