# noomesh

Public staging ground for the noomesh mesh runtime (the open release of the
PAI Metis fleet plane). Today it hosts exactly one thing:

- `scripts/bootstrap-node.sh` — the node bootstrap script, fetched by a
  machine that is not yet on the mesh overlay and therefore cannot reach a
  controller. It installs Tailscale, joins with a single-use auth key, and
  (when `TOKEN`/`PAI_URL` are provided) chains into controller enrollment.

- `scripts/deenroll-node-local.sh` — the graceful TEARDOWN: run with sudo
  on a node to return it to "never met the fleet" (agent, gate, grants,
  trust anchor, pinned key all removed; the OS untouched). Hosted here so
  tearing a node down never depends on a live controller.

The scripts contain no secrets — keys are passed to it, single-use, minted
per node. The full runtime will land here as the OSS migration proceeds.
