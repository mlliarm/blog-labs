#!/usr/bin/env bash
# Shared helpers for the es-quorum lab. Source it; don't run it.
#
# Elasticsearch is reached through `docker exec` into the kind worker and
# `crictl exec` into the Elasticsearch container, never through the
# Kubernetes API or a port-forward. That keeps working when a worker is cut
# off from the network, which is exactly when its own view matters most.

CLUSTER=es-quorum
NET=kind
CTX="kind-$CLUSTER"
LAB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
STATE_DIR="$LAB_DIR/.state"

k() { kubectl --context "$CTX" "$@"; }

# Worker containers (= Kubernetes nodes), in order: es-quorum-worker, -worker2, ...
workers() {
  docker ps -a \
    --filter "label=io.x-k8s.kind.cluster=$CLUSTER" \
    --filter "label=io.x-k8s.kind.role=worker" \
    --format '{{.Names}}' | sort -V
}

# running | paused | exited | ...
container_state() { docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null || echo missing; }

# yes if the worker is attached to the kind network
on_network() {
  if docker inspect -f '{{json .NetworkSettings.Networks}}' "$1" 2>/dev/null |
    jq -e --arg n "$NET" 'has($n)' >/dev/null; then echo yes; else echo no; fi
}

password() {
  if [[ ! -s "$STATE_DIR/password" ]]; then
    mkdir -p "$STATE_DIR"
    k get secret "$CLUSTER-es-elastic-user" \
      -o go-template='{{.data.elastic | base64decode}}' >"$STATE_DIR/password"
  fi
  cat "$STATE_DIR/password"
}

# es_on <worker> <path> [extra curl args...]
# Calls the Elasticsearch node running on <worker>, from inside its container.
# Requests time out after ES_TIMEOUT seconds (default 3).
# Exit codes: 0 ok, 3 no Elasticsearch container on that worker, other = failure.
es_on() {
  local worker=$1 path=$2 t=${ES_TIMEOUT:-3}
  shift 2
  timeout $((t + 2)) docker exec "$worker" bash -c '
    id=$(crictl ps --name "^elasticsearch$" --state running -q 2>/dev/null | head -n1)
    [[ -n $id ]] || exit 3
    pw=$1 path=$2 t=$3; shift 3
    crictl exec "$id" curl -sk --max-time "$t" -u "elastic:$pw" "https://localhost:9200$path" "$@"
  ' _ "$(password)" "$path" "$t" "$@"
}

# This node's own (local) view: its master, term and voting configuration.
# Prints JSON: {"master": "...", "term": N, "voters": ["...", ...]}
local_view() {
  es_on "$1" '/_cluster/state/master_node,nodes,metadata?local=true&filter_path=master_node,nodes.*.name,metadata.cluster_coordination.term,metadata.cluster_coordination.last_committed_config' |
    jq -c '
      (.nodes // {}) as $n
      | { master: (if .master_node then ($n[.master_node].name // .master_node) else null end),
          term: .metadata.cluster_coordination.term,
          voters: [ (.metadata.cluster_coordination.last_committed_config // [])[]
                    | ($n[.].name // .[0:6]) ] | sort }'
}

# Pod name of the Elasticsearch node on each worker: "worker pod" lines.
pods_by_worker() {
  k get pods -l "elasticsearch.k8s.elastic.co/cluster-name=$CLUSTER" \
    -o jsonpath='{range .items[*]}{.spec.nodeName}{" "}{.metadata.name}{"\n"}{end}' 2>/dev/null
}

worker_of_pod() { pods_by_worker | awk -v p="$1" '$2 == p { print $1 }'; }

# The elected master, as seen by the first worker that answers.
current_master() {
  local w m
  for w in $(workers); do
    [[ $(container_state "$w") == running ]] || continue
    m=$(local_view "$w" 2>/dev/null | jq -r '.master // empty') || continue
    if [[ -n $m ]]; then echo "$m"; return 0; fi
  done
  return 1
}

# Remember each worker's IP addresses, so a stopped or disconnected worker
# can come back with the same address (the kubelet is configured with it).
save_ips() {
  mkdir -p "$STATE_DIR"
  local w
  for w in $(workers); do
    docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}} {{(index .NetworkSettings.Networks \"$NET\").GlobalIPv6Address}}" "$w" \
      >"$STATE_DIR/ip-$w"
  done
}

# Reattach a worker to the kind network with its saved addresses.
reconnect() {
  local w=$1 ip ip6 args=()
  read -r ip ip6 <"$STATE_DIR/ip-$w"
  [[ -n $ip ]] && args+=(--ip "$ip")
  [[ -n ${ip6:-} ]] && args+=(--ip6 "$ip6")
  docker network connect "${args[@]}" "$NET" "$w"
}

# Wait until every Elasticsearch pod is Ready and the cluster reports green.
# Don't trust the Elasticsearch resource's status here: ECK can't update it
# while the cluster has no master, so it can still say "green".
wait_healthy() {
  local w
  sleep 5
  k wait --for=condition=Ready pod -l "elasticsearch.k8s.elastic.co/cluster-name=$CLUSTER" --timeout=10m >/dev/null
  for _ in $(seq 1 60); do
    for w in $(workers); do
      [[ $(container_state "$w") == running ]] || continue
      if ES_TIMEOUT=20 es_on "$w" '/_cluster/health?wait_for_status=green&timeout=15s' 2>/dev/null |
        jq -e '.status == "green"' >/dev/null; then
        return 0
      fi
    done
    sleep 5
  done
  echo "Elasticsearch did not turn green in time" >&2
  return 1
}
