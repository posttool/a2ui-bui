-- Copyright 2026 posttool
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Task tracker backend example using the Lua a2ui_app binding.
-- Side-by-side equivalent of examples/backends/python/task_tracker.py.

local app = require("a2ui_app")

local STORE = "tasks.json"

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function recompute(data)
  local tasks = data.tasks or {}
  local total = #tasks
  local done = 0
  for i = 1, total do
    if tasks[i].done then
      done = done + 1
    end
  end
  data.progress = (total > 0) and (done / total) or 0.0
  data.progress_text = string.format("%d of %d done", done, total)
end

local function persist(data)
  app.storage.write_json(STORE, app.to_plain(data.tasks or {}))
end

app.on("task_add", function(ctx, data)
  local title = trim(ctx.title or data.draft)
  if title == "" then
    return
  end
  if not data.tasks then
    data.tasks = {}
  end
  local next_id = 1
  for i = 1, #data.tasks do
    local tid = tonumber(data.tasks[i].id) or 0
    if tid >= next_id then
      next_id = tid + 1
    end
  end
  app.append(data.tasks, { id = next_id, title = title, done = false })
  data.draft = ""
  persist(data)
  recompute(data)
  app.log(string.format("added task #%d: %s", next_id, title))
end)

app.on("task_toggle", function(ctx, data)
  local tasks = data.tasks or {}
  for i = 1, #tasks do
    if tasks[i].id == ctx.id then
      if ctx.done ~= nil then
        tasks[i].done = not not ctx.done
      else
        tasks[i].done = not tasks[i].done
      end
      break
    end
  end
  persist(data)
  recompute(data)
end)

app.on("task_summarize", function(_, data)
  local tasks = data.tasks or {}
  local open_titles = {}
  for i = 1, #tasks do
    if not tasks[i].done then
      open_titles[#open_titles + 1] = tasks[i].title
    end
  end
  if #open_titles == 0 then
    data.summary = "All tasks complete."
    return
  end
  local prompt = "Summarize these remaining tasks in one sentence: " .. table.concat(open_titles, ", ")
  data.summary = tostring(app.agent.ask(prompt))
end)

app.run()
