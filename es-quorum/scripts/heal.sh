#!/usr/bin/env bash
# Undo every failure the experiments inject: unpause paused workers, start
# stopped ones and reconnect cut-off ones, each with its original IP.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

for w in $(workers); do
  state=$(container_state "$w")
  case $state in
    paused)
      echo "Unpausing $w"
      docker unpause "$w" >/dev/null
      ;;
    exited | created)
      echo "Starting $w (with its original IP)"
      # Re-attach with a fixed address before starting, so the worker comes
      # back on the IP its kubelet and certificates expect.
      if [[ $(on_network "$w") == yes ]]; then docker network disconnect "$NET" "$w"; fi
      reconnect "$w"
      docker start "$w" >/dev/null
      ;;
  esac
  if [[ $(container_state "$w") == running && $(on_network "$w") == no ]]; then
    echo "Reconnecting $w to the $NET network"
    reconnect "$w"
  fi
done

echo "Waiting for all Kubernetes nodes to be Ready"
k wait --for=condition=Ready nodes --all --timeout=3m >/dev/null
echo "Waiting for Elasticsearch to be green again"
wait_healthy
echo "Healed."
