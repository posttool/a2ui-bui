# Copyright 2026 posttool
# SPDX-License-Identifier: GPL-3.0-or-later
"""Task tracker backend example using the Python a2ui_app SDK."""

from a2ui_app import app

STORE = "tasks.json"


def _recompute(data):
    tasks = data.get("tasks", [])
    total = len(tasks)
    done = sum(1 for t in tasks if t.get("done"))
    data["progress"] = (done / total) if total else 0.0
    data["progress_text"] = f"{done} of {total} done"


def _persist(data):
    app.storage.write_json(STORE, [dict(t) for t in data.get("tasks", [])])


@app.on("task_add")
def task_add(ctx, data):
    title = (ctx.get("title") or data.get("draft") or "").strip()
    if not title:
        return
    tasks = data.setdefault("tasks", [])
    next_id = max((int(t.get("id", 0)) for t in tasks), default=0) + 1
    tasks.append({"id": next_id, "title": title, "done": False})
    data["draft"] = ""
    _persist(data)
    _recompute(data)
    app.log(f"added task #{next_id}: {title}")


@app.on("task_toggle")
def task_toggle(ctx, data):
    tid = ctx.get("id")
    for task in data.get("tasks", []):
        if task.get("id") == tid:
            task["done"] = bool(ctx["done"]) if "done" in ctx else (not task.get("done"))
            break
    _persist(data)
    _recompute(data)


@app.on("task_summarize")
def task_summarize(ctx, data):
    open_titles = [t["title"] for t in data.get("tasks", []) if not t.get("done")]
    if not open_titles:
        data["summary"] = "All tasks complete."
        return
    prompt = "Summarize these remaining tasks in one sentence: " + ", ".join(open_titles)
    data["summary"] = str(app.agent.ask(prompt))
