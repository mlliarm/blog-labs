# blog-labs

Runnable labs for posts on [milia.dev/blog](https://milia.dev/blog): small, laptop-sized setups that let you rerun every experiment in a post yourself.

## Labs

| Lab | Post | What it shows |
|---|---|---|
| [es-quorum](es-quorum/) | "Why three master nodes? Quorums, elections and the maths of staying up" (coming soon) | Master elections, quorums and failures in an Elasticsearch cluster on kind + ECK |

## Conventions

- **One folder per post**, each with its own README: what it shows, what it needs (including memory), and how to run it.
- **Pinned versions.** Shared tool and image versions live in [`common/versions.env`](common/versions.env). Labs are tested with exactly those versions; posts get read long after they're written.
- **One tag per published post** (for example `es-quorum-v1`). The post links to that tag, so readers get the code the post describes even after the lab changes.
- **Laptop-sized.** Every lab says how much free memory it needs.

## Shared pieces

- [`common/versions.env`](common/versions.env): pinned versions of kind, its Kubernetes node image and ECK.
- [`common/install-eck.sh`](common/install-eck.sh): installs the ECK operator from Elastic's plain manifests.

## License

Code in this repository is released under the [MIT License](LICENSE).
