# Python-Free Native Lua Host (`examples/lua_host/`)

A zero-Python native A2UI × BUI host written in Lua 5.4. It loads any A2UI v1.0 `ui.jsonl` stream or showcase `.json` file (such as `showcases/synth-patch.json`), restores and persists `state.json`, renders all **48 catalog components** natively using [BUI's Lua bindings](https://github.com/ppmpreetham/BUI/tree/main/bindings/lua) (`require("bui")`), runs Lua app backends (`examples/backends/lua/*.lua`) in-process, and plays synthesized WAV audio natively.

![Modular synth patch rendered by the pure-Lua host](../../docs/screenshots/lua-synth-patch.png)

## Architecture

```
  ui.jsonl / showcases/*.json (+ optional state.json)
    │
    ▼
  a2ui_core.lua   Pure-Lua A2UI v1.0 processor (surfaces, JSON Pointer data model,
    │             dynamic bindings, ChildList templates, action context resolution)
    ▼
  renderer.lua    BUI Lua adapter layer covering all 48 catalog components
    │             (two-way EV_CHANGE bindings, EV_CLICK / EV_SUBMIT action events)
    ▼
  host.lua        Native BUI window (bui.Context + bui.Window + bui.run())
    └── in-process Lua backend via examples/backends/lua/a2ui_app.lua
        (patches + UI updates + coroutine.yield() streaming + native WAV playback)
```

## Prerequisites

1. **Lua 5.4** (or BUI's standalone `bui-lua` runner).
2. **BUI Lua bindings (`blenderui`)**:
   ```bash
   luarocks install blenderui
   ```
   Or build `bui-lua` and `_bui.so` from [`ppmpreetham/BUI`](https://github.com/ppmpreetham/BUI):
   ```bash
   cmake -S . -B build -DBUI_BUILD_LUA_BINDINGS=ON
   cmake --build build --target bui-lua _bui
   ```
3. **A Lua JSON library** (`lua-cjson` or `dkjson`):
   ```bash
   luarocks install lua-cjson   # or: luarocks install dkjson
   ```

## Run

From the repository root:

```bash
# Modular Synth Patch (full node graph + ADSR + spectrum + pure-Lua WAV synthesis):
bui-lua examples/lua_host/host.lua \
  showcases/synth-patch.json \
  examples/backends/lua/synth_patch.lua

# Task Tracker demo app (defaults when called with no arguments):
bui-lua examples/lua_host/host.lua

# Any showcase in showcases/*.json (read-only UI preview):
bui-lua examples/lua_host/host.lua showcases/shader-nodes.json

# Headless render + screenshot (works without a display server):
bui-lua examples/lua_host/host.lua \
  showcases/synth-patch.json \
  examples/backends/lua/synth_patch.lua \
  --size 1080x780 --screenshot /tmp/lua_synth_patch.ppm
```

Both `bui-lua` and stock `lua` (with `_bui.so` + `bui.lua` on `LUA_CPATH`/`LUA_PATH`) are supported.

### Audio Playback

When a Lua backend emits WAV audio via `app.audio.play_wav(wav_bytes)` (as in `examples/backends/lua/synth_patch.lua`), `host.lua` decodes the WAV clip and plays it non-blocking via `afplay` (macOS) or `paplay` / `aplay` (Linux). In `--headless` mode, audio clips are logged with their byte length instead.

## Catalog Component Coverage (48 / 48)

`renderer.lua` adapts all 48 components from `bui/spec.js` onto BUI's Lua bindings:

| Group | Components |
|---|---|
| **Layout** | `Column`, `Row`, `Split`, `Grid`, `Box`, `Panel` (collapsible body), `Tabs`, `SideTabs`, `ScrollView`, `Area`, `Separator`, `Spacer` |
| **Values** | `NumberField`, `NumberSlider`, `VectorField`, `TextField`, `TextArea`, `SearchField`, `HotkeyField`, `Checkbox`, `Toggle`, `Decorator` |
| **Choice & Selectors** | `Dropdown`, `EnumRow`, `ColorSwatch`, `IDSelector`, `PathField` |
| **Buttons, Menus & Feedback** | `Button`, `IconButton`, `Popover`, `MenuButton`, `MenuItem`, `MenuBar`, `PieMenu`, `Label`, `Image`, `Video`, `ProgressBar` |
| **Views & Files** | `ListView`, `TreeView`, `GridView`, `FileBrowser` |
| **Editors & Nodes** | `ColorRamp`, `CurveMapping`, `NormalBall`, `Histogram`, `Node`, `NodeEditor` |

## Files

| File | Role |
|---|---|
| `a2ui_core.lua` | Pure-Lua A2UI v1.0 message processor, JSON Pointer store, bindings, and `ChildList` templates |
| `renderer.lua` | Full 48-component adapter from A2UI components to `bui.Node` widgets |
| `host.lua` | Native BUI window host loading `.jsonl` / showcase `.json`, `state.json`, in-process Lua backend, and WAV audio |
| `demo_app/ui.jsonl` | Spec-valid A2UI v1.0 task tracker UI paired with `examples/backends/lua/task_tracker.lua` |
| `demo_app/state.json` | Initial persisted state for `demo_app` |
