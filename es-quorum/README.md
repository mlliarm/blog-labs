# es-quorum: quorums and master elections, on a laptop

The lab for the blog post **"Why three master nodes? Quorums, elections and the maths of staying up"** (link to follow when the post is published).

It runs a three-node Elasticsearch cluster on [kind](https://kind.sigs.k8s.io/) with [ECK](https://www.elastic.co/docs/deploy-manage/deploy/cloud-on-k8s), then breaks it on purpose: kill the master, stop its machine, freeze it, cut it off the network, lose the quorum, and change the number of master-eligible nodes. A watcher shows what every node believes while that happens.

## What you need

| | |
|---|---|
| Docker | any recent version |
| [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation) | `v0.33.0` (tested) |
| kubectl | within one minor version of Kubernetes `v1.37` |
| `jq`, `curl`, `make`, `bash` | |
| Free memory | ~5.5 GB (~6 GB during experiment 6), measured |
| Free disk | ~3 GB for images |
| Linux inotify limits | at least 512 instances and 524288 watches (see below) |

Pinned versions live in [`../common/versions.env`](../common/versions.env); Elasticsearch `9.6.0` is set in [`es-quorum.yaml`](es-quorum.yaml).

kind runs one container per node, and Linux's default inotify limits are too low for five of them: kube-proxy then crashes with "too many open files" on some workers, those workers lose cluster DNS, and Elasticsearch can't start there. `make check` (run by `make up`) refuses to start if the limits are too low. Raise them until the next reboot with:

```bash
sudo sysctl -w fs.inotify.max_user_instances=512 fs.inotify.max_user_watches=524288
```

To keep them across reboots, put the same two settings in a file under `/etc/sysctl.d/`. See also [kind's known issues](https://kind.sigs.k8s.io/docs/user/known-issues/#pod-errors-due-to-too-many-open-files).

## The setup

- **kind cluster** ([`kind-config.yaml`](kind-config.yaml)): one control plane and four workers. Each worker plays one *machine*. Three run an Elasticsearch node each; the fourth is spare until experiment 6.
- **ECK** from Elastic's plain manifests; no Helm.
- **Elasticsearch** ([`es-quorum.yaml`](es-quorum.yaml)): three nodes that are both master-eligible and data nodes, 1 GiB of memory each, at most one per worker. Production clusters usually run dedicated masters; elections work the same way.
- **Test index** `quorum-test`: 1 shard with 2 replicas, so every node holds a full copy.

## Quick start

```bash
make up        # cluster, ECK, Elasticsearch, test index (first run: several minutes)
make watch     # in a second terminal: every node's view, once a second
make exp-1     # run an experiment, then watch the other terminal
make heal      # undo experiments 2-5
make reset     # back to 3 nodes after experiments 6-7
make chart     # turn the watcher's CSV into SVG timelines
make down      # delete everything
```

`make help` lists all targets.

## Reading the watcher

```
time     | worker                               | worker2                              | worker3                              | worker4
12:00:01 | node-0: master=node-1 t3             | node-1: master=node-1 t3             | node-2: master=node-1 t3             | (no Elasticsearch)
```

- Each column is a worker (a machine) and the Elasticsearch node running on it.
- `master=` is who **that node** thinks the master is, from its own local cluster state, and `t3` is its current **term**. Each election starts a new, higher term.
- It samples all workers in parallel, about once a second.
- `PAUSED`, `STOPPED` and `[CUT OFF]` show the failures injected by the experiments.
- Every sample, including the voting configuration, is also written to `out/watch-<time>.csv` for charts.

The watcher reaches each node with `docker exec` into its worker and `crictl exec` into the Elasticsearch container, not through the Kubernetes API or a port-forward. That's why it can still ask a node cut off from the network what it believes.

## The experiments

Run them one at a time with the watcher open. Restore the cluster before the next one.

| | Command | What happens | What to look for | Restore |
|---|---|---|---|---|
| 1 | `make exp-1` | The elected master's pod is deleted (a graceful restart) | ECK's pre-stop hook keeps the node running for ~50 s so traffic can drain; then the master shuts down and a new one is elected within about a second. The pod restarts and rejoins as a follower | Nothing to do |
| 2 | `make exp-2` | The master's worker is killed (`docker kill`: the plug is pulled) | A new master within about a second: the dead node's connections break at once. The old pod can't move (its volume lives on the dead worker), so it waits | `make heal` |
| 3 | `make exp-3` | The master's worker is paused (a machine freezes, like a very long GC pause) | Its connections stay open, so the others need ~30 s of failed checks before electing a new master. After healing, the old master sees a higher term and follows | `make heal` |
| 4 | `make exp-4` | The master's worker is cut off the network | The majority elects a new master after ~30 s. The isolated node keeps believing it's the master for ~30 s longer, but can't commit anything without a quorum, then steps down. After reconnecting it may drop out once more while stale connections time out | `make heal` |
| 5 | `make exp-5` | Two of the three Elasticsearch machines are killed | No quorum, no master: a write is rejected with `503 cluster_block_exception … no master`, while a search still answers from the survivor's local copy | `make heal` |
| 6 | `make exp-6` | The cluster is scaled to 4 nodes | Four master-eligible nodes, but only three voters: Elasticsearch keeps the voting configuration odd | `make reset` |
| 7 | `make exp-7` | The cluster is scaled from 3 nodes to 1 | ECK removes one node at a time: it adds a voting exclusion, so the node stops voting, then deletes it. If the master is excluded, it hands over first | `make reset` |

The timings above are from one test run on a laptop; they depend on Elasticsearch's fault-detection settings and on your machine.

Don't trust the `HEALTH` column of `kubectl get elasticsearch` during experiments: while the cluster has no master, ECK can't update it, so it can still say `green`. The lab's scripts check the pods and Elasticsearch itself instead.

## Charts

`make chart` turns the newest watcher CSV in `out/` into two SVG timelines, light and dark: one lane per worker, coloured by who that node believes is the master, with the term in each segment. To zoom in on one experiment, add markers or a title, call the script directly:

```bash
python3 scripts/plot_timeline.py out/watch-<time>.csv -o out/exp4.svg \
  --from 14:21:15 --to 14:24:05 \
  --title "Experiment 4: the master is cut off the network" \
  --event "14:21:29=cut off" --event "14:22:43=reconnected"
```

It needs only Python 3's standard library. The node colours (up to three; any further node is grey and labelled) are chosen to stay distinguishable with common forms of colour blindness.

## Caveats

- All "machines" share one laptop: these are simulated failures, with no real disks, power supplies or switches.
- Never stop, pause or disconnect the control-plane container (`es-quorum-control-plane`); the experiments only touch workers.
- `make heal` reconnects workers with the IP addresses saved by `make up`. If you recreate the cluster by hand, run `make up` again to refresh them.

## Cleaning up

```bash
make down
```

This deletes the kind cluster and the lab's local state. Watcher output in `out/` is kept.
