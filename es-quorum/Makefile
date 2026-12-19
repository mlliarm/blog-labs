include ../common/versions.env
export

CLUSTER := es-quorum
CTX     := kind-$(CLUSTER)
K       := kubectl --context $(CTX)

.PHONY: help check up cluster eck es seed watch status chart exp-1 exp-2 exp-3 exp-4 exp-5 exp-6 exp-7 heal reset down

help: ## Show the available targets
	@grep -hE '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{ printf "  make %-8s %s\n", $$1, $$2 }'

check: ## Check the tools this lab needs
	@for t in docker kind kubectl jq curl; do \
	  command -v $$t >/dev/null || { echo "missing: $$t"; exit 1; }; done
	@kind version | grep -q '$(KIND_VERSION)' || echo "note: tested with kind $(KIND_VERSION), you have $$(kind version)"
	@# kind needs more inotify instances than Linux allows by default for a 5-node cluster;
	@# too few and kube-proxy crashes with "too many open files" on some workers.
	@if [ -r /proc/sys/fs/inotify/max_user_instances ]; then \
	  i=$$(cat /proc/sys/fs/inotify/max_user_instances); w=$$(cat /proc/sys/fs/inotify/max_user_watches); \
	  if [ $$i -lt 512 ] || [ $$w -lt 524288 ]; then \
	    echo "inotify limits too low (instances=$$i, watches=$$w). Raise them first:"; \
	    echo "  sudo sysctl -w fs.inotify.max_user_instances=512 fs.inotify.max_user_watches=524288"; \
	    exit 1; fi; fi
	@echo "Tools OK"

up: check cluster eck es seed ## Create everything: kind cluster, ECK, Elasticsearch, test index
	@echo
	@echo "Ready. Run 'make watch' in another terminal, then 'make exp-1'."

cluster:
	@kind get clusters 2>/dev/null | grep -qx $(CLUSTER) || \
	  kind create cluster --config kind-config.yaml --image $(KIND_NODE_IMAGE)

eck:
	@../common/install-eck.sh $(CTX)

es:
	$(K) apply -f es-quorum.yaml
	@echo "Waiting for Elasticsearch to be green (first run pulls the image; can take several minutes)"
	@until [ "$$($(K) get pods -l elasticsearch.k8s.elastic.co/cluster-name=$(CLUSTER) --no-headers 2>/dev/null | wc -l)" -ge 3 ]; do sleep 5; done
	@bash -c '. scripts/lib.sh && wait_healthy && save_ips && echo "Saved worker IPs to .state/"'

seed: ## Create the test index (1 shard, 2 replicas)
	@scripts/seed.sh

watch: ## Show every node's view of the master, once a second
	@scripts/watch.sh

status: ## Show every node's view once
	@scripts/watch.sh --once

chart: ## Plot the latest watcher CSV as SVG timelines (light and dark)
	@csv=$$(ls -t out/watch-*.csv 2>/dev/null | head -n1); \
	  [ -n "$$csv" ] || { echo "No watcher CSV in out/ yet: run 'make watch' first"; exit 1; }; \
	  base=$${csv%.csv}; \
	  python3 scripts/plot_timeline.py "$$csv" -o "$$base.svg" $(CHART_ARGS) && \
	  python3 scripts/plot_timeline.py "$$csv" -o "$$base-dark.svg" --theme dark $(CHART_ARGS)

exp-1: ## Kill the elected master's pod
	@scripts/exp.sh 1
exp-2: ## Stop the master's machine (worker)
	@scripts/exp.sh 2
exp-3: ## Freeze the master's machine (docker pause)
	@scripts/exp.sh 3
exp-4: ## Cut the master's machine off the network
	@scripts/exp.sh 4
exp-5: ## Stop two of three machines: no quorum
	@scripts/exp.sh 5
exp-6: ## Scale to 4 nodes and inspect the voters
	@scripts/exp.sh 6
exp-7: ## Scale from 3 nodes to 1 safely
	@scripts/exp.sh 7

heal: ## Undo experiments 2-5: unpause, restart, reconnect
	@scripts/heal.sh

reset: ## Back to the 3-node cluster after experiments 6-7
	@# Scale back first: with fewer than 3 nodes the test index can't be green,
	@# so healing first would wait forever.
	$(K) apply -f es-quorum.yaml
	@scripts/heal.sh
	@until [ "$$($(K) get pods -l elasticsearch.k8s.elastic.co/cluster-name=$(CLUSTER) --no-headers 2>/dev/null | wc -l)" -eq 3 ]; do sleep 5; done
	@bash -c '. scripts/lib.sh && wait_healthy'
	@echo "Back to 3 nodes, green."

down: ## Delete the kind cluster and local state
	kind delete cluster --name $(CLUSTER)
	rm -rf .state
