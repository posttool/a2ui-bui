# A2UI × BUI

[BUI](https://github.com/ppmpreetham/BUI) (Blender's user interface as a library) as an **A2UI v1.0 renderer**: A2UI
messages from an agent are processed by the official A2UI framework ([`a2ui-core`](https://pypi.org/project/a2ui-core/))
and drawn natively by BUI's real widget engine, the C port of Blender's `interface_widgets.cc`. A custom catalog (48
components) describes BUI's component library to agents, a web gallery of 22 showcases covers all of them, and any UI
can be turned into a standalone, persistent app with a sandboxed Python backend.

![Create: a live Gemini generation rendered by BUI](docs/screenshots/app-create-done.png)

## How it works

```
 agent (Gemini, Claude, GPT ... via server.py + LiteLLM; showcases; starters)
   │  A2UI v1.0 JSON Lines: createSurface · updateDataModel · updateComponents
   ▼
 a2ui-core  MessageProcessor → SurfaceModel + DataModel → NodeResolver → ComponentNode tree
   │        (validation, bindings, templates, functions, actions: the official framework)
   ▼
 a2ui_bui   one adapter per catalog component: ComponentNode ⇄ bui.components widget
   │        two-way values write the data model; widget events fire A2UI actions
   ▼
 BUI        Blender's widget drawing, input rules (drag to scrub, Ctrl snap, typed math, undo, menu search)
   ├── native window   a2ui-bui --showcase shader-nodes            (X11 / Win32 / Cocoa, CPU or GPU)
   └── headless stream server.py /ws/surface → viewport.js canvas    (damaged tiles as PNG, input back)
```

BUI draws into native windows or a headless raster. The web demo runs BUI on the server and streams the pixels:
`viewport.js` paints damaged regions onto a `<canvas>` and sends pointer and keyboard input back, so every Blender
interaction behaves exactly as in BUI. Actions go back to the page (and, in standalone apps, to the sandboxed Python
backend or ADK agent) as A2UI v1.0 client-to-server `action` messages.

## Run

```
python3 -m venv venv && venv/bin/pip install -e "renderer/[server]"   # Python 3.11-3.14; a2ui-core, blenderui>=0.6, a2ui_bui, litellm, google-adk
venv/bin/python server.py --port 8230                           # web demo: http://<host>:8230/
venv/bin/a2ui-bui --showcase shader-nodes                       # the same surface in a native BUI window
venv/bin/a2ui-bui --app project-tracker                         # native window + sandboxed Python backend
venv/bin/a2ui-bui --export project-tracker --out ./exported-app # self-contained bundle + Dockerfile
venv/bin/a2ui-bui --showcase all --screenshot /tmp/shots/       # headless PNGs of every showcase
venv/bin/a2ui-bui --connect http://localhost:8230 --prompt "a shader editor for weathered copper"
```

### Pure Lua (no Python)

To run standalone A2UI × BUI apps natively in Lua with **no Python installation**, use the pure-Lua host in [examples/lua_host/](examples/lua_host/README.md). It includes a pure-Lua A2UI v1.0 processor (`a2ui_core.lua`), adapters for all **48 catalog components** (`renderer.lua`, including `NodeEditor`/`Node`, `CurveMapping`, `Histogram`, `ColorRamp`, `TreeView`, `ListView`, `FileBrowser`, and collapsible `Panel`s), in-process Lua backends (`examples/backends/lua/*.lua`), and native WAV audio playback (`afplay` on macOS, `paplay`/`aplay` on Linux).

![Modular synth patch rendered by the pure-Lua host](docs/screenshots/lua-synth-patch.png)

```bash
# 1. Install BUI's Lua bindings and a JSON library via LuaRocks (Lua 5.4)
luarocks install blenderui
luarocks install lua-cjson   # or: luarocks install dkjson

# 2. Launch the Modular Synth Patch (full node graph + pure-Lua DSP & WAV audio):
bui-lua examples/lua_host/host.lua \
  showcases/synth-patch.json \
  examples/backends/lua/synth_patch.lua

# 3. Launch the Task Tracker demo app (also works with stock `lua`):
lua examples/lua_host/host.lua

# 4. Preview any showcase JSON or render headlessly without a display server:
bui-lua examples/lua_host/host.lua showcases/shader-nodes.json
bui-lua examples/lua_host/host.lua showcases/synth-patch.json examples/backends/lua/synth_patch.lua --size 1080x780 --screenshot /tmp/lua-synth.ppm
```

See [examples/lua_host/README.md](examples/lua_host/README.md) for the full 48-component coverage table and architecture, and [examples/backends/README.md](examples/backends/README.md) for side-by-side Python and Lua backend examples (`task_tracker`, `render_queue`, and `synth_patch`).

### Models

Generation is model-agnostic through [LiteLLM](https://github.com/BerriAI/litellm). `models.json` lists the models in
the Create tab's picker (LiteLLM ids such as `gemini/gemini-3.8-flash`, `anthropic/claude-sonnet-5-5`, `openai/gpt-5.5`,
plus optional per-model `params` like `reasoning_effort`), in fallback order: if the chosen model is rate-limited,
overloaded or unknown before it outputs anything, the next model whose provider has a key is tried. Override the list
with `~/.config/a2ui_bui/models.json` or `$A2UI_BUI_MODELS`; any provider LiteLLM supports works once its key is set.

| Provider | Key |
|---|---|
| Gemini | `$GEMINI_API_KEY` (or `$GOOGLE_API_KEY`) or `~/.config/a2ui_bui/gemini_api_key` |
| Claude | `$ANTHROPIC_API_KEY` or `~/.config/a2ui_bui/anthropic_api_key` |
| GPT | `$OPENAI_API_KEY` or `~/.config/a2ui_bui/openai_api_key` |

Models without a key are shown disabled. Without any key the gallery, built-in apps, and cached starter examples still work.

**Requirements:** `renderer/` requires `blenderui>=0.6` (PyPI `0.6.0` includes our upstream additions from
[ppmpreetham/BUI#41](https://github.com/ppmpreetham/BUI/pull/41): `TextArea`, `FileBrowser`, `Image`, container child
editing `insert/remove/replace/clear`, and `NodeEditor` height). `blenderui` ships wheels for CPython 3.11–3.14 (macOS
arm64/x86_64, Linux x86_64, Windows). macOS's built-in `python3` (3.9) is too old; use `uv venv --python 3.13 venv` or
Homebrew's `python@3.13`.

### Create (realtime generation)

Describe a tool ("make me a shader editor") and the chosen model writes A2UI v1.0 JSON Lines against the BUI catalog.
`server.py` streams each complete line to the browser over SSE; the browser forwards it to its BUI session, where it
renders immediately. The system prompt (`prompt/system_prompt.md` + generated catalog reference, Blender icon names,
asset list and 3 showcase examples; view it at `/api/system_prompt`) asks for createSurface → data model → components
top-down in chunks. The output is checked with `bui/validate.js` plus renderer errors, and one automatic repair round
runs if needed. *Refine current UI* sends the current messages + live data model for follow-up edits.

12 starter examples (`starters/index.json`) open instantly from results pre-generated by the same pipeline
(`python3 tools/bake_starters.py`); *Regenerate live* reruns them.

The web UI has five top-level tabs:
- **Create:** live prompt-to-UI generation, starter examples, *Refine current UI*, and *Build app*.
- **Apps:** browse, create, launch, and inspect standalone apps with sandboxed Python backends.
- **Showcases:** 22 live surfaces covering all 48 components, with a *Stream* button that replays the message stream and an inspector (**Actions**, **Data model**, **Payload**, **Backend**).
- **Coverage:** use counts for each of the 48 components and the showcases that use it.
- **Catalog:** the props of every component.

### Standalone apps & agentic backends

Every UI can become a complete, persistent application — see [docs/standalone-apps.md](docs/standalone-apps.md) for the
full architecture, SDK reference, sandbox details, and export format:

- **Build app** (from **Create** or directly from a prompt in **Apps**) saves the UI to `~/.local/share/a2ui_bui/apps/<id>/` and runs a [Google ADK](https://github.com/google/adk-python) builder agent (`google-adk` + `LiteLlm`) to write and test `backend/main.py` and `backend/test_main.py` using the `a2ui_app` SDK (`@app.on`, `@app.every`, `app.db` SQLite, `app.storage` including `write_png_rgb` + `storage://` images, `app.audio.play_wav`, `app.ui`, and host-mediated `app.agent.ask`).
- **Code first, agent as fallback:** UI actions run in milliseconds inside a sandboxed Python worker (`bwrap` on Linux, `sandbox-exec` on macOS; no network, no API keys, writes confined to `storage/`). Any unhandled or failing action falls back to the ADK agent, which answers immediately and writes/tests the missing handler before hot-reloading the worker.
- **Host anywhere:** open `/app/<id>` in the browser, run natively with `a2ui-bui --app <id>`, or export a standalone folder + `Dockerfile` with `a2ui-bui --export <id> --out <dir>`.
- **Built-in reference apps** seeded on startup: `project-tracker` (SQLite CRUD), `render-farm` (streaming jobs + periodic ticks), `synth-patch` (real-time WAV synthesis + Web Audio playback), and `3d-designer` (interactive 3D viewport with `wireframe`, `solid`, and `raytraced` modes).
- **Language bindings & Python-free Lua host:** see [examples/backends/](examples/backends/README.md) for side-by-side **Python** and **Lua** standalone app backend examples, and [examples/lua_host/](examples/lua_host/README.md) for a zero-Python native Lua host built on BUI's Lua bindings (`blenderui`).

## Screenshots

All surfaces below are drawn by BUI (`a2ui-bui --screenshot`).

### Showcases (Blender Dark)

**Shader editor:** `Area` + `NodeEditor` whose `Node` children come from a ChildList template over the data model.

![Shader node editor](docs/screenshots/shader-nodes.png)

**Workspace top bar:** `MenuBar` with nested menus, workspace `Tabs`, `PieMenu` on Q, and a viewport `Image`.

![Top bar](docs/screenshots/top-bar.png)

**Color grading:** `CurveMapping`, `ColorRamp`, RGB `Histogram`.

![Color grading](docs/screenshots/color-grading.png)

**Modular synth patch:** audio `NodeEditor`, `NumberSlider` knobs, spectrum bars.

![Synth patch](docs/screenshots/synth-patch.png)

**CI/CD pipeline:** a deploy DAG as nodes, `ListView` of commits, streamed `ProgressBar` updates.

![CI/CD pipeline](docs/screenshots/cicd-pipeline.png)

| Asset browser | Render farm |
|---|---|
| ![Asset browser](docs/screenshots/asset-browser.png) | ![Render farm](docs/screenshots/render-farm.png) |
| **Smart home** | **Weather station** |
| ![Smart home](docs/screenshots/smart-home.png) | ![Weather station](docs/screenshots/weather-station.png) |

| Object properties | Outliner (Blender Light) |
|---|---|
| ![Object properties](docs/screenshots/object-properties.png) | ![Outliner, light theme](docs/screenshots/light-outliner.png) |

### Blender Light theme

| Material editor | Keymap preferences |
|---|---|
| ![Material editor, light theme](docs/screenshots/light-material-editor.png) | ![Keymap preferences, light theme](docs/screenshots/light-keymap-preferences.png) |

## Layout

| Path | What |
|---|---|
| `bui/spec.js` | Single source of truth: the 48 components and their props |
| `bui/catalog.json` | A2UI v1.0 catalog definition for agents and the renderer (`node tools/build_catalog.mjs`) |
| `renderer/a2ui_bui/renderer.py` | `BuiRenderer`: a2ui-core `MessageProcessor` → per-surface `NodeResolver` → BUI widget tree, in-place updates |
| `renderer/a2ui_bui/adapters/*.py` | One adapter per component: layout, values, choice, buttons, views, menus, editors, nodes, files |
| `renderer/a2ui_bui/hosts/` | `native.py` (BUI window), `headless.py` (raster, damage tiles, input), `stream.py` + `ws.py` (web stream) |
| `renderer/a2ui_bui/apps/` | Standalone app model, `a2ui_app` SDK, sandboxed worker (`bwrap` / `seatbelt`), ADK builder agent, builtins, export |
| `renderer/a2ui_bui/compat.py` | Workarounds where a2ui-core 0.6.0 differs from the v1.0 schema (ChildList template `path`) |
| `renderer/tests/` | End-to-end tests: showcases, two-way data, actions, streaming, sandbox, app runtime, ADK agent |
| `viewport.js` | Browser side of the stream: canvas, tiles, input, Web Audio playback, `mountSurface()` |
| `showcases/*.json` | Message streams, **generated** by `python3 tools/build_showcases.py` |
| `assets/` | Procedural images/video (`python3 tools/make_assets.py`) |
| `tools/validate_showcases.mjs` | Checks payloads against spec.js (props, enums, refs, bindings, coverage of all 48) |
| `server.py`, `create.js`, `prompt/`, `models.json` | Realtime generation (LiteLLM, any model), Create & Apps tabs, WebSocket endpoints |
| `starters/` | Starter prompts + cached generations (`tools/bake_starters.py`) |
| `docs/standalone-apps.md` | Architecture, SDK (Python & Lua), sandboxing, and export guide for standalone apps |
| `examples/backends/` | Side-by-side Python and Lua standalone app backend examples + `a2ui_app.lua` worker binding |
| `examples/lua_host/` | Python-free native Lua A2UI × BUI host (`a2ui_core.lua`, `renderer.lua`, `host.lua`) + runnable `demo_app/` |

Catalog id: `https://a2ui-bui-demo.local/catalogs/bui/v1/catalog.json`. Icons are Blender's icon names, drawn by BUI
with Blender's own icons (`tools/icon_names.py` checks the prompt's list).

## Known BUI gaps

Our Python additions (`TextArea`, `FileBrowser`, container child editing, and `NodeEditor` height) shipped upstream in
`blenderui 0.6.0` ([ppmpreetham/BUI#41](https://github.com/ppmpreetham/BUI/pull/41)). Remaining gaps that would need
more kit work: virtual (non-filesystem) file browser entries, per-row meta text in lists and trees, image tiles in
`GridView`, and child widgets inside graph nodes.

## License

GPL-3.0-or-later (see `LICENSE`), the same license as BUI, which the renderer uses. `a2ui-core` is Apache-2.0 and LiteLLM is MIT.
Blender is a trademark of the Blender Foundation; this project is not affiliated with or endorsed by it.

See [CONTRIBUTING.md](CONTRIBUTING.md) to contribute.

## Disclaimer

This is a personal project. It is not affiliated with, sponsored by, or endorsed by any employer, the A2UI project, BUI,
or the Blender Foundation.
