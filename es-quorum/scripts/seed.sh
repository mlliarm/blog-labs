#!/usr/bin/env bash
# Create a small test index with a full copy on every node (1 primary +
# 2 replicas), so searches can keep working when nodes are lost.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

w=$(workers | head -n1)
if [[ $(es_on "$w" /quorum-test -o /dev/null -w '%{http_code}' -I) == 200 ]]; then
  echo "Index quorum-test already exists; skipping."
  exit 0
fi
echo "Creating index quorum-test (1 shard, 2 replicas)"
es_on "$w" /quorum-test -XPUT -H 'Content-Type: application/json' \
  -d '{"settings": {"number_of_shards": 1, "number_of_replicas": 2}}' >/dev/null

body=""
for i in $(seq 1 100); do
  body+=$'{"index":{}}\n'"{\"n\": $i, \"msg\": \"hello $i\"}"$'\n'
done
es_on "$w" '/quorum-test/_bulk?refresh=true' -XPOST -H 'Content-Type: application/x-ndjson' \
  --data-binary "$body" | jq -r '"Indexed \(.items | length) documents, errors: \(.errors)"'

ES_TIMEOUT=130 es_on "$w" '/_cluster/health/quorum-test?wait_for_status=green&timeout=120s' |
  jq -r '"quorum-test health: \(.status)"'
