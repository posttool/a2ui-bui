-- Copyright 2026 posttool
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Python-free native A2UI x BUI host in pure Lua.
-- Supports both A2UI v1.0 .jsonl streams and showcase .json files (e.g. showcases/synth-patch.json),
-- in-process Lua backends (examples/backends/lua/*.lua), atomic state.json persistence,
-- native WAV audio playback, and --headless / --screenshot rendering.
--
-- Usage:
--   bui-lua examples/lua_host/host.lua [ui.jsonl|showcase.json] [backend.lua] [state.json]
--           [--size WxH] [--headless] [--screenshot out.ppm]

local script_dir = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./")
local home = os.getenv("HOME") or ""
package.path = script_dir .. "?.lua;"
  .. script_dir .. "../backends/lua/?.lua;"
  .. (home ~= "" and (home .. "/.local/share/lua/5.4/?.lua;") or "")
  .. package.path
if home ~= "" then
  package.cpath = home .. "/.local/lib/lua/5.4/?.so;" .. package.cpath
end

local ok_json, json = pcall(require, "cjson")
if not ok_json then
  ok_json, json = pcall(require, "dkjson")
end
if not ok_json then
  error("host.lua requires a JSON library (install lua-cjson or dkjson)")
end

local bui = require("bui")
local Core = require("a2ui_core")
local Renderer = require("renderer")

local positional = {}
local headless = false
local headless_ppm = nil
local req_w, req_h = nil, nil
do
  local i = 1
  while i <= #arg do
    if arg[i] == "--headless" then
      headless = true
    elseif arg[i] == "--screenshot" and arg[i + 1] then
      headless = true
      headless_ppm = arg[i + 1]
      i = i + 1
    elseif arg[i] == "--size" and arg[i + 1] then
      local w, h = arg[i + 1]:match("^(%d+)x(%d+)$")
      if w and h then
        req_w, req_h = tonumber(w), tonumber(h)
      end
      i = i + 1
    else
      positional[#positional + 1] = arg[i]
    end
    i = i + 1
  end
end

local ui_path = positional[1] or (script_dir .. "demo_app/ui.jsonl")
local is_showcase_json = ui_path:match("%.json$") ~= nil
local backend_path = positional[2]
if backend_path == nil and not is_showcase_json then
  backend_path = script_dir .. "../backends/lua/task_tracker.lua"
end
local state_path = positional[3] or ((not is_showcase_json) and ui_path:gsub("[^/]+$", "state.json") or nil)

local function read_file(path)
  if not path then return nil end
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function write_json_atomic(path, obj)
  if not path then return end
  local tmp = path .. ".tmp"
  local f, err = io.open(tmp, "wb")
  if not f then
    io.stderr:write("warning: could not persist " .. path .. ": " .. tostring(err) .. "\n")
    return
  end
  f:write(json.encode(obj))
  f:close()
  os.rename(tmp, path)
end

-- Pure-Lua Base64 decoder for playing WAV clips emitted by app.audio.play_wav()
local B64_INV = {}
do
  local alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i = 1, #alpha do
    B64_INV[alpha:sub(i, i)] = i - 1
  end
end
local function base64_decode(str)
  local out = {}
  local clean = str:gsub("[^A-Za-z0-9+/=]", "")
  for i = 1, #clean, 4 do
    local a = B64_INV[clean:sub(i, i)] or 0
    local b = B64_INV[clean:sub(i + 1, i + 1)] or 0
    local c_ch = clean:sub(i + 2, i + 2)
    local d_ch = clean:sub(i + 3, i + 3)
    local c = B64_INV[c_ch] or 0
    local d = B64_INV[d_ch] or 0
    local n = a * 262144 + b * 4096 + c * 64 + d
    out[#out + 1] = string.char(math.floor(n / 65536) % 256)
    if c_ch ~= "=" and c_ch ~= "" then
      out[#out + 1] = string.char(math.floor(n / 256) % 256)
    end
    if d_ch ~= "=" and d_ch ~= "" then
      out[#out + 1] = string.char(n % 256)
    end
  end
  return table.concat(out)
end

local function play_audio_clip(clip)
  if type(clip) ~= "table" or type(clip.data) ~= "string" then
    return
  end
  local wav_bytes = base64_decode(clip.data)
  if headless then
    print(string.format("Audio clip: %s (%d bytes)", tostring(clip.mime or "audio/wav"), #wav_bytes))
    return
  end
  local tmp = os.tmpname() .. ".wav"
  local f = io.open(tmp, "wb")
  if not f then return end
  f:write(wav_bytes)
  f:close()
  -- Non-blocking playback via macOS afplay or Linux paplay/aplay
  local cmd = string.format(
    "(afplay %q || paplay %q || aplay -q %q) >/dev/null 2>&1; rm -f %q &",
    tmp, tmp, tmp, tmp
  )
  os.execute(cmd)
end

-- 1. Load A2UI v1.0 message stream (.jsonl or showcase .json)
local core = Core.new()
local primary_surface = "main"
local win_title = "A2UI x BUI (Lua Host)"
local win_w = req_w or 520
local win_h = req_h or 440

local raw_ui = read_file(ui_path)
if not raw_ui then
  error("cannot open " .. tostring(ui_path))
end

if is_showcase_json then
  local doc = json.decode(raw_ui)
  local msgs = (type(doc) == "table" and type(doc.messages) == "table") and doc.messages or doc
  if type(doc) == "table" then
    if doc.title then win_title = tostring(doc.title) .. " (Lua Host)" end
    if not req_w and tonumber(doc.width) then
      win_w = math.max(520, math.floor(tonumber(doc.width)))
      win_h = req_h or math.floor(win_w * 0.72)
    end
  end
  for _, msg in ipairs(msgs) do
    local sid = core:process(msg)
    if sid and primary_surface == "main" then
      primary_surface = sid
    end
  end
else
  for line in raw_ui:gmatch("[^\r\n]+") do
    if line:match("%S") then
      local msg = json.decode(line)
      local sid = core:process(msg)
      if sid and primary_surface == "main" then
        primary_surface = sid
      end
    end
  end
end

local saved_state = read_file(state_path)
if saved_state and saved_state:match("%S") then
  local ok_state, decoded = pcall(json.decode, saved_state)
  if ok_state and type(decoded) == "table" then
    core:set_at(primary_surface, "/", decoded)
  end
end

-- 2. Load the Lua backend in-process (reusing examples/backends/lua/a2ui_app.lua)
local backend_app = nil
if backend_path and backend_path ~= "" then
  local storage_dir = ui_path:gsub("[^/]+$", "storage")
  os.execute(string.format("mkdir -p %q", storage_dir))
  _G.A2UI_LUA_HOST_INPROCESS = true
  local chunk, load_err = loadfile(backend_path)
  if not chunk then
    error("failed to load backend " .. backend_path .. ": " .. tostring(load_err))
  end
  chunk()
  backend_app = require("a2ui_app")
  backend_app.storage.root = storage_dir
end

-- 3. Create native BUI window + renderer
local root = bui.Node("column")
root:set("padding", 12)
root:set("spacing", 8)

local renderer
local function apply_batch(surface_id, batch)
  if type(batch) ~= "table" then
    return
  end
  if type(batch.patch) == "table" then
    for _, p in ipairs(batch.patch) do
      core:set_at(surface_id, p.path, p.value)
    end
  end
  if type(batch.ui) == "table" then
    for _, m in ipairs(batch.ui) do
      core:process(m)
    end
  end
  if type(batch.audio) == "table" then
    for _, clip in ipairs(batch.audio) do
      play_audio_clip(clip)
    end
  end
  renderer:mount(surface_id, root)
end

renderer = Renderer.new(core, {
  on_data_change = function(surface_id)
    local surface = core.surfaces[surface_id]
    if surface then
      write_json_atomic(state_path, surface.data)
    end
  end,
  on_action = function(msg)
    local act = msg.action
    if not backend_app then
      io.stderr:write("unhandled action (no backend loaded): " .. tostring(act.name) .. "\n")
      return
    end
    local surface = core.surfaces[act.surfaceId]
    local ok, result = backend_app.dispatch_action(
      act.name,
      act.context,
      surface and surface.data or {},
      function(batch)
        apply_batch(act.surfaceId, batch)
      end
    )
    if not ok then
      io.stderr:write("backend error for " .. tostring(act.name) .. ": " .. tostring(result) .. "\n")
      return
    end
    if surface then
      write_json_atomic(state_path, surface.data)
    end
  end,
})

renderer:mount(primary_surface, root)

local ctx = bui.Context(root)
local win = (not headless) and bui.Window(ctx, win_title, win_w, win_h) or nil
if win then
  win:show()
  bui.run()
else
  local px, _, w, h = ctx:render(win_w, win_h, 1)
  if headless_ppm and px then
    local f = assert(io.open(headless_ppm, "wb"))
    f:write(string.format("P6\n%d %d\n255\n", w, h))
    local rgb = {}
    for i = 1, #px, 4 do
      rgb[#rgb + 1] = px:sub(i, i + 2)
    end
    f:write(table.concat(rgb))
    f:close()
  end
  print(string.format("Headless render OK: %dx%d (%d bytes)", w, h, #px))
  ctx:free()
end
