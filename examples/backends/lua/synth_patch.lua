-- Copyright 2026 posttool
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Pure-Lua modular synthesizer backend (port of the synth-patch builtin).
-- Evaluates the node graph DSP in Lua 5.4, recomputes the 16-bin spectrum,
-- and synthesizes 16-bit mono PCM WAV audio via app.audio.play_wav().

local app = require("a2ui_app")

local SAMPLE_RATE = 22050

local NOTE_FREQ = {
  C2 = 65.41, D2 = 73.42, EB2 = 77.78, E2 = 82.41, F2 = 87.31,
  G2 = 98.00, A2 = 110.00, BB2 = 116.54, B2 = 123.47,
  C3 = 130.81, D3 = 146.83, EB3 = 155.56, E3 = 164.81, F3 = 174.61,
  G3 = 196.00, A3 = 220.00, BB3 = 233.08, B3 = 246.94, C4 = 261.63,
}

local PRESETS = {
  {
    name = "Acid Bass",
    osc = { wave = "saw", detune = 12.0, pw = 0.35, level = 0.8 },
    filter = { type = "lp24", cutoff = 1200.0, res = 0.62, env = 0.55 },
    env = { a = 0.01, d = 0.35, s = 0.3, r = 0.25 },
    bpm = 128.0,
  },
  {
    name = "Sub Pad",
    osc = { wave = "tri", detune = 6.0, pw = 0.5, level = 0.85 },
    filter = { type = "lp24", cutoff = 650.0, res = 0.25, env = 0.3 },
    env = { a = 0.08, d = 0.45, s = 0.7, r = 0.5 },
    bpm = 96.0,
  },
  {
    name = "Pluck Lead",
    osc = { wave = "square", detune = 16.0, pw = 0.28, level = 0.78 },
    filter = { type = "lp24", cutoff = 2600.0, res = 0.45, env = 0.75 },
    env = { a = 0.005, d = 0.22, s = 0.15, r = 0.18 },
    bpm = 136.0,
  },
}

local NODE_TEMPLATES = {
  Oscillator = {
    prefix = "osc", title = "Oscillator", kind = "input", width = 7,
    inputs = { { name = "Pitch", type = "float", value = 0 }, { name = "Detune", type = "float", value = 0 } },
    outputs = { { name = "Audio", type = "shader" } },
  },
  LFO = {
    prefix = "lfo", title = "LFO", kind = "input", width = 6,
    inputs = { { name = "Rate", type = "float", value = 1.2 }, { name = "Depth", type = "float", value = 0.5 } },
    outputs = { { name = "Value", type = "float" } },
  },
  Noise = {
    prefix = "noise", title = "Noise", kind = "input", width = 6,
    inputs = { { name = "Level", type = "float", value = 0.35 } },
    outputs = { { name = "Audio", type = "shader" } },
  },
  Mixer = {
    prefix = "mix", title = "Mixer", kind = "converter", width = 6,
    inputs = { { name = "A", type = "shader" }, { name = "B", type = "shader" }, { name = "Balance", type = "float", value = 0.5 } },
    outputs = { { name = "Audio", type = "shader" } },
  },
  ["Ladder Filter"] = {
    prefix = "filter", title = "Ladder Filter", kind = "filter", width = 7,
    inputs = {
      { name = "Audio", type = "shader" }, { name = "Cutoff", type = "float", value = 1800 },
      { name = "Resonance", type = "float", value = 0.35 }, { name = "Mod", type = "float" },
    },
    outputs = { { name = "Audio", type = "shader" } },
  },
  ["ADSR Envelope"] = {
    prefix = "env", title = "ADSR Envelope", kind = "converter", width = 7,
    inputs = {
      { name = "Gate", type = "float" }, { name = "Attack", type = "float", value = 0.01 },
      { name = "Release", type = "float", value = 0.4 },
    },
    outputs = { { name = "Env", type = "float" } },
  },
  VCA = {
    prefix = "vca", title = "VCA", kind = "converter", width = 5,
    inputs = { { name = "Audio", type = "shader" }, { name = "Gain", type = "float", value = 1.0 } },
    outputs = { { name = "Audio", type = "shader" } },
  },
  Wavefolder = {
    prefix = "wavefolder", title = "Wavefolder", kind = "filter", width = 6,
    inputs = { { name = "Audio", type = "shader" }, { name = "Drive", type = "float", value = 0.6 }, { name = "Mix", type = "float", value = 0.8 } },
    outputs = { { name = "Audio", type = "shader" } },
  },
  Delay = {
    prefix = "delay", title = "Delay", kind = "filter", width = 6,
    inputs = {
      { name = "Audio", type = "shader" }, { name = "Time", type = "float", value = 0.14 },
      { name = "Feedback", type = "float", value = 0.45 }, { name = "Mix", type = "float", value = 0.35 },
    },
    outputs = { { name = "Audio", type = "shader" } },
  },
  ["Plate Reverb"] = {
    prefix = "reverb", title = "Plate Reverb", kind = "filter", width = 6,
    inputs = { { name = "Audio", type = "shader" }, { name = "Mix", type = "float", value = 0.25 }, { name = "Decay", type = "float", value = 2.4 } },
    outputs = { { name = "Audio", type = "shader" } },
  },
}

