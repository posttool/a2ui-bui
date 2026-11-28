-- Copyright 2026 posttool
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Lightweight Lua binding for the A2UI x BUI sandboxed app worker protocol.
-- Mirrors renderer/a2ui_bui/apps/sdk/a2ui_app.py + worker.py over stdin/stdout JSONL.
--
-- Usage:
--   local app = require("a2ui_app")
--   app.on("task_add", function(ctx, data) ... end)
--   app.every(5, function(data) ... end)
--   app.run()

local ok_json, json = pcall(require, "cjson")
if not ok_json then
  ok_json, json = pcall(require, "dkjson")
end
if not ok_json then
  error("a2ui_app.lua requires a JSON library (install lua-cjson or dkjson)")
end

local json_encode = json.encode
local json_decode = json.decode

local function esc_pointer(seg)
  return tostring(seg):gsub("~", "~0"):gsub("/", "~1")
end

-- Pure-Lua Base64 encoder for app.audio.play_wav()
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64_encode(bytes)
  local out = {}
  local len = #bytes
  for i = 1, len, 3 do
    local a = bytes:byte(i) or 0
    local b = bytes:byte(i + 1) or 0
    local c = bytes:byte(i + 2) or 0
    local n = a * 65536 + b * 256 + c
    local c1 = math.floor(n / 262144) % 64 + 1
    local c2 = math.floor(n / 4096) % 64 + 1
    local c3 = math.floor(n / 64) % 64 + 1
    local c4 = n % 64 + 1
    out[#out + 1] = B64:sub(c1, c1)
    out[#out + 1] = B64:sub(c2, c2)
    out[#out + 1] = (i + 1 <= len) and B64:sub(c3, c3) or "="
    out[#out + 1] = (i + 2 <= len) and B64:sub(c4, c4) or "="
  end
  return table.concat(out)
end

-- Patch / UI / audio sink matching Python's _PatchSink
local function new_sink()
  return {
    patches = {},
    ui_msgs = {},
    audio_clips = {},
  }
end

local RAW_KEY = {}
local PATH_KEY = {}
local SINK_KEY = {}

local function to_plain(v)
  if type(v) ~= "table" then
    return v
  end
  local raw = rawget(v, RAW_KEY) or v
  local out = {}
  for k, val in pairs(raw) do
    out[k] = to_plain(val)
  end
  return out
end

local function sink_record(sink, path, value)
  sink.patches[#sink.patches + 1] = {
    path = (path ~= "" and path) or "/",
    value = to_plain(value),
  }
end

local function sink_drain_patches(sink)
  if #sink.patches == 0 then
    return nil
  end
  -- Coalesce repeated writes to the same JSON Pointer within one yield/turn.
  local seen = {}
  local out = {}
  for _, entry in ipairs(sink.patches) do
    local idx = seen[entry.path]
    if idx then
      out[idx].value = entry.value
    else
      local next_idx = #out + 1
      seen[entry.path] = next_idx
      out[next_idx] = { path = entry.path, value = entry.value }
    end
  end
  sink.patches = {}
  return out
end

local function sink_drain_list(sink, field)
  local list = sink[field]
  if #list == 0 then
    return nil
  end
  sink[field] = {}
  return list
end

local wrap_table

local function child_pointer(base, key)
  if type(key) == "number" and math.floor(key) == key and key >= 1 then
    -- Convert 1-based Lua sequence index to 0-based JSON Pointer segment.
    return base .. "/" .. tostring(key - 1)
  end
  return base .. "/" .. esc_pointer(key)
end

wrap_table = function(tbl, path, sink)
  if type(tbl) ~= "table" then
    return tbl
  end
  if rawget(tbl, RAW_KEY) ~= nil then
    return tbl
  end
  local raw = {}
  for k, v in pairs(tbl) do
    raw[k] = wrap_table(v, child_pointer(path, k), sink)
  end
  local proxy = {
    [RAW_KEY] = raw,
    [PATH_KEY] = path,
    [SINK_KEY] = sink,
  }
  return setmetatable(proxy, {
    __index = function(_, k)
      return raw[k]
    end,
    __newindex = function(_, k, v)
      local cp = child_pointer(path, k)
      local wrapped = wrap_table(v, cp, sink)
      raw[k] = wrapped
      sink_record(sink, cp, wrapped)
    end,
    __len = function()
      return #raw
    end,
    __pairs = function()
      return pairs(raw)
    end,
  })
end

-- Storage helper confined to A2UI_APP_STORAGE (default /app/storage)
local function new_storage(root)
  root = root:gsub("/+$", "")
  local storage = { root = root }

  function storage.path(rel)
    assert(type(rel) == "string" and rel ~= "", "storage path must be non-empty")
    local clean = rel:gsub("^/+", "")
    for seg in clean:gmatch("[^/]+") do
      if seg == ".." then
        error("storage path escapes sandbox storage: " .. rel)
      end
    end
    return root .. "/" .. clean
  end

  function storage.exists(rel)
    local ok, p = pcall(storage.path, rel)
    if not ok then
      return false
    end
    local f = io.open(p, "rb")
    if f then
      f:close()
      return true
    end
    return false
  end

  function storage.read_text(rel, default)
    local f = io.open(storage.path(rel), "rb")
    if not f then
      return default or ""
    end
    local content = f:read("*a")
    f:close()
    return content
  end

  function storage.write_text(rel, text)
    local p = storage.path(rel)
    local tmp = p .. ".tmp"
    local f, err = io.open(tmp, "wb")
    if not f then
      error("failed to write " .. p .. ": " .. tostring(err))
    end
    f:write(tostring(text))
    f:close()
    os.rename(tmp, p)
  end

  function storage.read_json(rel, default)
    if not storage.exists(rel) then
      return default
    end
    return json_decode(storage.read_text(rel))
  end

  function storage.write_json(rel, obj)
    storage.write_text(rel, json_encode(to_plain(obj)))
  end

  return storage
end

-- Build the module-level `app` singleton
local sink = new_sink()
local storage_root = os.getenv("A2UI_APP_STORAGE") or "/app/storage"
local rpc_seq = 0

local function send(obj)
  io.stdout:write(json_encode(obj) .. "\n")
  io.stdout:flush()
end

local function flush()
  local patches = sink_drain_patches(sink)
  if patches then
    send({ patch = patches })
  end
  local ui = sink_drain_list(sink, "ui_msgs")
  if ui then
    send({ ui = ui })
  end
  local audio = sink_drain_list(sink, "audio_clips")
  if audio then
    send({ audio = audio })
  end
end

local function host_rpc(method, payload)
  rpc_seq = rpc_seq + 1
  local rid = rpc_seq
  local msg = { rpc = method, id = rid }
  for k, v in pairs(payload or {}) do
    msg[k] = v
  end
  send(msg)
  while true do
    local line = io.stdin:read("*l")
    if not line then
      error("host closed pipe while waiting for rpc_reply")
    end
    local reply = json_decode(line)
    if reply and reply.op == "rpc_reply" and reply.id == rid then
      if reply.error then
        error(tostring(reply.error))
      end
      return reply.result
    end
    if reply and reply.op == "stop" then
      os.exit(0)
    end
  end
end

local app = {
  handlers = {},
  ticks = {},
  storage = new_storage(storage_root),
  ui = {},
  audio = {},
  agent = {},
}

function app.on(event_name, fn)
  app.handlers[event_name] = fn
  return fn
end

function app.every(seconds, fn)
  local interval = math.max(0.2, tonumber(seconds) or 1.0)
  app.ticks[#app.ticks + 1] = { interval = interval, fn = fn }
  return fn
end

function app.append(tracked_list, value)
  local raw = rawget(tracked_list, RAW_KEY)
  local path = rawget(tracked_list, PATH_KEY)
  local list_sink = rawget(tracked_list, SINK_KEY)
  if not raw then
    tracked_list[#tracked_list + 1] = value
    return
  end
  local idx = #raw + 1
  raw[idx] = wrap_table(value, child_pointer(path, idx), list_sink)
  sink_record(list_sink, path, tracked_list)
end

function app.to_plain(value)
  return to_plain(value)
end

function app.ui.update(components, surface_id)
  sink.ui_msgs[#sink.ui_msgs + 1] = {
    version = "1.0",
    updateComponents = {
      surfaceId = surface_id or "main",
      components = components,
    },
  }
end

function app.ui.set(path, value, surface_id)
  sink.ui_msgs[#sink.ui_msgs + 1] = {
    version = "1.0",
    updateDataModel = {
      surfaceId = surface_id or "main",
      path = path,
      value = to_plain(value),
    },
  }
end

function app.ui.replace(messages)
  for _, m in ipairs(messages) do
    sink.ui_msgs[#sink.ui_msgs + 1] = m
  end
end

function app.audio.play_wav(wav_bytes)
  sink.audio_clips[#sink.audio_clips + 1] = {
    mime = "audio/wav",
    data = base64_encode(wav_bytes),
  }
end

function app.agent.ask(prompt, schema)
  return host_rpc("agent_ask", {
    prompt = tostring(prompt),
    schema = schema,
  })
end

function app.log(message)
  send({ log = tostring(message) })
end

local function run_handler(fn, on_flush, ...)
  -- Run inside a coroutine so handlers can call coroutine.yield() to stream mid-turn updates.
  local co = coroutine.create(fn)
  local ok, err = coroutine.resume(co, ...)
  while ok and coroutine.status(co) ~= "dead" do
    on_flush()
    ok, err = coroutine.resume(co)
  end
  if not ok then
    error(err, 0)
  end
end

-- In-process dispatch helpers for Python-free Lua hosts (see examples/lua_host/host.lua).
function app.dispatch_action(name, ctx, plain_data, on_flush)
  local fn = app.handlers[name]
  if not fn then
    return false, "no handler for " .. tostring(name)
  end
  local function emit_batch()
    local patches = sink_drain_patches(sink)
    local ui = sink_drain_list(sink, "ui_msgs")
    local audio = sink_drain_list(sink, "audio_clips")
    if on_flush and (patches or ui or audio) then
      on_flush({ patch = patches, ui = ui, audio = audio })
    end
  end
  local data = wrap_table(plain_data or {}, "", sink)
  local ok, err = pcall(run_handler, fn, emit_batch, ctx or {}, data)
  emit_batch()
  if not ok then
    return false, tostring(err)
  end
  return true, to_plain(data)
end

function app.dispatch_tick(index, plain_data, on_flush)
  local entry = app.ticks[(tonumber(index) or 0) + 1]
  if not entry then
    return true, plain_data
  end
  local function emit_batch()
    local patches = sink_drain_patches(sink)
    local ui = sink_drain_list(sink, "ui_msgs")
    local audio = sink_drain_list(sink, "audio_clips")
    if on_flush and (patches or ui or audio) then
      on_flush({ patch = patches, ui = ui, audio = audio })
    end
  end
  local data = wrap_table(plain_data or {}, "", sink)
  local ok, err = pcall(run_handler, entry.fn, emit_batch, data)
  emit_batch()
  if not ok then
    return false, tostring(err)
  end
  return true, to_plain(data)
end

function app.run()
  -- When loaded in-process by examples/lua_host/host.lua, skip the stdin/stdout loop.
  if _G.A2UI_LUA_HOST_INPROCESS then
    return app
  end

  local handler_names = {}
  for name in pairs(app.handlers) do
    handler_names[#handler_names + 1] = name
  end
  table.sort(handler_names)

  local tick_intervals = {}
  for i, entry in ipairs(app.ticks) do
    tick_intervals[i] = entry.interval
  end

  send({
    ready = true,
    handlers = handler_names,
    ticks = tick_intervals,
  })

  for line in io.stdin:lines() do
    local ok_dec, cmd = pcall(json_decode, line)
    if ok_dec and type(cmd) == "table" then
      local op = cmd.op
      if op == "stop" then
        break
      end

      local t0 = os.clock()
      local ok, err = pcall(function()
        local data = wrap_table(cmd.data or {}, "", sink)
        if op == "action" then
          local name = cmd.name
          local fn = app.handlers[name]
          if not fn then
            send({ error = "no handler for " .. tostring(name), unhandled = true })
            return "skip_done"
          end
          run_handler(fn, flush, cmd.context or {}, data)
        elseif op == "tick" then
          local idx = (tonumber(cmd.index) or 0) + 1
          local entry = app.ticks[idx]
          if entry then
            run_handler(entry.fn, flush, data)
          end
        end
      end)

      if err ~= "skip_done" then
        flush()
        if ok then
          local ms = math.floor(((os.clock() - t0) * 1000) * 100 + 0.5) / 100
          send({ done = true, ms = ms })
        else
          send({ error = tostring(err) })
        end
      end
    end
  end
end

return app
