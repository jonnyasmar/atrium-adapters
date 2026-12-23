#!/usr/bin/env python3
"""A tool call must not cost a burst of processes: each adapter's per-event count
from scripts/measure-hook-processes.py stays under its budget (ATR-6658).

Before the budget one Antigravity tool event started 24-29 processes. Raise a
number only for a process that has to be there.
"""

import json
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
# (terminal, chat), the shell the tool starts included, one to spare.
BUDGET = {
    "antigravity": {
        "before a tool": (5, 3), "before a shell command": (6, 4), "after a tool": (5, 3),
        "each later model call": (5, 3), "stop, still busy": (3, 3), "turn end": (7, 3),
        "new prompt": (13, 5),
    },
    # A shell command starts the guard, which costs a shell for its deadline
    # (ATR-6680), and in Codex a second one that sees the guard fail. Other
    # tools skip it.
    **{adapter: {"before a tool": tool, "before a shell command": shell, "after a tool": (12, 5),
                 "new prompt": (12, 5)}
       for adapter, tool, shell in (("claude-code", (12, 6), (13, 7)), ("codex", (10, 6), (12, 8)),
                                    ("grok", (10, 4), (10, 4)))},
}

output = subprocess.run(
    [sys.executable, str(ROOT / "scripts/measure-hook-processes.py"), *BUDGET, "--json"],
    check=True, capture_output=True, text=True).stdout
failed = seen = unproven = 0
for row in json.loads(output):
    budget = BUDGET[row["adapter"]].get(row["event"])
    if budget is None:
        continue
    seen += 1
    limit = budget[row["surface"] == "chat"]
    # Without a pid namespace a count is an upper bound until it repeats.
    if row["processes"] > limit and not row["exact"]:
        unproven += 1
    elif row["processes"] > limit:
        failed += 1
        print(f"[FAIL] {row['adapter']}, {row['event']}, {row['surface']}: {row['processes']} processes, budget {limit}")
expected = 2 * sum(len(events) for events in BUDGET.values())
if seen != expected:
    sys.exit(f"[FAIL] measured {seen} of {expected} budgeted events")
print(f"{seen - failed - unproven} of {seen} events within budget"
      + (f"; {unproven} over it, but this machine can only give an upper bound" if unproven else ""))
sys.exit(1 if failed else 0)