local function clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

local function tanh(x)
  local e2 = math.exp(2.0 * clamp(x, -20.0, 20.0))
  return (e2 - 1.0) / (e2 + 1.0)
end

local function osc_sample(wave_kind, phase, pw)
  local p = phase - math.floor(phase)
  if wave_kind == "square" then
    return (p < clamp(pw, 0.05, 0.95)) and 1.0 or -1.0
  elseif wave_kind == "tri" then
    return 4.0 * math.abs(p - 0.5) - 1.0
  elseif wave_kind == "sine" then
    return math.sin(2.0 * math.pi * p)
  end
  return 2.0 * p - 1.0
end

local function sock_idx(sockets, ref)
  if type(sockets) ~= "table" or type(ref) == "boolean" then
    return nil
  end
  if type(ref) == "number" then
    local i = math.floor(ref)
    if i >= 0 and i < #sockets then return i end
    return nil
  end
  if type(ref) == "string" then
    for i = 1, #sockets do
      local s = sockets[i]
      local name = (type(s) == "table") and s.name or tostring(s)
      if name == ref then return i - 1 end
    end
    local n = tonumber(ref)
    if n then
      local i = math.floor(n)
      if i >= 0 and i < #sockets then return i end
    end
  end
  return nil
end

local function node_val(node, name, default)
  local ins = node.inputs
  if type(ins) ~= "table" then return default end
  for i = 1, #ins do
    local s = ins[i]
    if type(s) == "table" and s.name == name and s.value ~= nil then
      return tonumber(s.value) or default
    end
  end
  return default
end

local function node_role(node)
  local key = tostring(node.key or ""):lower()
  local title = tostring(node.title or ""):lower()
  if title:find("osc", 1, true) or key:sub(1, 3) == "osc" then return "osc" end
  if title:find("lfo", 1, true) or key:sub(1, 3) == "lfo" then return "lfo" end
  if title:find("noise", 1, true) or key:sub(1, 5) == "noise" then return "noise" end
  if title:find("mix", 1, true) or key:sub(1, 3) == "mix" then return "mix" end
  if title:find("filter", 1, true) or key:sub(1, 6) == "filter" then return "filter" end
  if title:find("env", 1, true) or key:sub(1, 3) == "env" then return "env" end
  if title:find("vca", 1, true) or key:sub(1, 3) == "vca" then return "vca" end
  if title:find("wavefolder", 1, true) or key:sub(1, 10) == "wavefolder" then return "wavefolder" end
  if title:find("delay", 1, true) or key:sub(1, 5) == "delay" then return "delay" end
  if title:find("reverb", 1, true) or key:sub(1, 6) == "reverb" then return "reverb" end
  if node.kind == "output" or key == "out" then return "out" end
  return "pass"
end

