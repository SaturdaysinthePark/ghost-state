# App recipes

Some research models come with their own web app instead of a standard server. An **app recipe** tells
Ghost State how to install such an app from its source, download its checkpoint, start it and open it.
Apple's FLiTo is built in. Add your own as JSON files in `~/.ghoststate/recipes/`; a file with the same
`id` as a built-in recipe replaces it.

A recipe runs the commands it lists, so treat a recipe file like code: only add ones you trust.

## Fields

| Field | What |
|---|---|
| `id` | Letters, digits and `-`. The engine's id becomes `app-<id>`. |
| `name` | Shown in Engines and Models. |
| `summary` | One line: what it does. |
| `kind` | What its checkpoints are: `text`, `image`, `speech`, `voice`, `embedding`, `threeD`, `component`. |
| `source` | `{"git": URL, "ref": branch or tag or null, "submodules": true or false}`. Cloned into `~/.ghoststate/apps/<id>`. |
| `setup` | Commands run in order in the code's folder, once after cloning. Each is an array of words. |
| `start` | The command that starts the web app. It must listen on `127.0.0.1:{port}`. |
| `healthPath` | A path that answers 200 once the app is ready, such as `/`. |
| `startupTimeout` | Seconds to wait for it (a first start may download more). |
| `tools` | Programs the commands use: name → places to look, first found wins. A bare name is looked up on PATH. |
| `license` | `{"name", "url", "restricted"}`. With `restricted: true` Ghost State says so before installing. |
| `huggingFace` | The repository with the checkpoints, `OWNER/NAME`. Downloaded into `~/.ghoststate/models/OWNER/NAME`. |
| `checkpoints` | `[{"file", "title", "recommended"}]`: which files in that repository can be run. |
| `platforms` | Optional: `["macos-arm64"]` to run only on Apple silicon. |
| `homepage` | Optional link. |

In `setup` and `start`, these placeholders are filled in: `{port}`, `{checkpoint}` (the chosen
checkpoint's path), `{dir}` (the code's folder) and `{tool:NAME}` (the path of a program from `tools`).

## Example

FLiTo, as built in:

```json
{
  "id": "flito",
  "name": "FLiTo",
  "summary": "Turns one photo into a 3D object (Apple research)",
  "kind": "threeD",
  "source": { "git": "https://github.com/apple-aiml-research/ml-flito.git", "ref": null, "submodules": true },
  "setup": [["env", "PIXI_ENV=infer", "bash", "env/setup_mac.sh"]],
  "start": ["{tool:pixi}", "run", "-e", "infer", "python", "demos/flito/fastapi_flito_demo.py",
            "--port", "{port}", "--checkpoint_url", "{checkpoint}"],
  "healthPath": "/",
  "startupTimeout": 1200,
  "tools": { "pixi": ["~/.pixi/bin/pixi", "pixi"] },
  "license": { "name": "Apple Machine Learning Research Model licence (research use only)",
               "url": "https://huggingface.co/apple/FLiTo/blob/main/LICENSE", "restricted": true },
  "huggingFace": "apple/FLiTo",
  "checkpoints": [
    { "file": "flito_1step.ckpt", "title": "1-step: fastest", "recommended": true },
    { "file": "flito_4step_dmdinit.ckpt", "title": "4-step, DMD start: more detail", "recommended": null }
  ],
  "platforms": ["macos-arm64"],
  "homepage": "https://apple-aiml-research.github.io/ml-flito/"
}
```
