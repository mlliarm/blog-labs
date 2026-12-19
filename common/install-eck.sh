#!/usr/bin/env bash
# Install the ECK operator from Elastic's plain manifests (no Helm needed).
# Usage: install-eck.sh <kube-context>   (ECK_VERSION from versions.env)
set -euo pipefail

ctx=${1:?usage: install-eck.sh <kube-context>}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=versions.env
. "$here/versions.env"

base="https://download.elastic.co/downloads/eck/${ECK_VERSION}"
echo "Installing ECK ${ECK_VERSION} into context ${ctx}"
kubectl --context "$ctx" apply --server-side -f "$base/crds.yaml"
kubectl --context "$ctx" apply --server-side -f "$base/operator.yaml"
kubectl --context "$ctx" -n elastic-system rollout status statefulset/elastic-operator --timeout=5m
