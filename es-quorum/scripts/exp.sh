#!/usr/bin/env bash
# Run one experiment. Keep `make watch` open in another terminal to see the
# cluster react, then run `make heal` (experiments 2-5) or `make reset`
# (experiments 6-7) before the next one.
#
# Usage: exp.sh <1-7>
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

need_master() {
  master=$(current_master) || {
    echo "No elected master right now; run 'make heal' and try again." >&2
    exit 1
  }
  pod="$master" # Elasticsearch node names are the pod names
  worker=$(worker_of_pod "$pod")
  [[ -n $worker ]] || { echo "Can't find the worker running $pod" >&2; exit 1; }
  echo "Elected master: $pod on $worker"
}

show_voters() {
  local w
  for w in $(workers); do
    [[ $(container_state "$w") == running ]] || continue
    local_view "$w" 2>/dev/null | jq -r '"Voting configuration (\(.voters | length) voters): \(.voters | join(", "))"' && return
  done
}

scale_to() {
  echo "Scaling the node set to $1 nodes"
  k patch elasticsearch "$CLUSTER" --type json \
    -p "[{\"op\": \"replace\", \"path\": \"/spec/nodeSets/0/count\", \"value\": $1}]"
}

case ${1:-} in
  1)
    echo "Experiment 1 - a graceful restart: delete the elected master's pod."
    need_master
    k delete pod "$pod" --wait=false
    echo "Deleting a pod is a graceful shutdown: ECK's pre-stop hook keeps Elasticsearch"
    echo "running for up to ~50 s so traffic can drain. Then the master shuts down and"
    echo "the others elect a new one within a second or two; the term goes up."
    echo "The pod comes back on $worker and rejoins as a follower."
    ;;
  2)
    echo "Experiment 2 - a machine dies: kill the master's worker (like pulling the plug)."
    need_master
    docker kill "$worker" >/dev/null
    echo "Killed $worker."
    echo "Watch: a new master is elected. $pod stays Pending: its volume lives on $worker."
    echo "Then run 'make heal' to bring the machine back."
    ;;
  3)
    echo "Experiment 3 - a machine freezes (like a very long GC pause): pause the master's worker."
    need_master
    docker pause "$worker" >/dev/null
    echo "Paused $worker."
    echo "Watch: the others stop hearing from the master and elect a new one."
    echo "Then run 'make heal': the old master wakes up, sees a higher term and follows the new master."
    ;;
  4)
    echo "Experiment 4 - a network partition: cut the master's worker off the network."
    need_master
    docker network disconnect "$NET" "$worker"
    echo "Disconnected $worker from the $NET network."
    echo "Watch: the isolated node loses its quorum and steps down; the majority elects a new master."
    echo "Then run 'make heal' to reconnect it."
    ;;
  5)
    echo "Experiment 5 - losing quorum: kill two of the three Elasticsearch machines."
    need_master
    mapfile -t es_workers < <(pods_by_worker | awk '{ print $1 }' | sort -V)
    other=""
    for w in "${es_workers[@]}"; do [[ $w != "$worker" ]] && { other=$w; break; }; done
    survivor=""
    for w in "${es_workers[@]}"; do [[ $w != "$worker" && $w != "$other" ]] && survivor=$w; done
    docker kill "$worker" "$other" >/dev/null
    echo "Killed $worker and $other; $survivor is alone."
    echo -n "Waiting for $survivor to notice it has no master"
    for _ in $(seq 1 90); do
      m=$(local_view "$survivor" 2>/dev/null | jq -r '.master // empty' || true)
      [[ -z $m ]] && break
      echo -n "."
      sleep 2
    done
    echo
    echo "Write to the survivor:"
    # Without a master, a write waits for one (1 minute by default); cap that at 5 s.
    ES_TIMEOUT=15 es_on "$survivor" '/quorum-test/_doc?timeout=5s' -XPOST -H 'Content-Type: application/json' \
      -d '{"msg": "written without a master?"}' | jq -c '{status, error: .error.type, reason: .error.reason}' || true
    echo "Search on the survivor:"
    es_on "$survivor" '/quorum-test/_search?size=0' |
      jq -c '{hits: .hits.total.value, error: .error.type, status}' || true
    echo "Expected: the write is blocked (no master), the search still answers from the local copy."
    echo "Then run 'make heal' to restore quorum."
    ;;
  6)
    echo "Experiment 6 - an even number of masters: scale to 4 nodes."
    scale_to 4
    echo "Waiting for 4 nodes and green health"
    until [[ $(k get pods -l "elasticsearch.k8s.elastic.co/cluster-name=$CLUSTER" --no-headers 2>/dev/null | wc -l) -eq 4 ]]; do sleep 3; done
    wait_healthy
    show_voters
    echo "Expected: 4 master-eligible nodes but only 3 voters; one is left out to keep the count odd."
    echo "Run 'make reset' to go back to 3 nodes."
    ;;
  7)
    echo "Experiment 7 - shrinking safely: scale from 3 nodes to 1."
    show_voters
    scale_to 1
    echo "ECK removes master-eligible nodes from the voting configuration before deleting them."
    echo "Voting exclusions while it works (printed when they change):"
    last=""
    for _ in $(seq 1 150); do
      out=""
      for w in $(workers); do
        out=$(es_on "$w" '/_cluster/state/metadata?filter_path=metadata.cluster_coordination.voting_config_exclusions' 2>/dev/null) && break
      done
      [[ -n $out ]] || out='{}'
      now=$(jq -c '[.metadata.cluster_coordination.voting_config_exclusions[]?.node_name]' <<<"$out" 2>/dev/null)
      if [[ $now != "$last" ]]; then echo "$(date +%H:%M:%S) exclusions: $now"; last=$now; fi
      [[ $(k get pods -l "elasticsearch.k8s.elastic.co/cluster-name=$CLUSTER" --no-headers 2>/dev/null | wc -l) -eq 1 ]] && break
      sleep 2
    done
    show_voters
    echo "Run 'make reset' to go back to 3 nodes."
    ;;
  *)
    echo "Usage: $0 <1-7>" >&2
    exit 2
    ;;
esac
