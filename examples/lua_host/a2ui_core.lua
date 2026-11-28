-- Copyright 2026 posttool
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Minimal pure-Lua A2UI v1.0 message processor, JSON Pointer data model,
-- binding resolver, and ChildList template expander (zero Python).

local Core = {}
Core.__index = Core

local function unesc_pointer(seg)
  return (seg:gsub("~1", "/"):gsub("~0", "~"))
end

local function split_pointer(path)
  local parts = {}
  if not path or path == "" or path == "/" then
    return parts
  end
  for seg in path:gmatch("[^/]+") do
    parts[#parts + 1] = unesc_pointer(seg)
  end
  return parts
end

local function is_array_index(seg)
  return type(seg) == "string" and seg:match("^%d+$") ~= nil
end

local function lookup_key(tbl, seg)
  if is_array_index(seg) then
    local idx = tonumber(seg) + 1 -- 0-based JSON Pointer -> 1-based Lua sequence
    if tbl[idx] ~= nil or #tbl > 0 then
      return idx
    end
  end
  return seg
end

local function deep_copy(v)
  if type(v) ~= "table" then
    return v
  end
  local out = {}
  for k, val in pairs(v) do
    out[k] = deep_copy(val)
  end
  return out
end

function Core.new()
  return setmetatable({
    surfaces = {},
    order = {},
  }, Core)
end

function Core:_ensure_surface(surface_id)
  local s = self.surfaces[surface_id]
  if not s then
    s = {
      id = surface_id,
      catalog_id = nil,
      theme = {},
      components = {},
      data = {},
    }
    self.surfaces[surface_id] = s
    self.order[#self.order + 1] = surface_id
  end
  return s
end

function Core:get_at(surface_id, path)
  local s = self.surfaces[surface_id]
  if not s then
    return nil
  end
  local cur = s.data
  for _, seg in ipairs(split_pointer(path)) do
    if type(cur) ~= "table" then
      return nil
    end
    cur = cur[lookup_key(cur, seg)]
  end
  return cur
end

function Core:set_at(surface_id, path, value)
  local s = self:_ensure_surface(surface_id)
  local parts = split_pointer(path)
  if #parts == 0 then
    s.data = (type(value) == "table") and deep_copy(value) or {}
    return
  end
  local cur = s.data
  for i = 1, #parts - 1 do
    local k = lookup_key(cur, parts[i])
    if type(cur[k]) ~= "table" then
      cur[k] = {}
    end
    cur = cur[k]
  end
  local last = lookup_key(cur, parts[#parts])
  cur[last] = deep_copy(value)
end

function Core:process(msg)
  if type(msg) ~= "table" then
    return nil
  end

  if msg.createSurface then
    local cs = msg.createSurface
    local sid = cs.surfaceId or "main"
    local s = self:_ensure_surface(sid)
    s.catalog_id = cs.catalogId
    s.theme = cs.theme or {}
    return sid
  end

  if msg.updateDataModel then
    local ud = msg.updateDataModel
    local sid = ud.surfaceId or "main"
    self:set_at(sid, ud.path or "/", ud.value)
    return sid
  end

  if msg.updateComponents then
    local uc = msg.updateComponents
    local sid = uc.surfaceId or "main"
    local s = self:_ensure_surface(sid)
    for _, comp in ipairs(uc.components or {}) do
      if comp.id then
        s.components[comp.id] = comp
      end
    end
    return sid
  end

  if msg.deleteSurface then
    local sid = msg.deleteSurface.surfaceId
    if sid then
      self.surfaces[sid] = nil
    end
    return sid
  end

  return nil
end

function Core:resolve_path(val, scope_prefix)
  if type(val) ~= "table" then
    return nil
  end
  local p = val.path or val["@path"]
  if type(p) ~= "string" then
    return nil
  end
  if p:sub(1, 1) == "/" then
    return p
  end
  if scope_prefix and scope_prefix ~= "" then
    return scope_prefix .. "/" .. p
  end
  return "/" .. p
end

function Core:resolve_value(surface_id, val, scope_prefix)
  local ptr = self:resolve_path(val, scope_prefix)
  if ptr then
    return self:get_at(surface_id, ptr)
  end
  return val
end

function Core:resolve_children(surface_id, children_spec, scope_prefix)
  local out = {}
  if type(children_spec) ~= "table" then
    return out
  end
  -- Template ChildList: { componentId = "...", path = "/tasks" }
  local tmpl_id = children_spec.componentId
  local tmpl_path = children_spec.path or children_spec["@path"]
  if tmpl_id and tmpl_path then
    local abs_path = (tmpl_path:sub(1, 1) == "/") and tmpl_path
      or ((scope_prefix or "") .. "/" .. tmpl_path)
    local items = self:get_at(surface_id, abs_path)
    if type(items) == "table" then
      for i = 1, #items do
        out[#out + 1] = {
          id = tmpl_id,
          scope = abs_path .. "/" .. tostring(i - 1),
        }
      end
    end
    return out
  end
  -- Explicit array of component IDs
  for i = 1, #children_spec do
    out[#out + 1] = {
      id = children_spec[i],
      scope = scope_prefix,
    }
  end
  return out
end

function Core:resolve_context(surface_id, context_map, scope_prefix)
  local resolved = {}
  if type(context_map) ~= "table" then
    return resolved
  end
  for k, v in pairs(context_map) do
    resolved[k] = self:resolve_value(surface_id, v, scope_prefix)
  end
  return resolved
end

return Core
