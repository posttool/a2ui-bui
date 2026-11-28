-- Copyright 2026 posttool
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Render queue backend example: streaming coroutine + periodic background tick.
-- Side-by-side equivalent of examples/backends/python/render_queue.py.

local app = require("a2ui_app")

app.on("render_job", function(ctx, data)
  local frames = math.max(1, math.floor(tonumber(ctx.frames) or 10))
  data.status = "Rendering"
  data.progress = 0.0
  coroutine.yield() -- flush initial status immediately

  for step = 1, frames do
    data.progress = step / frames
    data.status = string.format("Frame %d/%d", step, frames)
    coroutine.yield() -- stream each frame update to the UI
  end

  data.status = "Done"
  app.ui.set("/last_completed", string.format("%d frames", frames))
  app.log(string.format("finished render job (%d frames)", frames))
end)

app.every(5, function(data)
  local queue = data.queue or {}
  local pending = 0
  for i = 1, #queue do
    if queue[i].state == "queued" then
      pending = pending + 1
    end
  end
  data.queue_summary = string.format("%d queued", pending)
end)

app.run()
