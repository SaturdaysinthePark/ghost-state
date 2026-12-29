# Changelog

All notable changes to Ghost State. Versions follow [Semantic Versioning](https://semver.org).

## Unreleased

- **Updates**: a notification says when a new version of Ghost State is out, once for each version. Click it to see what's
  new or install it. Its switch is in Settings › Notifications.

## 0.3.5-beta.4

- **Preview and main releases**: **Include preview versions** in Settings › Updates offers versions that are still being
  tested. It is on for anyone who installed a preview, and off for everyone else.
- **Settings** has a sidebar: General, Memory, Model Folders, Notifications, Hugging Face, Updates and Command Line, each
  showing how it is set now. **GPU Memory Limit…** buttons elsewhere open straight on Memory.
- **Compare** says less and shows more: the result is a few words, and the charts and figures say the rest. With two
  different models, their answers come first and neither is marked as the winner for being faster.

## 0.3.5-beta.3

- **Updates**: Ghost State looks for a new version every day while it is open, not only when it starts, and keeps offering
  one until it is installed. A check that fails is tried again within the hour.
- **Check for Updates…** is in the Ghost State menu, under About. It always says what it found.
- The app is signed and notarized by Apple, so macOS opens it without a trip to Privacy & Security.

## 0.3.5-beta.2 (for testers)

- **Add Engine**: use an engine Ghost State doesn't include. On the Engines page, choose its program, say how it is started and which models it reads, and press Test: Ghost State starts it, asks one question, measures it and stops it, and says in plain words what went wrong if it fails. Once added it starts, stops and is measured like the others. A program in Downloads is copied to Ghost State's engines folder, so the download can be deleted.
- **Add an engine from a GitHub link**: paste it, and Ghost State finds the download for Apple Silicon, checks it against GitHub's checksum, and suggests the start options and the models it reads from the program and its instructions, without running it.
- **Add a server that's already running**: give its address and press Check, and Ghost State reads its models. It then works in Chat, Compare, Connect and Benchmark, and connects by itself whenever the server answers. You start and stop it, so there is no Stop button or memory figure. Servers on this Mac only, without a key.
- **Compare** shows the memory each side used, where it said 0 MB, and says when an answer was cut off instead of calling it faster. Thinking sent inside `<think>` tags is folded away in Chat and Compare.
- **Compare**: the right side can be **Same model as the left**, and follows it. Each model says whether it is GGUF or MLX.
- **Compare**: send any number of requests at once, up to 64, to see how each engine copes, stepping up to it if you like. The lower half of the screen charts speed and shows waits, memory and failures while each side runs. An engine of your own can be told the number with `{requests}` in its start options. Compare warns when an engine will keep requests waiting, can fix its start options, and says so on the results.
- **Compare** has a new look. The result comes first, in a sentence that says who won, by how much and what the other does better, with four large figures under it. Before a run it says what you'll find out and lets you start from one question, several at once or coding tests. **Download** saves a result as a picture, ready to post.
- **Compare** keeps every run instead of replacing the last one, and the list of them can be searched, sorted, and filtered by type, model and engine. Each row says who won and by how much.
- **Compare**: look inside a run. **Every request** shows when each one waited and when it was answered; click one to read its answer and what it was sent. Click a coding test to read the code each model wrote and why it failed.
- **Overview**: the memory chart marks stretches when nothing was recorded, because Ghost State was closed or the Mac was asleep, instead of leaving them blank.

## 0.3.5-beta.1 (for testers)

- **OpenCode**'s model list gets a new model as soon as its download finishes; it waited for a rescan.
- A tool's request starts a model without its picture part when the engine can't read that part yet, rather than failing.
- **Activity** shows the last 15 minutes, 1 hour or 6 hours too, or any start and end you pick; drag across the chart to zoom in.
- The title bar always has **Start a Model**. What is running is in the sidebar's card only.
- **Overview**: the model cards say "Fits" or "Stops 1 model", where a long name was cut off.
- **Activity**: models used around the same time no longer share a colour.
- **Models** names who published each model Ghost State downloaded, where it said "Folder", and the selected row is readable throughout.
- **Discover**: a model opens on one list of its versions, the best for this Mac first and already chosen, each with its
  quality, download and whether it fits in memory. The download button says which version it gets.
- **Loyal 6GB** runs, on a build of llama.cpp with Loyal AI's change (`scripts/build-loyal-llamacpp.sh`),
  and Loyal's small Puli files on a second one (`scripts/build-loyal-llamacpp.sh puli`).
- **Discover** shows real download sizes, read from Hugging Face, lists only engines that can load the model,
  and says why a small version won't run when the bigger ones do.
- **New app icon**: a ghost with a solid head that breaks into dots at the hem, in violet and dark.

## 0.3.0-beta.1 (sent to testers)

- **Transcribe** no longer pushes the window's contents, the sidebar included, out of place before a speech model is downloaded.
- **Updates**: a later beta counts as newer than an earlier one.
- **Overview**: memory over time replaces the flow chart. It moves as your Mac's memory does, marks where models
  started and stopped, and shows where a model would land before you start it. Models to start are tiles.
- **The sidebar** is redrawn: each screen has its colour and says what is happening there (memory free, engine updates,
  tokens today, the tools using your models). It stays where it is, and ends with the running model, its speed and Stop.
- With a model loaded, Overview uses about a fifth of the processor time it did.
- **Discover** has Family and Published columns, and every column sorts. The Sort menu now decides the order (it was
  overruled by downloads), headings for dates, downloads and likes ask Hugging Face too, "Most downloaded" means it, and Load More goes past the first hundred.
- **Discover** can list the models you've liked on Hugging Face (sign in, or give your username), with the date you liked each.
  Liked models carry a heart in every list. A model published for GPU servers now shows copies of it that run on your Mac.
- Fixed: Discover worked out what some models are from their tags alone, and could offer ones made for other tools.
- **Engines** lists what is running first, then updates, with Update All. Each engine shows the speed of every answer in the
  last week and how fast each of your models runs on it, with Start.
- **Activity** shows when each model was loaded, under the tokens it wrote, and joins a start and what ended it into one line: how
  long the model ran, what it answered, and why it stopped.
- **The first run** checks your Mac (memory, models, engines, Homebrew) and offers the one step that makes sense: start a model you have, install
  the engine it needs, or download one that fits. It shows each step, then opens Chat, which has three things to try.
- **llama.cpp** installs without Homebrew too: Ghost State gets the build its makers publish (17 MB).
- Fixed: on a new Mac, the app could be locked out of its own helper when the command line started one at the same moment.
- **Connect** lists your tools: which are connected, the model each last used, and its last seven days. Setup for the one you click is
  underneath, with the steps beside the code.
- **Models** has two new columns that sort: how fast each model has been, on its fastest engine, and when you last used it.
- Stopping an engine that isn't running no longer leaves a failure in Activity.

**Pictures**
- A new Images screen: describe a picture, or start from one of yours, and watch it being drawn. Pictures
  are kept on your Mac with their words, settings and seed.
- The sidebar has a **Playground** section for Chat, Images, Transcribe and Compare. Connect is now under System.
- A new engine, stable-diffusion.cpp, makes pictures on your Mac with FLUX.2 klein 4B (which also changes
  pictures you give it) and Z-Image Turbo. Installed from its GitHub release, checked against its checksum.
- A second engine, mflux, runs image models in Apple's MLX format: Ideogram 4.6 and Qwen-Image 2.1 Turbo, and
  mflux versions of the two above. Each model's licence is shown where some uses aren't allowed.
- The model router answers OpenAI's images API: `/v1/images/generations` and `/v1/images/edits`, with early
  views while it draws when a tool asks for them. Hanging up stops the drawing.

**Speech to text**
- A new Transcribe screen in Playground: drop in a recording or a video, or press Record and talk. Read it a sentence
  at a time, click a line to hear it, then copy the text or save it as text or subtitles (SRT or VTT). Recordings
  are kept on your Mac with their words, and are saved before anything else is done with them.
- Hanging up on `/v1/audio/transcriptions` stops the transcribing.
- whisper.cpp runs Whisper models as single files, downloaded in Discover (search "whisper"). It writes text or
  subtitles, tells which language it hears, and translates into English at `/v1/audio/translations` (not with the turbo models, which only transcribe).
- M4A recordings (iPhone, Voice Memos) work: macOS converts them.
- `ghoststate transcribe FILE`, with `--srt`, `--vtt` or `--english`.

**Engines**
- Splash is the default for the MLX models it runs, such as Qwen 4 35B, which plain MLX ran out of memory on. Ghost State asks
  Splash itself which those are, so it no longer offers it for sizes Splash refuses.
- Qwen 4's memory estimate counts its big lookup table only on engines that keep it in memory.
- Splash starts MLX models that come without their picture settings (text-only versions), which it refused before.
- oMLX can draft with the part some MLX models carry for it (Models › Draft): the same answers, often faster. A model
  whose settings leave out how that part is stored still loads.
- Rapid-MLX runs MLX models, when you choose it. Its usage reports are always off, and Qwen 4's big table stays on the SSD on Macs without room for it.

**Discover**
- Image models are marked "Makes pictures" and shown with the engines that really run them. One that comes in
  separate files brings the others it needs; one nothing here runs says so, and lists versions that do run.

**Memory**
- The GPU memory limit, the most macOS lets models hold, is shown on Overview and counted in every "fits".
  Settings can change it until the next restart (macOS asks for your password).

**Menu bar**
- The app icon's ghost, in colour: violet while nothing runs, whole and turning mint while a model does.

**Faster**
- A model file's details are read again only when the file changes, so a request no longer waits about a
  second for the model list.

## Unreleased (0.2)

**Several models at once**
- A model you start stays beside the ones running when they fit together; Overview shows a card for each,
  and says what starting another would stop. Mark one **Keep loaded** so it is never stopped to make room.
- llama.cpp, MLX and MLX Vision can each run several models.

**Settings per model**
- Temperature, Top P, Top K, the longest answer, requests at once and when it stops for being idle, in the
  model's panel. They fill in what a tool doesn't send itself.

**Chat**
- Pictures: add, drop or paste them, for models that can see. They are made smaller and lose their
  metadata (such as where a photo was taken) before they are sent, and are kept in the chat's own file.

**Engines**
- oMLX: MLX models with prompts remembered on the SSD, so long coding sessions don't reread them.
- MLX Vision (mlx-vlm): MLX models that read images or sound.

**Discover**
- Sign in to Hugging Face from Ghost State (Settings, or a gated model's card), and see whether you have
  access to a gated model before downloading it.

**Updates**
- Settings › Updates installs a new version and reopens Ghost State (signed releases only); models keep running.

## 0.1.0 (not released yet)

Getting ready for the first release, after a full review of the app.

**Security**
- Websites open in a browser can no longer call a running llama.cpp or MLX engine; by default both accept
  requests from any site.
- The router refuses form and plain-text posts from sandboxed web pages, and checks the network key before
  reading a request's body.

**Discover**
- Download choices are grouped by folder, so a quantization kept in two folders is two choices and
  its size is no longer added together. Files that are not quantizations (multi-token prediction
  helpers, small steering files) are not offered.
- "Fits my Mac" and each model's card give the same answer: green when it fits in the memory free
  now, amber when it fits once other apps are closed, red only when the Mac can't hold it.
- The opening lists show one row per model (with how many other copies there are) and leave out
  repositories with almost no downloads.
- A failed download says why on its card, with Try Again.

**Memory**
- Free memory matches Activity Monitor; a running model is counted once, including models split into
  several files and mixture-of-experts models that hold only part of their weights.
- Sizes use one formatter everywhere: memory as macOS counts it, files as Finder does.
- What's using memory names the biggest background processes (including system agents) and shows
  macOS's own memory.

**Starting and running models**
- The command line starts a model on the same engine and context as the app, and asks before starting
  one that doesn't fit.
- A start can be cancelled, from Overview or the menu bar.
- A crash is explained (out of memory, crash or quit), kept in Activity and notified; the router waits
  before starting a model that keeps failing.
- Restarting the helper no longer loses a starting model, the download queue, or answers being streamed.
- `ghoststate doctor`, and Help › Copy Diagnostics, check the setup and say what is wrong and how to fix it.
- After an engine crashes, the next request starts it again instead of failing until the helper notices.
- A damaged settings file no longer resets every setting: each field is read on its own, and a file that
  can't be read at all is kept as `config.damaged.json`. The router's default model is remembered.
- An engine that isn't installed is never offered, and files Ghost State can't identify are not offered
  to any engine.

**Tools and the router**
- Embeddings: `/v1/embeddings` starts a GGUF embedding model beside the chat model, so tools that search
  documents don't make it reload.
- A reasoning effort a model's template refuses is moved to the nearest one it accepts, and an engine's
  refusal reaches the tool with its reason.
- Connect: Codex shows as connected, "Check it works" judges only new requests and says why one failed,
  and snippets that belong inside an existing settings file say so.
- Chat keeps each answer with its own conversation, and answers are no longer cut off at 2,048 tokens.

**Engines and the command line**
- Install the `ghoststate` command from the app (Ghost State › Install Command Line Tool…); it finds its
  helper from any folder.
- A newer copy of Ghost State replaces an older helper; running models carry on.
- Engine updates from Homebrew taps (Splash) are found without `brew update`.
- Settings › Updates can turn off automatic update checks.

## 0.1.0 — not yet released

The first public version: the work in the [roadmap](docs/ROADMAP.md) phases 0–7 and waves 1–10.