local function build_incoming(nodes, links)
  local by_key = {}
  if type(nodes) == "table" then
    for i = 1, #nodes do
      local n = nodes[i]
      if type(n) == "table" and n.key then
        by_key[n.key] = n
      end
    end
  end
  local incoming = {}
  if type(links) == "table" then
    for idx = 1, #links do
      local l = links[idx]
      local a, o, b, inp
      if type(l) == "table" then
        if l.from ~= nil then
          a, o, b, inp = l.from, l.out or 0, l.to, l["in"] or 0
        elseif #l >= 4 then
          a, o, b, inp = l[1], l[2], l[3], l[4]
        end
      end
      if a and b and by_key[a] and by_key[b] then
        local oi = sock_idx(by_key[a].outputs or {}, o)
        local ii = sock_idx(by_key[b].inputs or {}, inp)
        if oi ~= nil and ii ~= nil then
          incoming[b .. ":" .. ii] = { a, oi }
        end
      end
    end
  end
  return by_key, incoming
end

local function zeros(n)
  local buf = {}
  for i = 1, n do buf[i] = 0.0 end
  return buf
end

local function eval_graph(freq, dur, data)
  local nodes = app.to_plain(data.nodes or {})
  local links = app.to_plain(data.links or {})
  local by_key, incoming = build_incoming(nodes, links)
  if not by_key["out"] then
    return nil
  end
  local n = math.max(1, math.floor(SAMPLE_RATE * dur))
  local dt = 1.0 / SAMPLE_RATE
  local osc_cfg = app.to_plain(data.osc or {})
  local flt_cfg = app.to_plain(data.filter or {})
  local env_cfg = app.to_plain(data.env or {})
  local cache = {}
  local visiting = {}

  local function eval_node(key)
    if cache[key] then return cache[key] end
    if visiting[key] or not by_key[key] then return { zeros(n) } end
    visiting[key] = true
    local node = by_key[key]
    local role = node_role(node)

    local function get_in(idx)
      local src = incoming[key .. ":" .. idx]
      if not src then return nil end
      local outs = eval_node(src[1])
      return outs[src[2] + 1]
    end

    local res
    if role == "osc" then
      local pitch = node_val(node, "Pitch", 0.0)
      local detune = node_val(node, "Detune", 0.0)
      local wkind, pw, lvl, det
      if key == "osc1" then
        wkind = tostring(osc_cfg.wave or "saw"):lower()
        pw = tonumber(osc_cfg.pw) or 0.5
        lvl = clamp(tonumber(osc_cfg.level) or 0.8, 0.0, 1.0)
        det = tonumber(osc_cfg.detune) or detune
      else
        wkind = (key == "osc2") and "saw" or "square"
        pw, lvl, det = 0.5, 0.75, detune
      end
      local f1 = freq * (2.0 ^ (pitch / 12.0))
      local f2 = f1 * (2.0 ^ (det / 1200.0))
      local ph1, ph2 = 0.0, 0.0
      local buf = {}
      for i = 1, n do
        ph1 = ph1 + f1 * dt
        ph2 = ph2 + f2 * dt
        buf[i] = lvl * (0.55 * osc_sample(wkind, ph1, pw) + 0.45 * osc_sample(wkind, ph2, pw))
      end
      res = { buf }
    elseif role == "lfo" then
      local rate = clamp(node_val(node, "Rate", 0.8), 0.05, 40.0)
      local depth = clamp(node_val(node, "Depth", 0.4), 0.0, 2.0)
      local step = 2.0 * math.pi * rate * dt
      local buf = {}
      for i = 1, n do buf[i] = depth * math.sin((i - 1) * step) end
      res = { buf }
    elseif role == "noise" then
      local lvl = clamp(node_val(node, "Level", 0.35), 0.0, 1.0)
      local seed = 1234567
      local buf = {}
      for i = 1, n do
        seed = (1103515245 * seed + 12345) % 2147483648
        buf[i] = lvl * ((seed / 1073741823.5) - 1.0)
      end
      res = { buf }
    elseif role == "mix" then
      local a, b = get_in(0), get_in(1)
      local bal = clamp(node_val(node, "Balance", 0.5), 0.0, 1.0)
      local buf = {}
      if not a and not b then
        buf = zeros(n)
      elseif not a then
        for i = 1, n do buf[i] = b[i] * bal end
      elseif not b then
        for i = 1, n do buf[i] = a[i] * (1.0 - bal) end
      else
        local ia = 1.0 - bal
        for i = 1, n do buf[i] = a[i] * ia + b[i] * bal end
      end
      res = { buf }
    elseif role == "env" then
      local a, d, s, r
      if key == "env" then
        a = math.max(0.003, tonumber(env_cfg.a) or 0.01)
        d = math.max(0.03, tonumber(env_cfg.d) or 0.3)
        s = clamp(tonumber(env_cfg.s) or 0.35, 0.0, 1.0)
        r = math.max(0.02, tonumber(env_cfg.r) or 0.2)
      else
        a = math.max(0.003, node_val(node, "Attack", 0.01))
        d, s = 0.25, 0.5
        r = math.max(0.02, node_val(node, "Release", 0.4))
      end
      local rel_start = math.max(0.0, dur - r)
      local buf = {}
      for i = 1, n do
        local t = (i - 1) * dt
        if t < a then
          buf[i] = t / a
        elseif t < a + d then
          buf[i] = 1.0 - (1.0 - s) * ((t - a) / d)
        elseif t < rel_start then
          buf[i] = s
        else
          buf[i] = s * math.max(0.0, 1.0 - (t - rel_start) / r)
        end
      end
      res = { buf }
    elseif role == "filter" then
      local sig, mod = get_in(0), get_in(3)
      if not sig then
        res = { zeros(n) }
      else
        local cutoff, reso
        if key == "filter" then
          cutoff = clamp(tonumber(flt_cfg.cutoff) or node_val(node, "Cutoff", 1800.0), 80.0, 8000.0)
          reso = clamp(tonumber(flt_cfg.res) or node_val(node, "Resonance", 0.35), 0.0, 0.95)
        else
          cutoff = clamp(node_val(node, "Cutoff", 1800.0), 80.0, 8000.0)
          reso = clamp(node_val(node, "Resonance", 0.35), 0.0, 0.95)
        end
        local fb = math.min(3.5, reso * 3.2)
        local y1, y2 = 0.0, 0.0
        local buf = {}
        local base_alpha = math.min(0.92, (2.0 * math.pi * cutoff) / (SAMPLE_RATE + 2.0 * math.pi * cutoff))
        if not mod then
          for i = 1, n do
            local x = sig[i] - fb * y2
            y1 = y1 + base_alpha * (x - y1)
            y2 = y2 + base_alpha * (y1 - y2)
            buf[i] = y2
          end
        else
          for i = 1, n do
            local fc = clamp(cutoff * (1.0 + 1.2 * mod[i]), 60.0, 9000.0)
            local alpha = math.min(0.92, (2.0 * math.pi * fc) / (SAMPLE_RATE + 2.0 * math.pi * fc))
            local x = sig[i] - fb * y2
            y1 = y1 + alpha * (x - y1)
            y2 = y2 + alpha * (y1 - y2)
            buf[i] = y2
          end
        end
        res = { buf }
      end
    elseif role == "vca" then
      local sig, gain = get_in(0), get_in(1)
      local buf = {}
      if not sig then
        buf = zeros(n)
      elseif not gain then
        local g = clamp(node_val(node, "Gain", 1.0), 0.0, 2.0)
        for i = 1, n do buf[i] = sig[i] * g end
      else
        for i = 1, n do buf[i] = sig[i] * gain[i] end
      end
      res = { buf }
    elseif role == "wavefolder" then
      local sig = get_in(0)
      if not sig then
        res = { zeros(n) }
      else
        local drive = 1.0 + clamp(node_val(node, "Drive", 0.6), 0.0, 5.0) * 4.0
        local mix = clamp(node_val(node, "Mix", 0.8), 0.0, 1.0)
        local imix = 1.0 - mix
        local buf = {}
        for i = 1, n do buf[i] = mix * math.sin(tanh(sig[i] * drive) * 2.4) + imix * sig[i] end
        res = { buf }
      end
    elseif role == "delay" then
      local sig = get_in(0)
      if not sig then
        res = { zeros(n) }
      else
        local d_samp = clamp(math.floor(clamp(node_val(node, "Time", 0.14), 0.01, 0.8) * SAMPLE_RATE), 1, n)
        local fb = clamp(node_val(node, "Feedback", 0.45), 0.0, 0.85)
        local mix = clamp(node_val(node, "Mix", 0.35), 0.0, 1.0)
        local ring = zeros(d_samp)
        local buf = {}
        local idx = 1
        for i = 1, n do
          local d = ring[idx]
          ring[idx] = sig[i] + d * fb
          idx = (idx % d_samp) + 1
          buf[i] = sig[i] * (1.0 - mix) + d * mix
        end
        res = { buf }
      end
    elseif role == "reverb" then
      local sig = get_in(0)
      if not sig then
        res = { zeros(n) }
      else
        local mix = clamp(node_val(node, "Mix", 0.25), 0.0, 1.0)
        local decay = clamp(node_val(node, "Decay", 2.4), 0.1, 5.0)
        local fb = math.min(0.75, 0.25 + decay * 0.12)
        local d1, d2 = 587, 941
        local r1, r2 = zeros(d1), zeros(d2)
        local i1, i2 = 1, 1
        local imix = 1.0 - mix
        local buf = {}
        for i = 1, n do
          local w = 0.5 * (r1[i1] + r2[i2])
          r1[i1] = sig[i] + r1[i1] * fb
          r2[i2] = sig[i] + r2[i2] * (fb * 0.9)
          i1 = (i1 % d1) + 1
          i2 = (i2 % d2) + 1
          buf[i] = sig[i] * imix + w * mix
        end
        res = { buf }
      end
    elseif role == "out" then
      local left, right = get_in(0), get_in(1)
      if not left and not right then
        res = { zeros(n) }
      elseif not left then
        res = { right }
      elseif not right then
        res = { left }
      else
        local buf = {}
        for i = 1, n do buf[i] = 0.5 * (left[i] + right[i]) end
        res = { buf }
      end
    else
      local sig = (type(node.inputs) == "table" and #node.inputs > 0) and get_in(0) or nil
      res = { sig or zeros(n) }
    end

    visiting[key] = nil
    cache[key] = res
    return res
  end

  local out_buf = eval_node("out")[1]
  local samples = {}
  for i = 1, n do
    samples[i] = math.floor(clamp(out_buf[i], -0.98, 0.98) * 32767)
  end
  return samples
end

local function render_note(freq, dur, data)
  if data.nodes and #data.nodes > 0 then
    local evaluated = eval_graph(freq, dur, data)
    if evaluated then return evaluated end
  end
  local osc = app.to_plain(data.osc or {})
  local flt = app.to_plain(data.filter or {})
  local env = app.to_plain(data.env or {})
  local n = math.max(1, math.floor(SAMPLE_RATE * dur))
  local wave_kind = tostring(osc.wave or "saw"):lower()
  local detune_ratio = 2.0 ^ ((tonumber(osc.detune) or 0.0) / 1200.0)
  local pw = tonumber(osc.pw) or 0.5
  local level = clamp(tonumber(osc.level) or 0.8, 0.05, 1.0)
  local cutoff = clamp(tonumber(flt.cutoff) or 1200.0, 80.0, 8000.0)
  local res = clamp(tonumber(flt.res) or 0.4, 0.0, 0.95)
  local env_amt = tonumber(flt.env) or 0.5
  local a = math.max(0.003, tonumber(env.a) or 0.01)
  local d = math.max(0.03, tonumber(env.d) or 0.3)
  local s = clamp(tonumber(env.s) or 0.35, 0.0, 1.0)
  local r = math.max(0.02, tonumber(env.r) or 0.2)

  local y1, y2 = 0.0, 0.0
  local fb = math.min(3.5, res * 3.2)
  local ph1, ph2 = 0.0, 0.0
  local dt = 1.0 / SAMPLE_RATE
  local rel_start = math.max(0.0, dur - r)
  local out = {}
  for i = 1, n do
    local t = (i - 1) * dt
    local amp
    if t < a then amp = t / a
    elseif t < a + d then amp = 1.0 - (1.0 - s) * ((t - a) / d)
    elseif t < rel_start then amp = s
    else amp = s * math.max(0.0, 1.0 - (t - rel_start) / r) end
    ph1 = ph1 + freq * dt
    ph2 = ph2 + (freq * detune_ratio) * dt
    local raw = 0.55 * osc_sample(wave_kind, ph1, pw) + 0.45 * osc_sample(wave_kind, ph2, pw)
    local fc = math.min(9000.0, cutoff * (0.55 + 1.8 * env_amt * amp))
    local alpha = math.min(0.92, (2.0 * math.pi * fc) / (SAMPLE_RATE + 2.0 * math.pi * fc))
    local x = raw - fb * y2
    y1 = y1 + alpha * (x - y1)
    y2 = y2 + alpha * (y1 - y2)
    out[i] = math.floor(clamp(y2 * amp * level, -0.98, 0.98) * 32767)
  end
  return out
end

-- Pure-Lua 16-bit mono PCM WAV encoder using Lua 5.4 string.pack
local function encode_wav(samples)
  local data_size = #samples * 2
  local header = string.pack(
    "<c4I4c4c4I4I2I2I4I4I2I2c4I4",
    "RIFF", 36 + data_size, "WAVE",
    "fmt ", 16, 1, 1, SAMPLE_RATE, SAMPLE_RATE * 2, 2, 16,
    "data", data_size
  )
  local chunks = { header }
  for i = 1, #samples do
    chunks[i + 1] = string.pack("<i2", samples[i])
  end
  return table.concat(chunks)
end

local function reachable_roles(data)
  local nodes = app.to_plain(data.nodes or {})
  if #nodes == 0 then return nil end
  local by_key, incoming = build_incoming(nodes, app.to_plain(data.links or {}))
  if not by_key["out"] then return {} end
  local seen, roles = {}, {}
  local stack = { "out" }
  while #stack > 0 do
    local k = table.remove(stack)
    if not seen[k] and by_key[k] then
      seen[k] = true
      roles[node_role(by_key[k])] = true
      for edge_key, src in pairs(incoming) do
        local to_k = edge_key:match("^([^:]+):")
        if to_k == k then
          stack[#stack + 1] = src[1]
        end
      end
    end
  end
  return roles
end

local function recompute_spectrum(data)
  local roles = reachable_roles(data)
  if roles ~= nil and not (roles["osc"] or roles["noise"]) then
    local flat = {}
    for i = 1, 16 do flat[i] = 0.03 end
    data.spectrum = flat
    return
  end
  local osc = app.to_plain(data.osc or {})
  local flt = app.to_plain(data.filter or {})
  local wave_kind = tostring(osc.wave or "saw"):lower()
  local cutoff = clamp(tonumber(flt.cutoff) or 1200.0, 100.0, 8000.0)
  local res = clamp(tonumber(flt.res) or 0.5, 0.0, 1.0)
  if roles ~= nil and not roles["filter"] then
    cutoff, res = 8000.0, 0.05
  end
  local norm_cut = clamp(math.log(cutoff / 80.0, 10) / 2.0, 0.1, 0.95)
  local noise_boost = (roles ~= nil and roles["noise"]) and 0.18 or 0.0
  local fold_boost = (roles ~= nil and roles["wavefolder"]) and 0.14 or 0.0
  local bins = {}
  for i = 0, 15 do
    local x = i / 15.0
    local base
    if wave_kind == "sine" then
      base = (i == 0) and 0.95 or ((i == 1) and 0.18 or 0.04)
    elseif wave_kind == "square" then
      base = (i % 2 == 0) and (0.95 / ((i + 1) ^ 0.65)) or 0.12
    elseif wave_kind == "tri" then
      base = 0.95 / ((i + 1) ^ 1.15)
    else
      base = 0.95 / ((i + 1) ^ 0.55)
    end
    base = math.min(1.0, base + noise_boost + ((i > 1) and fold_boost or 0.0))
    local lpf = 1.0 / (1.0 + (math.max(0.0, (x - norm_cut) * 6.0) ^ 2))
    local peak = res * 0.45 * math.exp(-((x - norm_cut) ^ 2) / 0.012)
    local v = clamp(base * lpf + peak, 0.03, 1.0)
    bins[i + 1] = math.floor(v * 1000 + 0.5) / 1000
  end
  data.spectrum = bins
end

local function play_pattern(data, root_note, short)
  local bpm = clamp(tonumber(data.bpm) or 128.0, 60.0, 220.0)
  local step_dur = (60.0 / bpm) * 0.5
  local root = NOTE_FREQ[tostring(root_note or "C3"):upper()] or 130.81
  local samples = {}
  if short then
    samples = render_note(root, 0.28, data)
  else
    local ratios = { 0.5, 1.0, 0.75, 1.189, 0.5, 1.5, 0.891, 1.0 }
    for _, r in ipairs(ratios) do
      local note_buf = render_note(root * r, step_dur, data)
      for i = 1, #note_buf do
        samples[#samples + 1] = note_buf[i]
      end
    end
  end
  app.audio.play_wav(encode_wav(samples))
end

local function shallow_copy(t)
  local out = {}
  for k, v in pairs(t) do out[k] = v end
  return out
end

app.on("add_node", function(ctx, data)
  local kind_name = tostring(ctx.item or "Oscillator")
  local tpl = NODE_TEMPLATES[kind_name] or NODE_TEMPLATES.Oscillator
  local nodes = app.to_plain(data.nodes or {})
  local used = {}
  for i = 1, #nodes do used[nodes[i].key] = true end
  local idx = 1
  while used[tpl.prefix .. "_" .. idx] do idx = idx + 1 end
  local key = tpl.prefix .. "_" .. idx
  local count = #nodes
  local ins, outs = {}, {}
  for i, s in ipairs(tpl.inputs) do ins[i] = shallow_copy(s) end
  for i, s in ipairs(tpl.outputs) do outs[i] = shallow_copy(s) end
  nodes[#nodes + 1] = {
    key = key,
    title = (idx > 1) and (tpl.title .. " " .. idx) or tpl.title,
    kind = tpl.kind,
    location = { 140 + (count % 5) * 70, 60 + (count % 4) * 65 },
    width = tpl.width,
    inputs = ins,
    outputs = outs,
  }
  data.nodes = nodes
  recompute_spectrum(data)
  app.log("added node " .. key)
end)

app.on("patch_changed", function(ctx, data)
  local doomed = {}
  if type(ctx.delete) == "table" then
    for _, k in ipairs(ctx.delete) do doomed[k] = true end
  end
  if next(doomed) and type(data.nodes) == "table" then
    local kept = {}
    for _, n in ipairs(app.to_plain(data.nodes)) do
      if not doomed[n.key] then kept[#kept + 1] = n end
    end
    data.nodes = kept
  end
  local links = (type(ctx.links) == "table") and ctx.links or app.to_plain(data.links or {})
  if next(doomed) then
    local kept = {}
    for _, l in ipairs(links) do
      local a = (l.from ~= nil) and l.from or l[1]
      local b = (l.to ~= nil) and l.to or l[3]
      if not doomed[a] and not doomed[b] then kept[#kept + 1] = l end
    end
    links = kept
  end
  data.links = links
  recompute_spectrum(data)
end)

app.on("osc_wave", function(ctx, data)
  local wave_kind = ctx.wave or ctx.value
  if wave_kind then
    local osc = app.to_plain(data.osc or {})
    osc.wave = wave_kind
    data.osc = osc
  end
  recompute_spectrum(data)
  play_pattern(data, "C3", true)
end)

app.on("note_on", function(ctx, data)
  local note = ctx.note or "C3"
  if ctx.bpm ~= nil then
    data.bpm = tonumber(ctx.bpm) or data.bpm
  end
  recompute_spectrum(data)
  play_pattern(data, note, false)
  app.log("played pattern (" .. tostring(note) .. ")")
end)

app.on("preset", function(_, data)
  local idx = (math.floor(tonumber(data._preset_idx) or 0) % #PRESETS) + 1
  local p = PRESETS[idx]
  data._preset_idx = idx % #PRESETS
  data.osc = shallow_copy(p.osc)
  data.filter = shallow_copy(p.filter)
  data.env = shallow_copy(p.env)
  data.bpm = p.bpm
  recompute_spectrum(data)
  play_pattern(data, "C3", true)
  app.log("loaded preset: " .. p.name)
end)

app.run()
