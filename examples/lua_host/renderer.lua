-- Copyright 2026 posttool
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Native BUI Lua adapter layer covering all 48 A2UI x BUI catalog components
-- using BUI's Lua binding (`require("bui")`), with zero Python.

local bui = require("bui")

local Renderer = {}
Renderer.__index = Renderer

local SPACING = {
  none = 0,
  small = 4,
  normal = 8,
  large = 14,
}

local NODE_CLASS_COLORS = {
  input     = { 0.51, 0.20, 0.25, 1.0 },
  output    = { 0.30, 0.14, 0.16, 1.0 },
  shader    = { 0.17, 0.40, 0.20, 1.0 },
  texture   = { 0.47, 0.28, 0.16, 1.0 },
  color     = { 0.49, 0.43, 0.17, 1.0 },
  vector    = { 0.24, 0.24, 0.49, 1.0 },
  converter = { 0.14, 0.38, 0.48, 1.0 },
  filter    = { 0.33, 0.24, 0.42, 1.0 },
  geometry  = { 0.00, 0.44, 0.38, 1.0 },
  layout    = { 0.28, 0.28, 0.28, 1.0 },
}

local function parse_rgba(c, fallback)
  if type(c) == "table" then
    if type(c[1]) == "number" then
      return { c[1], c[2] or 0, c[3] or 0, c[4] or 1.0 }
    end
    if c.r ~= nil then
      return { tonumber(c.r) or 0, tonumber(c.g) or 0, tonumber(c.b) or 0, tonumber(c.a) or 1.0 }
    end
  elseif type(c) == "string" then
    local hex = c:gsub("^#", "")
    if #hex == 6 or #hex == 8 then
      local r = tonumber(hex:sub(1, 2), 16) / 255.0
      local g = tonumber(hex:sub(3, 4), 16) / 255.0
      local b = tonumber(hex:sub(5, 6), 16) / 255.0
      local a = (#hex == 8) and (tonumber(hex:sub(7, 8), 16) / 255.0) or 1.0
      return { r, g, b, a }
    end
  end
  return fallback or { 0.31, 0.31, 0.31, 1.0 }
end

local function option_labels_and_values(opts)
  local labels, values = {}, {}
  if type(opts) ~= "table" then
    return labels, values
  end
  for i = 1, #opts do
    local o = opts[i]
    if type(o) == "table" then
      labels[i] = tostring(o.label or o.text or o.name or o.value or "")
      values[i] = (o.value ~= nil) and o.value or labels[i]
    else
      labels[i] = tostring(o)
      values[i] = o
    end
  end
  return labels, values
end

local function find_value_index(values, target)
  for i = 1, #values do
    if values[i] == target or tostring(values[i]) == tostring(target) then
      return i - 1 -- 0-based for BUI
    end
  end
  return 0
end

local function set_icon(node, icon_name)
  if type(icon_name) == "string" and icon_name ~= "" and bui.icon_id then
    local ok, id = pcall(bui.icon_id, icon_name)
    if ok and id and id > 0 then
      pcall(function() node:set("icon", id) end)
    end
  end
end

local function read_text_widget(w)
  local ok_t, t = pcall(function() return w:get("text") end)
  if ok_t and type(t) == "string" then
    return t
  end
  return tostring(w:get("value") or "")
end

local function encode_node_sockets(outputs, inputs)
  local items = {}
  if type(outputs) == "table" then
    for _, o in ipairs(outputs) do
      if type(o) == "table" then
        items[#items + 1] = string.format("o|%s|%s",
          tostring(o.name or "Out"), tostring(o.type or "float"))
      else
        items[#items + 1] = string.format("o|%s|float", tostring(o))
      end
    end
  end
  if type(inputs) == "table" then
    for _, inp in ipairs(inputs) do
      if type(inp) == "table" then
        local stype = tostring(inp.type or "float")
        local val_str = ""
        if inp.value ~= nil then
          if stype == "int" then
            val_str = tostring(math.floor(tonumber(inp.value) or 0))
          elseif type(inp.value) == "number" then
            val_str = string.format("%.3f", inp.value)
          end
        end
        items[#items + 1] = string.format("i|%s|%s|%s",
          tostring(inp.name or "In"), stype, val_str)
      else
        items[#items + 1] = string.format("i|%s|float|", tostring(inp))
      end
    end
  end
  return items
end

local function socket_index(sockets, ref)
  if type(ref) == "number" then
    return math.floor(ref)
  end
  if type(ref) == "string" then
    if type(sockets) == "table" then
      for i, s in ipairs(sockets) do
        local name = (type(s) == "table") and s.name or tostring(s)
        if name == ref then
          return i - 1
        end
      end
    end
    local n = tonumber(ref)
    if n then
      return math.floor(n)
    end
  end
  return 0
end

function Renderer.new(core, opts)
  opts = opts or {}
  return setmetatable({
    core = core,
    on_action = opts.on_action or function() end,
    on_data_change = opts.on_data_change or function() end,
    _tab_state = {},
  }, Renderer)
end

function Renderer:_emit_action(surface_id, comp, scope, extra_ctx)
  local act = comp.action
  if type(act) ~= "table" or type(act.event) ~= "table" then
    return
  end
  local ev = act.event
  local ctx = self.core:resolve_context(surface_id, ev.context, scope)
  if type(extra_ctx) == "table" then
    for k, v in pairs(extra_ctx) do
      if ctx[k] == nil then
        ctx[k] = v
      end
    end
  end
  self.on_action({
    version = "1.0",
    action = {
      name = ev.name,
      surfaceId = surface_id,
      sourceComponentId = comp.id,
      context = ctx,
    },
  })
end

function Renderer:_bind_two_way(surface_id, comp, prop_key, scope, value)
  local ptr = self.core:resolve_path(comp[prop_key], scope)
  if ptr then
    self.core:set_at(surface_id, ptr, value)
    self.on_data_change(surface_id, ptr, value)
  end
end

function Renderer:_build_children(surface_id, container, children_spec, scope)
  local list = self.core:resolve_children(surface_id, children_spec, scope)
  for _, entry in ipairs(list) do
    local child_node = self:_build_node(surface_id, entry.id, entry.scope)
    if child_node then
      container:add(child_node)
    end
  end
end

function Renderer:_build_menu_items(surface_id, comp, scope, items)
  local out = {}
  if type(items) ~= "table" then
    return out
  end
  for _, item in ipairs(items) do
    if type(item) == "string" then
      if item == "-" or item == "---" then
        out[#out + 1] = { text = "-" }
      else
        local label = item
        out[#out + 1] = {
          text = label,
          fn = function()
            self:_emit_action(surface_id, comp, scope, { item = label })
          end,
        }
      end
    elseif type(item) == "table" then
      if item.separator or item.divider or item.label == "-" or item.text == "-" then
        out[#out + 1] = { text = "-" }
      else
        local label = tostring(item.label or item.text or item.title or "")
        local entry = { text = label }
        if item.icon and bui.icon_id then
          local ok, id = pcall(bui.icon_id, item.icon)
          if ok and id and id > 0 then
            entry.icon = id
          end
        end
        if type(item.items) == "table" and #item.items > 0 then
          entry.sub = self:_build_menu_items(surface_id, comp, scope, item.items)
        else
          entry.fn = function()
            if item.action and item.action.event then
              self:_emit_action(surface_id, { id = comp.id, action = item.action }, scope, { item = label })
            else
              self:_emit_action(surface_id, comp, scope, { item = item.value or label })
            end
          end
        end
        out[#out + 1] = entry
      end
    end
  end
  return out
end

function Renderer:_build_node(surface_id, comp_id, scope)
  local surface = self.core.surfaces[surface_id]
  if not surface then
    return nil
  end
  local comp = surface.components[comp_id]
  if not comp then
    return nil
  end

  local kind = comp.component
  local function val(k, default)
    local v = self.core:resolve_value(surface_id, comp[k], scope)
    if v == nil then
      return default
    end
    return v
  end

  -- ── 1. Layout containers ──────────────────────────────────────────────
  if kind == "Column" or kind == "Row" or kind == "Box" or kind == "Panel" or kind == "ScrollView" then
    local map = {
      Column = "column",
      Row = "row",
      Box = "box",
      Panel = "panel",
      ScrollView = "scroll",
    }
    local node = bui.Node(map[kind])
    local target = node
    if kind == "Panel" then
      node:set("text", tostring(val("title", "")))
      set_icon(node, val("icon", nil))
      if comp.collapsed ~= nil then
        pcall(function() node:set("collapsed", val("collapsed", false) and 1 or 0) end)
      end
      -- BUI Panel's child(0) is the collapsible body container; direct adds go in the header.
      if node:child_count() > 0 then
        target = node:child(0)
      end
    end
    local sp = SPACING[val("spacing", "normal")]
    if sp ~= nil then
      pcall(function() target:set("spacing", sp) end)
    end
    if comp.padding ~= nil then
      pcall(function() target:set("padding", tonumber(val("padding", 0)) or 0) end)
    end
    if comp.children then
      self:_build_children(surface_id, target, comp.children, scope)
    elseif comp.child then
      local child_node = self:_build_node(surface_id, comp.child, scope)
      if child_node then
        target:add(child_node)
      end
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Grid" then
    local node = bui.Node("grid")
    local cols = tonumber(val("columns", 2)) or 2
    pcall(function() node:set("columns", math.max(1, math.floor(cols))) end)
    local sp = SPACING[val("spacing", "small")]
    if sp ~= nil then
      pcall(function() node:set("spacing", sp) end)
    end
    if comp.children then
      self:_build_children(surface_id, node, comp.children, scope)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Split" then
    local orient = val("orientation", "horizontal")
    local node = bui.Node(orient == "vertical" and "column" or "row")
    pcall(function() node:set("spacing", 6) end)
    if comp.first then
      local n1 = self:_build_node(surface_id, comp.first, scope)
      if n1 then node:add(n1) end
    end
    if comp.second then
      local n2 = self:_build_node(surface_id, comp.second, scope)
      if n2 then node:add(n2) end
    end
    if comp.children then
      self:_build_children(surface_id, node, comp.children, scope)
    end
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  if kind == "Tabs" or kind == "SideTabs" then
    local tabs_spec = val("tabs", {})
    local labels = {}
    local child_ids = {}
    if type(tabs_spec) == "table" then
      for i, t in ipairs(tabs_spec) do
        if type(t) == "table" then
          labels[i] = tostring(t.label or t.title or ("Tab " .. i))
          child_ids[i] = t.child
        else
          labels[i] = tostring(t)
        end
      end
    end
    local wrap = bui.Node(kind == "SideTabs" and "row" or "column")
    local tab_bar = bui.Node(kind == "SideTabs" and "sidetabs" or "tabs")
    if #labels > 0 then
      pcall(function() tab_bar:set_strs("items", labels) end)
    end
    local active_idx = tonumber(val("active", self._tab_state[comp.id] or 0)) or 0
    pcall(function() tab_bar:set("value", active_idx) end)
    tab_bar:on(bui.EV_CHANGE, function(w)
      local idx = math.floor(tonumber(w:get("value")) or 0)
      self._tab_state[comp.id] = idx
      self:_bind_two_way(surface_id, comp, "active", scope, idx)
      self:_emit_action(surface_id, comp, scope, { active = idx, tab = labels[idx + 1] })
    end)
    tab_bar:geom(bui.GEOM_PACK, { fill = 1 })
    wrap:add(tab_bar)
    local active_child = child_ids[active_idx + 1]
    if active_child then
      local body = self:_build_node(surface_id, active_child, scope)
      if body then wrap:add(body) end
    end
    wrap:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return wrap
  end

  if kind == "Area" then
    local area_col = bui.Node("column")
    pcall(function() area_col:set("spacing", 4) end)
    if comp.header then
      local h = self:_build_node(surface_id, comp.header, scope)
      if h then area_col:add(h) end
    end
    local mid = bui.Node("row")
    pcall(function() mid:set("spacing", 6) end)
    if comp.body then
      local b = self:_build_node(surface_id, comp.body, scope)
      if b then mid:add(b) end
    elseif comp.child then
      local b = self:_build_node(surface_id, comp.child, scope)
      if b then mid:add(b) end
    end
    if comp.sidebar then
      local sb = self:_build_node(surface_id, comp.sidebar, scope)
      if sb then mid:add(sb) end
    end
    mid:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    area_col:add(mid)
    area_col:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return area_col
  end

  if kind == "Separator" then
    local node = bui.Node("separator")
    node:geom(bui.GEOM_PACK, { fill = 1, pady0 = 4 })
    return node
  end

  if kind == "Spacer" then
    local node = bui.Node("frame")
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  -- ── 2. Display & feedback ─────────────────────────────────────────────
  if kind == "Label" then
    local node = bui.Node("label")
    node:set("text", tostring(val("text", "")))
    set_icon(node, val("icon", nil))
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "ProgressBar" then
    local node = bui.Node("progress")
    node:set("factor", tonumber(val("value", 0)) or 0)
    if comp.text ~= nil or comp.label ~= nil then
      pcall(function() node:set("text", tostring(val("text", val("label", "")))) end)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Image" then
    local node = bui.Node("image")
    local src = tostring(val("url", val("source", "")))
    if src ~= "" then
      pcall(function() node:set("source", src) end)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Video" then
    local node = bui.Node("label")
    node:set("text", "[Video: " .. tostring(val("url", comp.id)) .. "]")
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  -- ── 3. Buttons & menus ────────────────────────────────────────────────
  if kind == "Button" or kind == "IconButton" then
    local node = bui.Node("button")
    if kind == "Button" then
      node:set("text", tostring(val("text", val("label", ""))))
    else
      node:set("text", "")
    end
    set_icon(node, val("icon", nil))
    node:on(bui.EV_CLICK, function()
      self:_emit_action(surface_id, comp, scope)
    end)
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Toggle" or kind == "ToggleButton" then
    local node = bui.Node("toggle")
    node:set("text", tostring(val("label", val("text", ""))))
    set_icon(node, val("icon", nil))
    node:set("value", val("value", false) and 1 or 0)
    node:on(bui.EV_CHANGE, function(w)
      local next_val = (w:get("value") == 1 or w:get("value") == true)
      self:_bind_two_way(surface_id, comp, "value", scope, next_val)
      self:_emit_action(surface_id, comp, scope, { value = next_val })
    end)
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Popover" then
    local node = bui.Node("popover")
    node:set("text", tostring(val("text", val("label", "Popover"))))
    set_icon(node, val("icon", nil))
    if comp.child then
      local body = self:_build_node(surface_id, comp.child, scope)
      if body then node:add(body) end
    elseif comp.children then
      self:_build_children(surface_id, node, comp.children, scope)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "MenuButton" then
    local node = bui.Node("menubutton")
    node:set("text", tostring(val("text", val("label", "Menu"))))
    set_icon(node, val("icon", nil))
    local items = val("items", {})
    if type(items) == "table" and #items > 0 then
      local built = self:_build_menu_items(surface_id, comp, scope, items)
      pcall(function() node:set_menus(built) end)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "MenuBar" then
    local node = bui.Node("menubar")
    local menus = val("menus", val("items", {}))
    if type(menus) == "table" and #menus > 0 then
      local built = self:_build_menu_items(surface_id, comp, scope, menus)
      pcall(function() node:set_menus(built) end)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "MenuItem" then
    local node = bui.Node("button")
    local lbl = tostring(val("label", val("text", "")))
    local sc = val("shortcut", nil)
    node:set("text", sc and (lbl .. "  " .. tostring(sc)) or lbl)
    set_icon(node, val("icon", nil))
    node:on(bui.EV_CLICK, function()
      self:_emit_action(surface_id, comp, scope, { item = lbl })
    end)
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "PieMenu" then
    local row = bui.Node("row")
    pcall(function() row:set("spacing", 4) end)
    local items = val("items", {})
    if type(items) == "table" then
      for _, it in ipairs(items) do
        local lbl = (type(it) == "table") and tostring(it.label or it.text or "") or tostring(it)
        local b = bui.Node("button")
        b:set("text", lbl)
        b:on(bui.EV_CLICK, function()
          self:_emit_action(surface_id, comp, scope, { item = lbl })
        end)
        b:geom(bui.GEOM_PACK, { fill = 1 })
        row:add(b)
      end
    end
    row:geom(bui.GEOM_PACK, { fill = 1 })
    return row
  end

  -- ── 4. Values & inputs ────────────────────────────────────────────────
  if kind == "Checkbox" then
    local node = bui.Node("checkbox")
    node:set("label", tostring(val("label", "")))
    node:set("value", val("value", false) and 1 or 0)
    node:on(bui.EV_CHANGE, function(w)
      local next_val = (w:get("value") == 1 or w:get("value") == true)
      self:_bind_two_way(surface_id, comp, "value", scope, next_val)
      self:_emit_action(surface_id, comp, scope, { done = next_val, value = next_val })
    end)
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Decorator" then
    local node = bui.Node("decorator")
    if comp.state ~= nil then
      pcall(function() node:set("value", val("state", "none") ~= "none" and 1 or 0) end)
    end
    node:on(bui.EV_CLICK, function()
      self:_emit_action(surface_id, comp, scope)
    end)
    return node
  end

  if kind == "NumberSlider" or kind == "NumberField" then
    local node = bui.Node(kind == "NumberSlider" and "slider" or "number")
    if comp.label then
      pcall(function() node:set("label", tostring(val("label", ""))) end)
    end
    if comp.min ~= nil then
      pcall(function() node:set("min", tonumber(val("min", 0))) end)
    end
    if comp.max ~= nil then
      pcall(function() node:set("max", tonumber(val("max", 1))) end)
    end
    if comp.step ~= nil then
      pcall(function() node:set("step", tonumber(val("step", 0.1))) end)
    end
    node:set("value", tonumber(val("value", 0)) or 0)
    node:on(bui.EV_CHANGE, function(w)
      local next_val = tonumber(w:get("value")) or 0
      self:_bind_two_way(surface_id, comp, "value", scope, next_val)
      self:_emit_action(surface_id, comp, scope, { value = next_val })
    end)
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "VectorField" then
    local axes = val("axes", { "X", "Y", "Z" })
    local cur = val("value", { 0, 0, 0 })
    if type(cur) ~= "table" then cur = { 0, 0, 0 } end
    local col = bui.Node("column")
    pcall(function() col:set("spacing", 2) end)
    if comp.label then
      local lbl = bui.Node("label")
      lbl:set("text", tostring(val("label", "")))
      lbl:geom(bui.GEOM_PACK, { fill = 1 })
      col:add(lbl)
    end
    for i = 1, math.max(#cur, #axes) do
      local f = bui.Node("number")
      pcall(function() f:set("label", tostring(axes[i] or i)) end)
      f:set("value", tonumber(cur[i]) or 0)
      local idx = i
      f:on(bui.EV_CHANGE, function(w)
        local copy = {}
        for j = 1, math.max(#cur, idx) do copy[j] = tonumber(cur[j]) or 0 end
        copy[idx] = tonumber(w:get("value")) or 0
        cur = copy
        self:_bind_two_way(surface_id, comp, "value", scope, copy)
        self:_emit_action(surface_id, comp, scope, { value = copy })
      end)
      f:geom(bui.GEOM_PACK, { fill = 1 })
      col:add(f)
    end
    col:geom(bui.GEOM_PACK, { fill = 1 })
    return col
  end

  if kind == "TextField" or kind == "TextArea" or kind == "SearchField" or kind == "HotkeyField" then
    local map = {
      TextField = "text",
      TextArea = "textarea",
      SearchField = "search",
      HotkeyField = "hotkey",
    }
    local node = bui.Node(map[kind])
    node:set("value", tostring(val("value", "")))
    if comp.placeholder then
      pcall(function() node:set("placeholder", tostring(val("placeholder", ""))) end)
    end
    node:on(bui.EV_CHANGE, function(w)
      local next_val = read_text_widget(w)
      self:_bind_two_way(surface_id, comp, "value", scope, next_val)
    end)
    if bui.EV_SUBMIT then
      node:on(bui.EV_SUBMIT, function(w)
        local next_val = read_text_widget(w)
        self:_bind_two_way(surface_id, comp, "value", scope, next_val)
        self:_emit_action(surface_id, comp, scope, { value = next_val })
      end)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  -- ── 5. Choice & selectors ─────────────────────────────────────────────
  if kind == "Dropdown" or kind == "EnumRow" then
    local node = bui.Node(kind == "EnumRow" and "enum" or "dropdown")
    local labels, values = option_labels_and_values(val("items", val("options", {})))
    if #labels > 0 then
      pcall(function() node:set_strs("items", labels) end)
    end
    local cur = val("value", values[1])
    pcall(function() node:set("value", find_value_index(values, cur)) end)
    node:on(bui.EV_CHANGE, function(w)
      local idx = math.floor(tonumber(w:get("value")) or 0)
      local chosen = values[idx + 1] or labels[idx + 1] or ""
      self:_bind_two_way(surface_id, comp, "value", scope, chosen)
      self:_emit_action(surface_id, comp, scope, { value = chosen, wave = chosen })
    end)
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "ColorSwatch" then
    local node = bui.Node("swatch")
    pcall(function() node:set("color", parse_rgba(val("value", val("color", "#4f80c0")))) end)
    node:on(bui.EV_CHANGE, function(w)
      local c = w:get("color")
      self:_bind_two_way(surface_id, comp, "value", scope, c)
      self:_emit_action(surface_id, comp, scope, { value = c })
    end)
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "IDSelector" then
    local row = bui.Node("row")
    pcall(function() row:set("spacing", 2) end)
    local dd = bui.Node("dropdown")
    local labels, values = option_labels_and_values(val("items", val("options", {})))
    if #labels > 0 then
      pcall(function() dd:set_strs("items", labels) end)
    end
    local cur = val("value", values[1])
    pcall(function() dd:set("value", find_value_index(values, cur)) end)
    dd:on(bui.EV_CHANGE, function(w)
      local idx = math.floor(tonumber(w:get("value")) or 0)
      local chosen = values[idx + 1] or labels[idx + 1] or ""
      self:_bind_two_way(surface_id, comp, "value", scope, chosen)
      self:_emit_action(surface_id, comp, scope, { value = chosen })
    end)
    dd:geom(bui.GEOM_PACK, { expand = 1, fill = 1 })
    row:add(dd)
    row:geom(bui.GEOM_PACK, { fill = 1 })
    return row
  end

  if kind == "PathField" then
    local row = bui.Node("row")
    pcall(function() row:set("spacing", 2) end)
    local field = bui.Node("text")
    field:set("value", tostring(val("value", "")))
    field:on(bui.EV_CHANGE, function(w)
      self:_bind_two_way(surface_id, comp, "value", scope, read_text_widget(w))
    end)
    field:geom(bui.GEOM_PACK, { expand = 1, fill = 1 })
    row:add(field)
    local btn = bui.Node("button")
    btn:set("text", "")
    set_icon(btn, "FILE_FOLDER")
    btn:on(bui.EV_CLICK, function()
      self:_emit_action(surface_id, comp, scope, { value = read_text_widget(field) })
    end)
    row:add(btn)
    row:geom(bui.GEOM_PACK, { fill = 1 })
    return row
  end

  -- ── 6. Views & files ──────────────────────────────────────────────────
  if kind == "ListView" then
    local node = bui.Node("list")
    local raw_items = val("items", {})
    local labels = {}
    if type(raw_items) == "table" then
      for i, it in ipairs(raw_items) do
        labels[i] = (type(it) == "table") and tostring(it.label or it.name or it.title or i) or tostring(it)
      end
    end
    pcall(function() node:set_strs("items", labels) end)
    if comp.rows then
      pcall(function() node:set("rows", tonumber(val("rows", 5))) end)
    end
    if comp.selected ~= nil then
      pcall(function() node:set("value", tonumber(val("selected", 0)) or 0) end)
    end
    node:on(bui.EV_CHANGE, function(w)
      local idx = math.floor(tonumber(w:get("value")) or 0)
      self:_bind_two_way(surface_id, comp, "selected", scope, idx)
      self:_emit_action(surface_id, comp, scope, { selected = idx })
    end)
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  if kind == "TreeView" then
    local node = bui.Node("tree")
    local function build_items(list)
      local roots = {}
      if type(list) ~= "table" then return roots end
      for _, it in ipairs(list) do
        if type(it) == "table" and bui.TreeItem then
          local ti = bui.TreeItem(tostring(it.label or it.name or ""))
          if type(it.children) == "table" then
            for _, child_ti in ipairs(build_items(it.children)) do
              ti:add(child_ti)
            end
          end
          roots[#roots + 1] = ti
        end
      end
      return roots
    end
    local roots = build_items(val("items", {}))
    if #roots > 0 then
      pcall(function() node:set_roots(roots) end)
    end
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  if kind == "GridView" then
    local node = bui.Node("gridview")
    local raw_items = val("items", {})
    local labels = {}
    if type(raw_items) == "table" then
      for i, it in ipairs(raw_items) do
        labels[i] = (type(it) == "table") and tostring(it.label or it.name or i) or tostring(it)
      end
    end
    pcall(function() node:set_strs("items", labels) end)
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  if kind == "FileBrowser" then
    local node = bui.Node("filebrowser")
    local dir = val("directory", ".")
    if type(dir) == "string" and dir ~= "" then
      pcall(function() node:set("directory", dir) end)
    end
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  -- ── 7. Editors & nodes ────────────────────────────────────────────────
  if kind == "ColorRamp" then
    local node = bui.Node("ramp")
    local stops = val("stops", {})
    local encoded = {}
    if type(stops) == "table" then
      for i, s in ipairs(stops) do
        if type(s) == "table" then
          local pos = tonumber(s.pos or s.position or s[1]) or 0
          local rgba = parse_rgba(s.color or { s[2], s[3], s[4], s[5] })
          encoded[i] = { pos, rgba[1], rgba[2], rgba[3], rgba[4] }
        end
      end
    end
    if #encoded >= 2 then
      pcall(function() node:ramp_set(encoded) end)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "CurveMapping" then
    local node = bui.Node("curve")
    local pts = val("points", {})
    if type(pts) == "table" and #pts >= 2 then
      local pairs_xy = {}
      for i, pt in ipairs(pts) do
        if type(pt) == "table" then
          pairs_xy[i] = { tonumber(pt.x or pt[1]) or 0, tonumber(pt.y or pt[2]) or 0 }
        end
      end
      pcall(function() node:curve_set(0, pairs_xy) end)
    end
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  if kind == "NormalBall" then
    local node = bui.Node("normal")
    local v = val("value", { 0, 0, 1 })
    if type(v) == "table" then
      pcall(function() node:set("color", { tonumber(v[1]) or 0, tonumber(v[2]) or 0, tonumber(v[3]) or 1, 1.0 }) end)
    end
    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  if kind == "Histogram" then
    local node = bui.Node("histogram")
    local raw_bins = val("bins", nil)
    if type(raw_bins) == "table" and #raw_bins > 0 then
      local bins = {}
      for i = 1, #raw_bins do
        bins[i] = tonumber(raw_bins[i]) or 0
      end
      pcall(function() node:set_histogram(bins, 1) end)
    else
      local r = val("r", nil)
      local g = val("g", nil)
      local b = val("b", nil)
      if type(r) == "table" and #r > 0 then
        local interleaved = {}
        for i = 1, #r do
          interleaved[#interleaved + 1] = tonumber(r[i]) or 0
          interleaved[#interleaved + 1] = (type(g) == "table" and tonumber(g[i])) or 0
          interleaved[#interleaved + 1] = (type(b) == "table" and tonumber(b[i])) or 0
        end
        pcall(function() node:set_histogram(interleaved, 3) end)
      end
    end
    node:geom(bui.GEOM_PACK, { expand = 1, fill = 3 })
    return node
  end

  if kind == "Node" then
    local node = bui.Node("graphnode")
    local title = tostring(val("title", "Node"))
    local nkind = tostring(val("kind", "converter"))
    local loc = val("location", { 0, 0 })
    local w = tonumber(val("width", 7)) or 7
    -- Catalog widths are in grid units (~20px) when small, or pixels when > 30
    local nwidth = (w <= 30) and (w * 20.0) or w
    node:set("label", title)
    pcall(function() node:set("color", parse_rgba(val("color", nil), NODE_CLASS_COLORS[nkind])) end)
    if type(loc) == "table" then
      pcall(function() node:set("nx", tonumber(loc[1]) or 0) end)
      pcall(function() node:set("ny", tonumber(loc[2]) or 0) end)
    end
    pcall(function() node:set("nwidth", nwidth) end)
    if val("collapsed", false) then
      pcall(function() node:set("collapsed", 1) end)
    end
    local items = encode_node_sockets(val("outputs", {}), val("inputs", {}))
    if #items > 0 then
      pcall(function() node:set_strs("items", items) end)
    end
    return node
  end

  if kind == "NodeEditor" then
    local node = bui.Node("nodeeditor")
    local height = tonumber(val("height", 16)) or 16
    pcall(function() node:set("height", height) end)

    local child_entries = self.core:resolve_children(surface_id, comp.children, scope)
    local key_to_idx = {}
    local idx_to_meta = {}
    for idx, entry in ipairs(child_entries) do
      local child_comp = surface.components[entry.id]
      local gnode = self:_build_node(surface_id, entry.id, entry.scope)
      if gnode then
        node:add(gnode)
        local nkey = child_comp and self.core:resolve_value(surface_id, child_comp.key, entry.scope) or entry.id
        local n_in = child_comp and self.core:resolve_value(surface_id, child_comp.inputs, entry.scope) or {}
        local n_out = child_comp and self.core:resolve_value(surface_id, child_comp.outputs, entry.scope) or {}
        key_to_idx[tostring(nkey)] = idx - 1 -- 0-based for BUI kit
        idx_to_meta[idx - 1] = { key = tostring(nkey), inputs = n_in, outputs = n_out }
      end
    end

    local raw_links = val("links", {})
    if type(raw_links) == "table" and #raw_links > 0 then
      local encoded = {}
      for _, lnk in ipairs(raw_links) do
        local a_key, o_ref, b_key, i_ref
        if type(lnk) == "table" and lnk.from ~= nil then
          a_key, o_ref, b_key, i_ref = lnk.from, lnk.out or 0, lnk.to, lnk["in"] or 0
        elseif type(lnk) == "table" and #lnk >= 4 then
          a_key, o_ref, b_key, i_ref = lnk[1], lnk[2], lnk[3], lnk[4]
        end
        local a_idx = key_to_idx[tostring(a_key)]
        local b_idx = key_to_idx[tostring(b_key)]
        if a_idx ~= nil and b_idx ~= nil then
          local o_idx = socket_index(idx_to_meta[a_idx].outputs, o_ref)
          local i_idx = socket_index(idx_to_meta[b_idx].inputs, i_ref)
          encoded[#encoded + 1] = string.format("%d %d %d %d", a_idx, o_idx, b_idx, i_idx)
        end
      end
      if #encoded > 0 then
        pcall(function() node:set_strs("items", encoded) end)
      end
    end

    node:geom(bui.GEOM_PACK, { fill = 1 })
    return node
  end

  -- Fallback placeholder
  local placeholder = bui.Node("label")
  placeholder:set("text", string.format("[%s: %s]", tostring(kind), tostring(comp_id)))
  placeholder:geom(bui.GEOM_PACK, { fill = 1 })
  return placeholder
end

function Renderer:mount(surface_id, host_root)
  for i = host_root:child_count() - 1, 0, -1 do
    host_root:remove(host_root:child(i))
  end
  local root_widget = self:_build_node(surface_id, "root", nil)
  if root_widget then
    host_root:add(root_widget)
  end
  host_root:relayout()
end

return Renderer
