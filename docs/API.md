# The helper's API

The app and the `ghoststate` command both drive the background helper (`ghoststated`) through a local
HTTP API. Scripts can use it too. For using models, use the **model router** instead
(`http://127.0.0.1:47821/v1`, OpenAI- and Anthropic-compatible; see Connect); this API is for managing
Ghost State itself.

## Connecting

- The helper writes its port to `~/Library/Application Support/GhostState/helper.json` (`"port"`).
- Every request needs `Authorization: Bearer TOKEN`, with the token from
  `~/Library/Application Support/GhostState/token` (readable only by you).
- Requests must be addressed to `127.0.0.1` or `localhost`. Paths start with `/v1`.
- Bodies and answers are JSON with `snake_case` keys. Long operations return a **job** right away
  (`id`, `kind`, `status`, `progress`); follow it with `GET /v1/jobs/ID` or the event stream.

```bash
DIR="$HOME/Library/Application Support/GhostState"
PORT=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["port"])' "$DIR/helper.json")
curl -s -H "Authorization: Bearer $(cat "$DIR/token")" "http://127.0.0.1:$PORT/v1/state"
```

`GET /v1/health` needs no token and answers `{"ok": true, "version": …}`.

## Endpoints

| Method and path | What |
|---|---|
| `GET /v1/state` | Memory, engines (with what each runs) and recent jobs |
| `GET /v1/events` | The same state as server-sent events, every 2 seconds |
| `GET /v1/models[?refresh=1]` | Every model Ghost State can see |
| `GET /v1/models/ID/launch` | The engine and context Ghost State would start the model with |
| `POST /v1/models/ID/trash` | Move a model to the Trash (job) |
| `POST /v1/models/ID/join` | Make a one-file copy of a split model (job) |
| `GET /v1/library` | Disk use by kind of model, and free space per disk |
| `POST /v1/engines/ENGINE/start` | `{"model_id": ID, "options": {"context_tokens": N, …}}`: start a model (job) |
| `POST /v1/engines/ENGINE/stop` | Stop it (job); during a start, cancels the start |
| `POST /v1/engines/ENGINE/benchmark` | Measure the running model's speed (job) |
| `POST /v1/engines/ENGINE/install`, `…/update` | Install or update an engine (job) |
| `GET /v1/engines/ENGINE/logs?lines=N` | The engine's recent output |
| `GET /v1/engines/versions[?refresh=1]` | Each engine's installed and latest version |
| `GET /v1/jobs`, `GET /v1/jobs/ID` | Jobs, or one job |
| `POST /v1/jobs/ID/cancel` | Cancel a job |
| `POST /v1/downloads/ID/pause`, `…/resume`, `…/move` | Manage the download queue |
| `GET /v1/hub/search?q=…` | Search Hugging Face |
| `GET /v1/hub/variants?repo=OWNER/NAME` | A repository's download choices, with whether each fits |
| `GET /v1/hub/files`, `/v1/hub/model`, `/v1/hub/readme` | A repository's files, details and summary |
| `POST /v1/hub/download` | `{"repo": …, "variant": …}`: queue a download (job) |
| `GET /v1/history?hours=N` | Memory, swap and speed over time |
| `GET /v1/activity`, `GET /v1/requests` | Past jobs, and requests through the router |
| `GET /v1/usage?hours=N&buckets=N` | Tokens generated through the router, by model and tool |
| `GET /v1/measurements`, `/v1/benchmarks`, `/v1/duplicates` | Memory models really used, benchmark results, duplicate files |
| `GET /v1/settings`, `PUT /v1/settings` | Idle unloading, router port and sharing, default model, and more |

The Swift client in [`Sources/GhostCore/GhostClient.swift`](../Sources/GhostCore/GhostClient.swift) calls
every endpoint and is the most exact reference for the bodies. The API may change before 1.0.
