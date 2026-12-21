# Security policy

## Reporting a vulnerability

Please report security problems privately, not in a public issue: use **Report a vulnerability** on the
repository's [Security tab](https://github.com/SaturdaysinthePark/ghost-state/security/advisories/new).
Include what you found, how to reproduce it, and the version (`ghoststate version`).

You should hear back within a week. Once a fix is released, the advisory is published with credit to you,
unless you would rather not be named.

## Supported versions

Only the latest release gets security fixes.

## What is in scope

Ghost State runs locally, but these parts accept requests or run code, and are in scope:

- **The helper's API** (`ghoststated`, `127.0.0.1:47820` by default): requests must carry the 256-bit token
  in `~/Library/Application Support/GhostState/token` (owner-only) and be addressed to localhost.
- **The model router** (`127.0.0.1:47821` by default): it refuses browser requests (any `Origin` header)
  and requests not addressed to localhost. With **Share with other devices** on, it also listens on the
  network and requires the network key from the Connect screen, checked before a request's body is read.
  That traffic is plain HTTP, not encrypted: share only on a network you trust.
- **The engines Ghost State starts** listen on `127.0.0.1` without a key, like when you start them yourself.
  llama.cpp and MLX would let any website open in your browser use them; Ghost State turns that off.
- **`ghoststate://` links**: they may open a model's card or ask to start a model; Ghost State always
  asks before starting anything.
- **App recipes** (`~/.ghoststate/recipes/*.json`): a recipe runs the commands it lists, so a recipe is
  code. Only add recipes you trust.
- **Coding tests**: the model's code runs in a sandbox with no network and no writes outside a scratch folder.
- **What Ghost State stops or deletes**: only engines it started (by id, never a client-supplied pid or
  path), and only model files inside the folders it scans, by moving them to the Trash.

Out of scope: the engines themselves (llama.cpp, MLX, Ollama…) and the models they run. Report those to
their own projects.
