# Roadmap

Ghost State is built in phases. Each phase ends with passing checks, a warning-free build and a
hands-on test with real models.

| Phase | What | Status |
|---|---|---|
| 0 | Foundations: SwiftPM layout, check runner, CI | Done |
| 1 | Core, background helper and CLI: scan, memory stats, start/stop/switch engines, jobs, live events, benchmarks | Done |
| 2 | Native app: Dock window and menu bar, notifications, open at login | Done |
| 3 | Library: real metadata from model files, kinds and grouping, Show in Finder, Move to Trash, disk use | Done |
| 4 | All engines: MLX, Ollama, LM Studio and ComfyUI; install help; companion files; one-file copies | Done |
| 5 | History and metrics: memory and swap history, real per-engine memory, fit estimate, live speed, idle unloading, better benchmarks | Done |
| 6 | Use the models: one local OpenAI- and Anthropic-compatible address that starts models on demand; settings for Claude Code, OpenCode, Cline and Python; chat and side-by-side compare | Done |
| 7 | Discover and ship: Hugging Face search and download with a fit check, first-run welcome, update check, DMG packaging and a release workflow (signing needs an Apple Developer account) | Done |
| Wave 1 | Remember everything: Activity kept 30 days, every routed request recorded, idle reminders, audit fixes | Done |
| Wave 2 | Discover: trending rows that fit, sort and filters, model cards, recommended quantization, download queue | Done |
| Wave 3 | Spectral design: light and dark, the ghost, live cards, memory flow, tokens chart, staged loading, hold to Trash, saved chats | Done |
| Wave 4 | Duplicates across apps, measured fit, per-tool usage, `ghoststate://` links, coding tests | Done |
| Wave 5 | Drag to reorder and pause queued downloads, saved comparisons, a guided Connect screen, one icon button for every start/stop, Spectral cards on Overview | Done |
| Wave 6 | Fast and light (Overview 11–21% → 2–3% CPU, Discover 21% → 0.2%), Claude Code one session at a time (`ghoststate claude`), apps gallery on Connect (17 apps), router port and sharing on the network with a key, a model per tool, saved launch settings per model, unused-model clean-up, ⌘K palette, plainer errors | Done |
| Wave 7 | OpenAI's Responses API on the router (Codex CLI, with function and free-form tools, reasoning and streaming) | Done |
| Wave 8 | What's using memory: per-app memory by kind, quit suggestions when a model won't fit or memory is short; OpenCode lists every model | Done |
| Wave 9 | Start preview (memory, speed, load time, what stops); one-click "Add to OpenCode" that keeps its model list current | Done |
| Wave 10 | App recipes (FLiTo), Apple's on-device model as an engine, apps in Discover | Done |
| 8 | First release: signed and notarized 0.1.0 on GitHub Releases, website | Next |

## Also planned

- A "Use this model" entry for Ghost State on Hugging Face model pages (the `ghoststate://` links
  are ready; listing needs Hugging Face's approval).
- More coding tasks (other languages, multi-file edits).
- Memory figures for engines that run inside another app (LM Studio).

Suggestions are welcome in [issues](https://github.com/SaturdaysinthePark/ghost-state/issues).
