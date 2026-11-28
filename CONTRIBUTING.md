# Contributing

Issues and pull requests are welcome.

By submitting a contribution you agree that it is licensed under the GNU General Public License v3.0 or later
(see [LICENSE](LICENSE)), the same license as the project.

## Setup

```
python3 -m venv venv && venv/bin/pip install -e renderer/ pytest
```

`blenderui>=0.6` on PyPI includes all BUI Python components required by the renderer (`TextArea`, `FileBrowser`, `Image`, container child editing, and `NodeEditor` height).

## Checks

```
python3 tools/build_showcases.py && node tools/validate_showcases.mjs     # payloads vs. the catalog spec
venv/bin/python -m pytest renderer/tests -q                              # renderer end to end (headless)
venv/bin/a2ui-bui --showcase all --screenshot /tmp/shots --strict        # look at every showcase
venv/bin/python tools/icon_names.py                                      # prompt icon list vs. BUI's icons
```

Run Python from outside the repo root or with the venv's entry points: the repo's `bui/` folder (the catalog spec) is
not the `bui` package.
