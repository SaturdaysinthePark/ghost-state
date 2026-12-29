<div align="center">

<img src="docs/assets/icon.png" alt="Ghost State app icon" width="160" height="160">

# Ghost State

**One native Mac app for every local AI model and engine on Apple Silicon.**

See what is installed, what is running and what will fit in memory, then start, stop, swap,
benchmark and clean up models across llama.cpp, MLX, Ollama, LM Studio, Splash, ComfyUI and more —
from the Dock, the menu bar or the command line.

[![CI](https://github.com/SaturdaysinthePark/ghost-state/actions/workflows/ci.yml/badge.svg)](https://github.com/SaturdaysinthePark/ghost-state/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-111?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple_Silicon-native-111)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)

[Download](#download) · [Features](#features) · [Engines](#engines) · [Command line](#command-line) · [Build from source](#build-from-source) · [Roadmap](docs/ROADMAP.md)

<br>

<img src="docs/assets/overview.png" alt="Ghost State overview: the running model, live, and where memory goes" width="880">

</div>

## Why

Running models locally means a different tool, command and model folder for every engine. Each one
guesses at memory on its own, so starting a second model can push a Mac into swap, and nothing tells
you which of your 150 GB of downloads still matters. Ghost State puts all of it in one place and
treats memory as the scarce resource it is on a Mac.

**It works with the tools you have, not instead of them.** LM Studio, Ollama and llama.cpp keep doing
what they do; Ghost State finds their models, starts them on the engine that suits them, and gives
every tool one address.

- **LM Studio** and **Ollama** are engines to Ghost State: their models appear in its library, and it
  starts them through LM Studio's `lms` tool and Ollama's server.
- **llama.cpp, MLX and Splash** run models Ghost State finds anywhere on the Mac, including the Hugging
  Face cache and other apps' folders, with a memory check before each start.
- **Proxies such as llama-swap** switch models behind one address; Ghost State's router does that across
  every engine, for both OpenAI- and Anthropic-style tools, and stops one model before starting the next.

## Download

**[Download the latest beta](https://github.com/SaturdaysinthePark/ghost-state/releases)**: open the `.dmg` and drag
Ghost State into Applications. It is signed and notarized by Apple.

Needs an Apple silicon Mac (M1 or later) with macOS 14 or later. Ghost State is in early development, so
[tell us](https://github.com/SaturdaysinthePark/ghost-state/issues/new/choose) if something breaks. You can also
[build it from source](#build-from-source).

## Features

**Every model, found and understood**
- Finds models in the Hugging Face cache, LM Studio, Ollama, ComfyUI, Ghost State's own folder and any folder you add.
- Reads each model's own files (GGUF headers, `config.json`, `model_index.json`) to tell language
  models from image pipelines, speech, embedding and draft models, and parts such as vision projectors.
- Models split into several files are shown as one; copies of the same model in different
  quantizations are grouped.
- **Duplicates**: the same model file kept by several apps (the Hugging Face cache, LM Studio, a
  downloads folder) is found byte for byte, with how much removing the extra copies frees.
- **Discover** finds GGUF and MLX models (MLX is Apple's own format, usually fastest on Apple silicon). It opens on what is trending and fits this Mac, with sort and filters (size, coding,
  vision, reasoning, publisher), and can list just the models you've liked on Hugging Face. Each model's card has a Faster ↔ Smarter slider over its
  quantizations with the right one for this Mac preselected.
- Downloads queue (drag to reorder, pause, resume), pick up after interruptions, are checked
  against Hugging Face's checksums, and can start the model when they finish.

**Start anything, on the right engine**
- Only engines that can actually run a model are offered, with a reason when none can.
- Files that belong with a model are used automatically: engram tables, vision projectors, and draft
  models of the same family for faster generation (speculative decoding).
- Engines that need a single file get a one-click **one-file copy**, joined natively and checked.
- Switching models stops the previous one first, so two large models never fight for memory.

**Memory you can trust**
- Before starting, a **fit estimate** — weights, context and working memory against what is free —
  warns when a model will push the Mac into swap.
- Real per-engine memory, including memory-mapped weights that other tools miss.
- **Memory over time**: macOS, apps and the running models, live, with a mark where each model started,
  and a preview of where any model would land before you start it.
- Once a model has run, fit estimates use the memory it **really used**, not a formula.
- **History** of free memory, swap, pressure and the running model's memory, kept for 7 days.
- **Idle unloading** stops a model after a set time without requests; with it off, an **idle
  reminder** (a notification with a Stop button) says when a model has sat unused for a while.

**A playground for trying models**
- **Chat** with any model, with pictures for the ones that can see.
- **Images**: describe a picture and watch it being drawn on your Mac, or give it one to change. Every
  picture is kept with its words, settings and seed, as an ordinary PNG file.
- **Transcribe** a recording, a video or your own voice, then play it back line by line, copy the words or save
  subtitles. Nothing leaves your Mac.
- **Compare** two models, or one model on two engines, on the same prompt.

**One address for every model**
- A local router at `http://127.0.0.1:47821/v1` speaks the **OpenAI (Chat Completions and Responses) and Anthropic APIs**. Ask for
  any model by name and Ghost State starts it on the right engine, switching models when needed.
- Point **Claude Code**, Codex, Xcode, Zed, VS Code, Continue, Cline, Aider, Goose, Open WebUI, Jan,
  Raycast or your own scripts at it: the Connect screen walks you through each (pick a tool, pick a
  model, paste, and it turns green when the first request arrives). OpenCode is one click: Ghost State
  adds itself to OpenCode's settings with every model, and keeps the list current.
- **Apple's on-device model:** on macOS 26+ with Apple Intelligence on, the model built into macOS is
  listed like any other (nothing to download) and answers through the same address. It holds a few
  thousand tokens at once and doesn't call tools, so it suits quick jobs rather than coding agents.
- **App recipes:** research models that come with their own web app run as engines too. Ghost State
  installs the app from its source, downloads the checkpoint, starts it on a free port and opens it.
  Apple's FLiTo (one photo to a 3D object) is built in; add more as JSON files in `~/.ghoststate/recipes/`.
- **Before a model starts,** a preview shows what it will do: memory used and left (or what macOS must
  compress), what stops first, its speed (measured, or estimated from your other models), and load time.
- **What's using memory:** every app's memory, grouped by kind (browsers, office, communication…). When a
  model won't fit, or memory runs short while one runs, Ghost State suggests apps you aren't using to quit,
  with how much that frees. Quitting is the polite kind: apps can still ask to save.
- **Claude Code, one session at a time:** `ghoststate claude MODEL` (or the snippet on Connect) starts
  one session on a local model; your shell and other Claude Code sessions keep using your account.
- **Another port, or other devices:** change the router's port, or share it on your network; other
  devices must send a key that Ghost State makes for you. Off by default. Tool calls and streaming are translated both ways.
- **Tokens generated**: every request through the router is recorded (model, tool, tokens, speed),
  charted by hour or day and filterable by model and tool. Connect shows which tools are connected.
- A **chat** window with saved conversations, and a **side-by-side compare** for trying models on
  your own prompts, with coding tests; every comparison is saved to reopen later.
- **Coding tests**: eight small Python tasks to compare models by whether their code works. The
  model's code runs in a sandbox with no network and no writes outside a scratch folder.

**Speed, measured properly**
- Benchmarks report generation speed, time to first token and prompt speed separately.
- Live tokens per second while a model works.

**A real Mac app**
- Dock window and menu bar panel; a background helper keeps models running when the window closes.
- Notifications when long operations finish, open at login, and a local API for scripts.
- Activity is kept for 30 days, grouped by day, with filters.
- Light and dark appearance, following the Mac or set in Settings.
- `ghoststate://` links: `ghoststate://discover?repo=OWNER/NAME` opens a model's card,
  `ghoststate://start?model=NAME` asks to start a model (Ghost State always confirms).
- Move to Trash with checks: never a running model, never outside the folders Ghost State scans.

<div align="center">
<img src="docs/assets/models.png" alt="Models library with kinds, sizes and engines" width="880">
</div>

<div align="center">
<img src="docs/assets/activity.png" alt="Tokens generated through the router, by model and tool, and the Activity list" width="880">
</div>

<div align="center">
<img src="docs/assets/connect.png" alt="Connect screen with settings for Claude Code" width="880">
</div>

## Engines

| Engine | Runs | How Ghost State uses it |
|---|---|---|
| [llama.cpp](https://github.com/ggml-org/llama.cpp) | GGUF language models | Starts `llama-server`; adds engram, vision and draft files; live speed from its metrics |
| [MLX](https://github.com/ml-explore/mlx-lm) | MLX model folders | Starts `mlx_lm.server` |
| [Splash](https://github.com/incoai/splash) | GGUF and MLX, with DFlash2 drafts | Starts `splash serve` with memory and context limits |
| [Ollama](https://ollama.com) | Models in Ollama's library | Uses your running server or starts one; loads and unloads models |
| [LM Studio](https://lmstudio.ai) | Models in LM Studio's folder | Through its `lms` tool and local server |
| [ComfyUI](https://www.comfy.org) | Image models | Starts ComfyUI with your model folders and opens it |
| [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) | Image models: FLUX.2 klein 4B (also changes pictures) and Z-Image Turbo | Starts `sd-server` with the model, its text encoder and its decoder, reached at `/v1/images` through the router; installed from its GitHub release |
| [mflux](https://github.com/mflux-community/mflux) | Image models in MLX format: Ideogram 4.6 and Qwen-Image 2.1 Turbo (both limited to some uses by their licences), FLUX.2 klein, Z-Image Turbo | Runs it behind a small server of its own, with a private key and no internet access, so a model stays loaded between pictures |
| [PrismML llama.cpp](https://github.com/PrismML-Eng/llama.cpp) | Bonsai and Ternary Bonsai GGUF models (PTQ1_0, PQ2_0) that stock llama.cpp can't read | Starts its `llama-server` like llama.cpp; installed from PrismML's GitHub release |
| Loyal llama.cpp | [Loyal 6GB](https://huggingface.co/LoyalAI/loyal-6gb) and copies of it, whose rotated weights stock llama.cpp can't read | llama.cpp with Loyal AI's small change, started the same way. Not published as a download yet: `scripts/build-loyal-llamacpp.sh --install` builds it |
| Loyal Puli llama.cpp | Loyal's small Puli files (TQ1_G), such as [Loyal Puli 1.5](https://huggingface.co/LoyalAI/Loyal-Puli-1.5-30B-GGUF) | The llama.cpp version Loyal's own change was made for, with that change. Also built here: `scripts/build-loyal-llamacpp.sh puli --install` |
| [Muse Inference](https://github.com/meta-models/muse-inference) | Meta's Muse models as ExecuTorch exports (`.pte`) | Starts `muse-inference`, with the export's own draft model when it has one |
| [oMLX](https://github.com/jundot/omlx) | MLX models, remembering long prompts on the SSD so coding tools don't wait for them again | Runs `omlx serve` with its own settings folder, apart from an oMLX you run yourself; keeps at most 20 GB of saved prompts in `~/Library/Application Support/GhostState/omlx/cache` |
| [Rapid-MLX](https://github.com/raullenchai/Rapid-MLX) | Many kinds of MLX model, when you choose it; MLX and Splash are picked first | Runs `rapid-mlx serve` with a private key, its usage reports off, and no downloads or saved prompts of its own |
| [MLX Vision](https://github.com/Blaizzy/mlx-vlm) (mlx-vlm) | MLX models that read images or sound as well as text | Starts `mlx_vlm.server` with a private key, so only Ghost State's router can use it |
| llama.cpp Embeddings | Embedding models in GGUF format (Qwen3-Embedding, nomic-embed…), beside the chat model, for tools that search documents or code | Same as llama.cpp |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp) | Whisper speech-to-text models as single files, with subtitles (SRT, VTT) and translation into English | Starts `whisper-server` at a secret path, since on its own any website could call it; reached at `/v1/audio` beside the language model |
| [MLX Audio](https://github.com/Blaizzy/mlx-audio) | Speech models in MLX format: read aloud (Kokoro, Qwen3-TTS…) and transcription (Whisper, Parakeet…) | Starts `mlx_audio.server` once for every audio model, reached at `/v1/audio` beside the language model |
| [Magnitude](https://github.com/magnitudedev/magnitude) | GGUF models larger than free memory, read from the SSD as it runs | Uses your running Magnitude or starts its server; installed with its own script, which Ghost State shows you but never runs |
| Apple on-device | The model built into macOS 26+ (Apple Intelligence on) | Nothing to download; answers through the same router address |
| App recipes | Research models that ship their own web app (Apple's FLiTo is built in) | Installs the app from its source, downloads the checkpoint, starts and opens it |

Missing an engine? Ghost State shows how to get it and, for Homebrew and `uv` packages, installs it
for you — only after you confirm. llama.cpp needs neither: without Homebrew, Ghost State gets the build its makers publish on GitHub. Nothing is ever installed silently.

## Command line

The app and the `ghoststate` command drive the same background helper, so they always agree.
To put the command on your PATH, choose **Ghost State › Install Command Line Tool…** (or Settings ›
Command line): it links `/usr/local/bin/ghoststate` to the copy inside the app, after asking. Without
it, run the command by its full path: `"/Applications/Ghost State.app/Contents/MacOS/ghoststate"`.

```bash
ghoststate status                         # memory, engines, last activity
ghoststate search qwen3 coder             # GGUF models on Hugging Face
ghoststate files unsloth/Qwen3-0.6B-GGUF  # download choices, and whether each fits
ghoststate download unsloth/Qwen3-0.6B-GGUF Qwen3-0.6B-Q8_0
ghoststate connect zed                    # settings for an app (claudecode, xcode, zed, aider, ...)
ghoststate claude Qwen3-0.6B              # one Claude Code session on a local model
ghoststate chat Qwen3.6 "Explain this regex: ^a+$"
ghoststate transcribe interview.m4a --srt    # speech to text, or subtitles
ghoststate models                         # every model, grouped by kind, and which engines run it
ghoststate fit Qwen3.6 --context 32768    # will it fit in memory right now?
ghoststate start Qwen3.6 --engine llamacpp
ghoststate bench llamacpp                 # generation speed, first token, prompt speed
ghoststate history --hours 24             # memory, swap and speed over time
ghoststate usage --hours 168              # tokens generated through the router, by model and tool
ghoststate test Qwen3.6                   # coding tests, the model's code checked in a sandbox
ghoststate idle 30                        # stop models after 30 minutes without requests
ghoststate join MODEL                     # one-file copy for engines that need it
ghoststate trash MODEL                    # move a model to the Trash (asks for its name)
ghoststate engines                        # what is installed, and how to install the rest
```

Run `ghoststate help` for everything.

## Build from source

Requires macOS 14 or later on Apple Silicon and Xcode 16 or later.

```bash
git clone https://github.com/SaturdaysinthePark/ghost-state.git
cd ghost-state
scripts/build-app.sh            # builds dist/Ghost State.app with the helper and CLI inside
open "dist/Ghost State.app"
```

For development:

```bash
swift build                     # everything
swift run GhostCoreChecks       # the checks (fake engines, no real models needed)
swift run ghoststate status     # the CLI, starting the helper if needed
```

## How it works

```
Ghost State.app (SwiftUI)        ghoststate (CLI)        Claude Code · OpenCode · scripts
        \                           /                              |
         \__ local API (127.0.0.1, token) __/          model router (127.0.0.1:47821)
                       |
              ghoststated (background helper)
                       |
                 GhostCore (Swift library)
  model registry · metadata readers · engine adapters · supervisor · jobs · history
                       |
  llama-server · mlx_lm.server · splash · ollama · lms · ComfyUI · muse-inference
  mlx_audio.server · Apple on-device · app recipes
```

- **The helper owns the engines.** Quitting the app never kills a running model, and a restarted
  helper re-adopts the engines it started. It never touches processes it did not start.
- **Engines run in their own process groups**, so stopping one also stops its helper processes.
- **Failures are explained** with the engine's exit code and last log lines; hung starts time out and are cleaned up.

## Privacy and security

**Your prompts, answers and models never leave your Mac.** Ghost State sends no telemetry, has no
account and never uploads anything. It does contact the internet in these cases, and only these:

| When | Where | What is sent |
|---|---|---|
| Once a day, on launch | `api.github.com` | A request for Ghost State's latest release |
| Every 6 hours, or when you refresh Engines | `formulae.brew.sh`, `pypi.org`, `raw.githubusercontent.com`, `api.github.com`, `git ls-remote` | Requests for each installed engine's latest version |
| When you use Discover or download | `huggingface.co` | Your searches and the repositories you open; your Hugging Face username, to read your public likes, if you have signed in or typed it; your Hugging Face token if you have signed in with `hf auth login` or set `HF_TOKEN` (for gated models) |
| When you install or update an engine (after you confirm) | Homebrew, `uv` (PyPI) or GitHub | What that tool downloads |

Both update checks can be turned off in **Settings › Updates**; then nothing is checked until you ask.

**Files.** Ghost State keeps its own files in `~/.ghoststate` and
`~/Library/Application Support/GhostState`. It writes elsewhere only when you ask:
- **Add to OpenCode** adds Ghost State to `~/.config/opencode/opencode.json`, after copying the file
  to `opencode.json.ghoststate-backup`, and keeps its model list current until you remove it.
- **Install Command Line Tool** links `/usr/local/bin/ghoststate` to the copy inside the app (macOS asks
  for your password).
- Installing an engine runs Homebrew or `uv`, which write where they always do. Engines that come as a GitHub release
  (llama.cpp without Homebrew, among others) are unpacked into `~/.ghoststate/engines`.
- Deleting a model always means moving it to the Trash, after checks.

**Network access.**
- The helper's API listens on `127.0.0.1` only, needs a random 256-bit token stored owner-only, and
  rejects requests not addressed to localhost.
- The model router listens on `127.0.0.1` and refuses browser requests, so a web page cannot start or
  use your models. **Share with other devices** (Connect, off by default) opens it to your network;
  every request from another device must then carry a key Ghost State makes for you.

## Releases

Tagging a version builds the DMG and creates a draft release; see [docs/RELEASING.md](docs/RELEASING.md),
including how to sign and notarize it. The app checks GitHub Releases for new versions and links to
them; it never installs updates by itself.

## Uninstall

1. In the menu bar, choose **Quit › Stop models and quit**.
2. If you added Ghost State to OpenCode, remove it first in Connect (your original settings are in
   `~/.config/opencode/opencode.json.ghoststate-backup`). If you installed the command, remove the link:
   `sudo rm /usr/local/bin/ghoststate`.
3. Delete `Ghost State.app`, and if it is still running, stop the helper: `pkill -x ghoststated`.
4. Remove its settings and history: `~/Library/Application Support/GhostState`.
5. `~/.ghoststate` holds models you downloaded with Ghost State (`models/`), installed app recipes
   (`apps/`, `recipes/`) and a PrismML engine (`engines/`). Delete what you no longer want; models in
   other apps' folders are never touched.

## More

- [Troubleshooting](docs/TROUBLESHOOTING.md): what to do when a model won't start or a tool gets errors.
- [The helper's API](docs/API.md), for scripts, and [app recipes](docs/RECIPES.md), to add your own.
- [Changelog](CHANGELOG.md) and [security policy](SECURITY.md).

## Contributing

Ideas, bug reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) and the
[roadmap](docs/ROADMAP.md).

## License

[Apache License 2.0](LICENSE). Ghost State is not affiliated with the engines it manages; their
names belong to their owners.
