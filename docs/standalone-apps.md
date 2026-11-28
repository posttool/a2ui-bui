# Standalone Apps

Every A2UI × BUI interface can run as a standalone, persistent application with its own data model, SQLite database, file storage, and sandboxed Python backend. An app can be launched inside the web demo, in a native BUI desktop window, or exported as a self-contained bundle with a `Dockerfile`.

## Architecture

```
  User interaction (native BUI window or streamed browser viewport)
    │  A2UI v1.0 client-to-server action: {name, surfaceId, sourceComponentId, context}
    ▼
  AppRuntime (host process)
    ├── handler registered in backend/main.py ──▶ Sandboxed worker (bwrap / sandbox-exec)
    │                                               │  a2ui_app SDK: TrackedDict, app.db, app.storage,
    │                                               │  app.ui, app.audio, app.agent.ask (host RPC)
    │                                               ▼
    │                                             updateDataModel / updateComponents / audio
    │                                             + atomic state.json persistence
    └── missing handler or runtime exception  ──▶ Google ADK AppAgent (LiteLlm)
                                                    │  1. answers the live UI immediately
                                                    │  2. writes/fixes backend/main.py + test_main.py
                                                    │  3. verifies in a scratch sandbox & hot-reloads
                                                    ▼
                                                  new version snapshot in history/
```

The runtime follows a **code first, agent as fallback** model:

