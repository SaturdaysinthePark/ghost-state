# Troubleshooting

Start with `ghoststate doctor` (or **Help › Copy Diagnostics** in the app): it checks the helper, engines,
router, models, memory, disk and settings, and says what to do about each problem. The report has no
model names, prompts or keys, so it can go straight into an issue.

When something goes wrong, `ghoststate status` and `ghoststate engines` show what the helper sees, and
each engine's output is in **Engines** (or `ghoststate logs ENGINE`). The files are in
`~/Library/Application Support/GhostState/logs/`: `engine-<id>.log` per engine, and `helper.log`.

## A model won't start

- **"exited during startup"**: the engine refused the model. The message quotes the engine's own error
  line. Common causes: the engine is too old for the model's architecture (update it from Engines), or
  the file is incomplete (download it again).
- **"Ghost State will try to start it again in …"**: after a start fails, the router waits before trying
  again (30 s, doubling up to 10 minutes) so a broken model is not restarted on every request. Starting
  it from Ghost State always tries at once.
- **It stopped unexpectedly**: Overview says why. "macOS ended it, most likely because memory ran out"
  means the model plus everything else was more than the Mac could hold: close apps, pick a smaller
  quantization, or lower the context.

## A tool gets errors from the router

- **HTTP 400 mentioning `reasoning_effort`**: the model's chat template accepts only some effort levels.
  Ghost State moves the request to the nearest one it accepts; if you still see it, set the tool's effort
  to a level the message lists.
- **HTTP 503**: the model could not be started; the error says why (see above).
- **Nothing arrives**: check the tool uses `http://127.0.0.1:47821/v1` (or the port in Connect), and that
  the model name matches one in `ghoststate models`. Connect's "Check it works" shows the last request
  from that tool and what happened to it.
- **From another device**: turn on Share with other devices in Connect, and send its network key as the API key.

## Memory looks wrong

- Free memory is what Activity Monitor leaves: installed memory minus apps, wired and compressed memory.
  File cache counts as free.
- A mixture-of-experts model may hold only part of its file in memory; Overview shows "model X of Y in memory".
- Figures for apps include memory macOS has compressed, so they add up to more than "in use".

## The `ghoststate` command

- **command not found**: choose Ghost State › Install Command Line Tool…, or run it by its full path,
  `"/Applications/Ghost State.app/Contents/MacOS/ghoststate"`.
- **"The Ghost State helper is not running"**: open Ghost State once; the command starts the helper next to
  it from then on.

## Downloads

- **Gated models** (Llama and others): accept the licence on the model's Hugging Face page, then sign in
  with `hf auth login` or set `HF_TOKEN`.
- **A download stopped**: it resumes from where it stopped; choose Try Again on the model's card.

## Engines

- **Update shows "up to date" but a newer version exists**: press the refresh button on the engine's row.
  Version checks run every 6 hours (or never, if turned off in Settings › Updates).
- **Port in use**: another program holds the engine's port. The error names it; quit it or start the
  model on another port (`ghoststate start MODEL --port N`).

## Still stuck

Open an [issue](https://github.com/SaturdaysinthePark/ghost-state/issues/new/choose) with the output of
`ghoststate version`, `ghoststate status` and `ghoststate engines`, and the last lines of the engine's log.
Check them for anything private (folder names, model names) first.
