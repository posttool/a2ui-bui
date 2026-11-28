# Backend Binding Examples (Python & Lua)

Side-by-side examples of standalone A2UI × BUI app backends in **Python** (the built-in `a2ui_app` SDK) and **Lua** (a lightweight binding over the same stdin/stdout JSON Lines worker protocol).

## Files

| Example | Python | Lua | What it demonstrates |
|---|---|---|---|
| Task tracker | [`python/task_tracker.py`](python/task_tracker.py) | [`lua/task_tracker.lua`](lua/task_tracker.lua) | `@app.on` / `app.on`, tracked data-model mutations, `app.storage`, `app.agent.ask`, `app.log` |
| Render queue | [`python/render_queue.py`](python/render_queue.py) | [`lua/render_queue.lua`](lua/render_queue.lua) | Streaming progress (`yield` / `coroutine.yield`), periodic ticks (`@app.every` / `app.every`), `app.ui` |
| Modular synth patch | `renderer/a2ui_bui/apps/builtins.py` (`synth-patch`) | [`lua/synth_patch.lua`](lua/synth_patch.lua) | Full node-graph DSP evaluation, 16-bin spectrum, pure-Lua PCM WAV synthesis via `app.audio.play_wav` |
| Binding runtime | `renderer/a2ui_bui/apps/sdk/a2ui_app.py` | [`lua/a2ui_app.lua`](lua/a2ui_app.lua) | Stdin/stdout JSONL worker loop, in-process host dispatch, JSON Pointer patch tracking, host RPC bridge |

## Worker Protocol

`AppRuntime` communicates with the sandboxed backend process over **stdin/stdout JSON Lines** (see `renderer/a2ui_bui/apps/worker.py`), so any language that speaks JSONL can implement the `a2ui_app` contract:

- **Host → Worker:**
  - `{"op": "action", "name": "...", "context": {...}, "data": {...}}`
  - `{"op": "tick", "index": 0, "data": {...}}`
  - `{"op": "rpc_reply", "id": 1, "result": ..., "error": ...}`
  - `{"op": "stop"}`
- **Worker → Host:**
  - `{"ready": true, "handlers": [...], "ticks": [5.0]}`
  - `{"patch": [{"path": "/progress", "value": 0.5}]}`
  - `{"ui": [{"version": "1.0", "updateComponents": {...}}]}`
  - `{"audio": [{"mime": "audio/wav", "data": "<base64>"}]}`
  - `{"log": "..."}`
  - `{"rpc": "agent_ask", "id": 1, "prompt": "...", "schema": ...}`
  - `{"done": true, "ms": 1.2}` or `{"error": "..."}`

## Running the Lua Binding

`lua/a2ui_app.lua` works with Lua 5.3+ or LuaJIT and any standard JSON library (`cjson` or `dkjson`):

```bash
LUA_PATH="examples/backends/lua/?.lua;;" lua examples/backends/lua/task_tracker.lua
```

Send a JSONL command on stdin to exercise it interactively:

```json
{"op":"action","name":"task_add","context":{"title":"Ship Lua bindings"},"data":{"tasks":[]}}
{"op":"stop"}
```

To run the Lua backend inside a **Python-free native BUI window**, see [`examples/lua_host/`](../lua_host/README.md):

```bash
bui-lua examples/lua_host/host.lua \
  examples/lua_host/demo_app/ui.jsonl \
  examples/backends/lua/task_tracker.lua \
  examples/lua_host/demo_app/state.json
```
