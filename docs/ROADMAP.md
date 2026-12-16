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
| 8 | First release: signed and notarized 0.1.0 on GitHub Releases, website | Next |

## Also planned

- A coding test suite inside the app, to compare models on real tasks, not just speed.
- Live speed and idle detection for more engines (today: llama.cpp).
- Memory figures for engines that run inside another app (LM Studio).

Suggestions are welcome in [issues](https://github.com/SaturdaysinthePark/ghost-state/issues).
