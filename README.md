# noomesh

Public staging ground for the noomesh mesh runtime (the open release of the
PAI Metis fleet plane). Today it hosts exactly one thing:

- `scripts/bootstrap-node.sh` — the node bootstrap script, fetched by a
  machine that is not yet on the mesh overlay and therefore cannot reach a
  controller. It installs Tailscale, joins with a single-use auth key, and
  (when `TOKEN`/`PAI_URL` are provided) chains into controller enrollment.

The script contains no secrets — keys are passed to it, single-use, minted
per node. The full runtime will land here as the OSS migration proceeds.

## Licence

Apache-2.0 — see `LICENSE`. This is the installer a stranger runs first; it is licensed to be maximally runnable, like the `noomesh-python` and `noomesh-rust` clients.