1. **Fast path (deterministic code):** If `backend/main.py` registers an `@app.on("<action>")` handler, `AppRuntime` dispatches the action to a long-lived sandboxed Python worker over stdin/stdout JSON Lines. Handlers execute in milliseconds with no model call.
2. **Fallback path (self-healing agent):** If an action has no handler, or if a handler raises an exception or crashes the worker, `AppRuntime` invokes the [Google ADK](https://github.com/google/adk-python) `AppAgent` (`google-adk` + `LiteLlm`). The agent updates the live UI immediately, writes or repairs the handler and its unit test, runs the test suite in a scratch sandbox, saves a new version snapshot, and hot-reloads the worker so subsequent clicks run as code.

## App Folder Layout

Apps live under `~/.local/share/a2ui_bui/apps/<app-id>/` (overrideable with `$A2UI_BUI_APPS`):

```
<app-id>/
  app.json            # Metadata: id, title, width, prompt, model, sandbox, runtime LLM budget, backend_version
  ui.jsonl            # A2UI v1.0 message stream (one JSON object per line)
  state.json          # Persisted live data model for the main surface (restored on reopen)
  backend/
    main.py           # Stdlib-only Python backend using the a2ui_app SDK
    test_main.py      # unittest suite covering backend handlers
  storage/            # The ONLY writable directory inside the sandbox (includes app.db SQLite)
  history/            # Versioned snapshots: v0001_main.py, v0001_test.py, v0001_meta.json, ...
  log.jsonl           # Append-only log of actions, handler timings, agent edits, versions, and app.log()
```

When an app is reopened, `AppRecord.messages_with_state()` injects the persisted `state.json` into the initial root `updateDataModel` message so all prior edits are restored automatically.

## Creating and Building Apps

There are two ways to create a new app in the web UI:

- **From the Create tab:** Generate or refine a UI, then click **Build app**. The UI and current data model are saved as an app folder and the ADK builder agent writes `backend/main.py` and `backend/test_main.py`.
- **From the Apps tab:** Enter a prompt directly in the create-app form. The server generates the A2UI v1.0 interface and then streams step-by-step progress as the ADK builder agent writes and verifies the backend.

During a build, `AppAgent` is given a strictly scoped set of tools bound to that single `AppRecord`:

| Tool | Purpose |
|---|---|
| `list_actions()` | Lists every declared `action.event` in `ui.jsonl` (name, component, context). |
| `read_file(path)` | Reads `ui.jsonl`, `state.json`, `app.json`, `backend/main.py`, or `backend/test_main.py`. |
| `write_file(path, content)` | Writes `backend/main.py` or `backend/test_main.py` only. |
| `run_tests()` | Runs `unittest` on `backend/test_main.py` inside a scratch sandbox. |
| `try_action(name, context_json)` | Dry-runs a handler in a scratch sandbox against a copy of `state.json` and `storage/`, validating any emitted A2UI messages. |
| `set_data(path, value_json)` | Immediately patches a JSON Pointer path in the live UI (used during fallback handling). |
| `update_ui(messages_json)` | Validates and immediately dispatches A2UI v1.0 messages to the live UI. |
| `finish(summary)` | Completes the build/repair pass. |

Before accepting any backend edit, `AppAgent` runs `run_app_tests()` in the sandbox (with up to two automatic repair rounds). If tests still fail, `backend/main.py` and `backend/test_main.py` are rolled back to their previous contents so broken code never replaces a working backend.

## The `a2ui_app` SDK

Backends speak a language-agnostic stdin/stdout JSON Lines worker protocol (`renderer/a2ui_bui/apps/worker.py`). Built-in apps use the stdlib-only Python SDK (`renderer/a2ui_bui/apps/sdk/a2ui_app.py`), and a matching Lua binding (`examples/backends/lua/a2ui_app.lua`) implements the same API surface — and can also run completely Python-free inside the native Lua host ([`examples/lua_host/`](../examples/lua_host/README.md)). See [`examples/backends/`](../examples/backends/README.md) for side-by-side Python and Lua examples (`task_tracker`, `render_queue`, and `synth_patch`).

### Python

```python
from a2ui_app import app

@app.on("task_add")
def task_add(ctx, data):
    # Mutating `data` (TrackedDict / TrackedList) automatically streams minimal
    # A2UI updateDataModel patches back to the UI and persists state.json.
    tasks = data.setdefault("tasks", [])
    tasks.append({"title": ctx.get("title", "Untitled"), "done": False})

@app.on("render_job")
def render_job(ctx, data):
    # Generator handlers stream: each `yield` flushes patches, UI updates, and audio immediately.
    for step in range(1, 11):
        data["progress"] = step / 10
        yield

@app.every(5)
def poll_queue(data):
    # Periodic background tick while the app is open (minimum interval 0.2s).
    pass
```

### Lua

```lua
local app = require("a2ui_app")

app.on("task_add", function(ctx, data)
  -- Mutating `data` (metatable-backed tracked table) emits minimal JSON Pointer
  -- patches back to the UI and persists state.json.
  if not data.tasks then
    data.tasks = {}
  end
  app.append(data.tasks, { title = ctx.title or "Untitled", done = false })
end)

app.on("render_job", function(ctx, data)
  -- Handlers run inside a coroutine: each `coroutine.yield()` flushes patches,
  -- UI updates, and audio immediately.
  for step = 1, 10 do
    data.progress = step / 10
    coroutine.yield()
  end
end)

app.every(5, function(data)
  -- Periodic background tick while the app is open (minimum interval 0.2s).
end)

app.run()
```

### Helpers on `app`

- **`data` (`TrackedDict` / `TrackedList`):** Every assignment, deletion, or list mutation records a JSON Pointer patch. Repeated writes to the same path within a single turn or `yield` are coalesced automatically, and `state.json` is written atomically.
- **`app.db` (SQLite at `storage/app.db`):** Persistent relational storage with `execute(sql, params=())`, `executescript(sql)`, `query(sql, params=()) -> list[dict]`, and `commit()`.
- **`app.storage` (confined to `storage/`):** File helpers `read_text`, `write_text`, `read_json`, `write_json`, `write_png_rgb(rel, width, height, rgb)`, `exists`, `listdir`, and `path`. Paths that escape `storage/` raise `PermissionError`. Images written into `storage/` can be displayed by `Image` components using `storage://<relative-path>` URLs.
- **`app.ui`:** Structural UI updates via `app.ui.update(components, surface_id="main")`, `app.ui.set(path, value, surface_id="main")`, and `app.ui.replace(messages)`.
- **`app.audio.play_wav(wav_bytes)`:** Sends a WAV clip over the worker protocol to the connected host (played via Web Audio in the browser).
- **`app.agent.ask(prompt, schema=None)`:** Host-mediated LLM call for genuinely AI-powered app features (summarization, classification, etc.). The worker sends an RPC over stdout and waits for `rpc_reply` on stdin, so API keys never enter the sandbox. Usage is bounded by `max_runtime_calls` in `app.json` (default `25`).
- **`app.log(message)`:** Appends a line to `log.jsonl` and emits a `backend_log` event to the inspector.

### Action Coalescing

When a user drags a slider or vector field rapidly, `AppRuntime` coalesces consecutive queued actions sharing the same `(surfaceId, actionName, prop/sourceComponentId)` key (with a short 50 ms burst window during active drags), keeping only the latest payload so expensive handlers (such as 3D viewport renders) stay responsive.

## Sandboxing and Security

App backends always run in an isolated Python subprocess (`python3 -I`) with no network access and no access to host API keys or dotfiles:

- **Linux (`bwrap`):** Uses Bubblewrap with `--unshare-all`, `--die-with-parent`, `--new-session`, and `--clearenv`. System directories, `/sdk`, and `/app/backend` are mounted read-only; only `/app/storage` is writable. On workstations where home directories live under `/usr/local/google`, that prefix is masked with an empty `tmpfs`. Resource limits are enforced with `prlimit` (`--as`, `--cpu`) and `systemd-run --user --scope` (`MemoryMax`, `TasksMax`) when available. Before executing user code, `BwrapSandbox.self_test()` verifies that `~/.config` is inaccessible and outbound TCP connections fail.
- **macOS (`seatbelt`):** Uses `sandbox-exec` with a deny-by-default Seatbelt profile that denies all network access and denies reads under `~/.config`, `~/.ssh`, `~/.aws`, and `~/.gemini`, while allowing read-only access to system/Python/venv paths and `backend/`, and writes only to `storage/` and `/tmp`.
- **Opt-in unsandboxed mode (`--sandbox none`):** Available for Docker containers or trusted local setups where OS sandboxing is unavailable. The default `auto` mode fails closed rather than silently running unsandboxed.

## Running and Exporting

### 1. In the Web Demo

Start `server.py`:

```bash
venv/bin/python server.py --port 8230
```

- Browse and manage all saved apps in the **Apps** tab, inspect `backend/main.py`, registered handlers, version history, and logs in the **Backend** inspector tab, and roll back to any prior version (`POST /api/apps/<id>/rollback`).
- Open a dedicated full-page view of any app at `/app/<id>` (connected over WebSocket `/ws/app/<id>`).

### 2. In a Native BUI Window

```bash
venv/bin/a2ui-bui --app project-tracker
venv/bin/a2ui-bui --app 3d-designer --sandbox auto
```

This launches the app in a native desktop BUI window (X11 / Win32 / Cocoa) wired directly to `AppRuntime` and the sandboxed worker — no web server required.

### 3. Export as a Standalone Bundle

```bash
venv/bin/a2ui-bui --export project-tracker --out ./exported-app
```

`export_app()` creates a self-contained directory containing:

- `app/` — a copy of the app folder (`app.json`, `ui.jsonl`, `state.json`, `backend/`, `storage/`, `history/`)
- `renderer/` — the `a2ui_bui` package
- `server.py`, `viewport.js`, `app.css`, `models.json`, `bui/`, `assets/`, `prompt/`, `LICENSE`
- `requirements.txt` (`a2ui-core>=0.6`, `blenderui>=0.6`, `litellm>=1.100`, `google-adk>=2.14`, `mcp`)
- `run.sh` — local launch script
- `Dockerfile` — container image based on `python:3.13-slim` serving on port `8230`

## Built-in Reference Apps

Four reference apps are seeded automatically into `~/.local/share/a2ui_bui/apps/` on startup (if not already present):

| App ID | What it demonstrates |
|---|---|
| `project-tracker` | CRUD task management backed by `app.db` (SQLite) with persistent state across restarts. |
| `render-farm` | Render queue with streaming generator progress (`yield`) and `@app.every` periodic ticks. |
| `synth-patch` | Modular synthesizer with node/parameter controls and real-time WAV synthesis via `app.audio.play_wav()`. |
| `3d-designer` | Interactive 3D scene studio (spheres, cubes, lights, transforms, textures) rendering `wireframe`, fast `solid`, and `raytraced` viewports via `app.storage.write_png_rgb()` and `storage://` image paths. |
