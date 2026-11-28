# Copyright 2026 posttool
# SPDX-License-Identifier: GPL-3.0-or-later
"""Render queue backend example: streaming generator + periodic background tick."""

import time

from a2ui_app import app


@app.on("render_job")
def render_job(ctx, data):
    frames = max(1, int(ctx.get("frames") or 10))
    data["status"] = "Rendering"
    data["progress"] = 0.0
    yield  # flush initial status immediately

    for step in range(1, frames + 1):
        time.sleep(0.05)
        data["progress"] = step / frames
        data["status"] = f"Frame {step}/{frames}"
        yield  # stream each frame update to the UI

    data["status"] = "Done"
    app.ui.set("/last_completed", f"{frames} frames")
    app.log(f"finished render job ({frames} frames)")


@app.every(5)
def poll_queue(data):
    queue = data.get("queue") or []
    pending = sum(1 for item in queue if item.get("state") == "queued")
    data["queue_summary"] = f"{pending} queued"
