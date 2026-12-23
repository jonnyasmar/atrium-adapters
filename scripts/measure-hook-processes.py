#!/usr/bin/env python3
"""Count the processes each adapter's hooks start, and time them, per event.

    python3 scripts/measure-hook-processes.py [adapter ...] [--source DIR]
        [--runs 25] [--json]

Installs each adapter's hooks into a throwaway HOME and runs every command its
own config names for an event, the way the tool would. The atrium CLI is a stub
that costs one process, and a local server stands in for atrium's hook server,
so nothing reaches a running atrium. --source points at another checkout, for a
before/after table.

A process count is the distance between the pids of two probes started around
the hook, because pids are handed out in order. On Linux the script runs in its
own pid namespace, so the count is exact. Elsewhere other work on the machine
can add to it, never take away, so an event repeats until its lowest count has
come up three times (at most --runs); "<=" marks one that never did. The time is
the median, without the real CLI's own start.
"""

import argparse
import http.server
import json
import os
import pathlib
import statistics
import subprocess
import sys
import tempfile
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
CONFIGS = {
    "antigravity": ".gemini/config/hooks.json",
    "claude-code": ".claude/settings.json",
    "codex": ".codex/hooks.json",
    "cursor-agent": ".cursor/hooks.json",
    "grok": ".grok",
}
STUB = """#!/bin/sh
case "$1 $2" in
  "skills resolve-manifest") echo "synthetic context" ;;
  "skills resolve-prompt-sigils") echo '{"hookSpecificOutput":{"additionalContext":"synthetic"}}' ;;
esac
exec cat >/dev/null
"""


class HookServer(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        body = b'{"atriumContext":"synthetic"}'
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


def events(adapter, files):
    """[(label, the tool's event key, tool name for matchers, payload)]"""
    if adapter == "antigravity":
        base = {"conversationId": "c1", "cwd": "/work", "lastUserInput": "do it",
                "transcriptPath": files["antigravity"]}
        shell = {"name": "run_command", "args": {"CommandLine": "ls"}}
        write = {"name": "write_to_file", "args": {"TargetFile": "/work/a", "CodeContent": "x"}}
        return [
            ("before a tool", "PreToolUse", "write_to_file", {**base, "toolCall": write}),
            ("before a shell command", "PreToolUse", "run_command", {**base, "toolCall": shell}),
            ("after a tool", "PostToolUse", "run_command", {**base, "stepIdx": 1, "error": ""}),
            ("each later model call", "PreInvocation", "", {**base, "invocationNum": 3}),
            ("new prompt", "PreInvocation", "", {**base, "invocationNum": 0}),
            ("stop, still busy", "Stop", "", {**base, "fullyIdle": False}),
            ("turn end", "Stop", "", {**base, "fullyIdle": True}),
        ]
    if adapter == "grok":
        base = {"sessionId": "s1", "cwd": "/work", "transcriptPath": files["grok"]}
        shell = {"toolName": "run_terminal_command", "toolInput": {"command": "ls"}}
        edit = {"toolName": "edit_file", "toolInput": {"file_path": "/work/a"}}
        pre, post, prompt, start = "PreToolUse", "PostToolUse", "UserPromptSubmit", "SessionStart"
        stop, result = "Stop", {"toolResult": "ok"}
    else:
        base = {"session_id": "s1", "cwd": "/work", "transcript_path": files["claude-code"]}
        shell = {"tool_name": "Bash", "tool_input": {"command": "ls"}}
        edit = {"tool_name": "Edit", "tool_input": {"file_path": "/work/a"}}
        pre, post, prompt, start = "PreToolUse", "PostToolUse", "UserPromptSubmit", "SessionStart"
        stop, result = "Stop", {"tool_response": "ok"}
        if adapter == "cursor-agent":
            base = {"conversation_id": "s1", "generation_id": "g1", "cwd": "/work"}
            shell = {"tool_name": "Shell", "tool_input": {"command": "ls"}}
            pre, post, prompt, start = "preToolUse", "postToolUse", "beforeSubmitPrompt", "sessionStart"
            stop = "stop"
    return [
        ("before a tool", pre, edit.get("tool_name") or edit["toolName"], {**base, **edit}),
        ("before a shell command", pre, shell.get("tool_name") or shell["toolName"], {**base, **shell}),
        ("after a tool", post, shell.get("tool_name") or shell["toolName"], {**base, **shell, **result}),
        ("new prompt", prompt, "", {**base, "prompt": "do it"}),
        ("turn end", stop, "", base),
        ("session start", start, "startup", {**base, "source": "startup"}),
    ]


def matches(matcher, subject):
    import re
    return not subject or matcher in (None, "", "*") or re.fullmatch(matcher, subject) is not None


def commands(config, key, subject):
    found = []
    for name, entries in config.items():
        # agy names its hooks one level up: {atrium: {PreToolUse: [...]}}.
        if isinstance(entries, dict):
            found += commands(entries, key, subject)
        elif name == key and isinstance(entries, list):
            for entry in entries:
                if not matches(entry.get("matcher"), subject):
                    continue
                for hook in entry.get("hooks", [entry]):
                    if hook.get("command"):
                        found.append(hook["command"])
    return found


def installed(adapter, home):
    path = home / CONFIGS[adapter]
    files = [path] if path.is_file() else sorted(path.rglob("*.json"))
    merged = {}
    for file in files:
        value = json.loads(file.read_text())
        for key, entries in (value.get("hooks", value) if isinstance(value, dict) else {}).items():
            if isinstance(entries, (dict, list)):
                merged.setdefault(f"{file.name}:{key}", {key: entries})
    return merged


def probe():
    child = subprocess.Popen(["true"])
    child.wait()
    return child.pid


def measure(lines, payload, env, cwd, runs):
    counts, times = [], []
    while len(times) < runs and (not counts or counts.count(min(counts)) < 3):
        before, begun = probe(), time.perf_counter()
        for line in lines:
            subprocess.run(["/bin/sh", "-c", line], input=payload, env=env, cwd=cwd,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        times.append((time.perf_counter() - begun) * 1000)
        count = probe() - before - 1
        if count >= 0:  # else the pids wrapped round
            counts.append(count)
    return min(counts), counts.count(min(counts)) >= 3, statistics.median(times)


def private_pids():
    """Start over in a pid namespace, where only this script starts processes."""
    if sys.platform != "linux" or os.environ.get("ATRIUM_HOOK_COST_NS"):
        return
    unshare = ["unshare", "--user", "--map-root-user", "--pid", "--fork", "--mount-proc"]
    try:
        subprocess.run([*unshare, "true"], check=True, capture_output=True)
    except (OSError, subprocess.CalledProcessError):
        return
    os.environ["ATRIUM_HOOK_COST_NS"] = "1"
    os.execvp(unshare[0], [*unshare, sys.executable, *sys.argv])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("adapters", nargs="*", default=list(CONFIGS))
    parser.add_argument("--source", type=pathlib.Path, default=ROOT)
    parser.add_argument("--runs", type=int, default=25)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    private_pids()
    rows = []
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), HookServer)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    with tempfile.TemporaryDirectory(prefix="atrium-hook-cost-") as temporary:
        top = pathlib.Path(temporary).resolve()
        stub = top / "atrium"
        stub.write_text(STUB)
        stub.chmod(0o755)
        reply = {"type": "assistant", "content": "done", "message": {"content": [{"type": "text", "text": "done"}]}}
        files = {}
        for adapter, line in (("claude-code", reply), ("grok", reply),
                              ("antigravity", {"type": "PLANNER_RESPONSE", "source": "MODEL", "content": "done"})):
            file = top / f"{adapter}.jsonl"
            file.write_text(json.dumps(line) + "\n")
            files[adapter] = str(file)
        for adapter in args.adapters:
            home, data = top / adapter, top / f"{adapter}-data"
            home.mkdir()
            data.mkdir()
            (data / "adapters").symlink_to((args.source / "adapters").resolve())
            (data / "hook-port").write_text(str(server.server_address[1]))
            env = {"HOME": str(home), "PATH": os.environ["PATH"], "TMPDIR": str(top),
                   "ATRIUM": "1", "ATRIUM_PANE_ID": "pane-1", "ATRIUM_DATA_DIR": str(data),
                   "ATRIUM_CLI_PATH": str(stub)}
            script = data / "adapters" / adapter / "hooks.sh"
            done = subprocess.run(["bash", str(script), "install"], env=env, cwd=home, capture_output=True, text=True)
            if done.returncode:
                sys.exit(f"{adapter}: hooks.sh install failed: {done.stderr.strip()}")
            if adapter == "antigravity":
                history = home / ".gemini/antigravity-cli/history.jsonl"
                history.parent.mkdir(parents=True, exist_ok=True)
                history.write_text('{"display":"do it"}\n')
            config = installed(adapter, home)
            for label, key, subject, payload in events(adapter, files):
                lines = commands(config, key, subject)
                body = json.dumps(payload).encode()
                for surface, extra in (("terminal", {}), ("chat", {"ATRIUM_CHAT_SDK_HOOKS": "1"})):
                    count, sure, ms = measure(lines, body, {**env, **extra}, home, args.runs)
                    rows.append({"adapter": adapter, "event": label, "surface": surface,
                                 "commands": len(lines), "processes": count, "exact": sure, "ms": round(ms, 1)})
    if args.json:
        print(json.dumps(rows))
        return
    print("| adapter | event | terminal | chat |\n| --- | --- | --- | --- |")
    for terminal, chat in zip(rows[::2], rows[1::2]):
        cells = [f"{'' if row['exact'] else '<='}{row['processes']} ({row['ms']:.0f} ms)" for row in (terminal, chat)]
        print(f"| {terminal['adapter']} | {terminal['event']} | {cells[0]} | {cells[1]} |")


if __name__ == "__main__":
    main()
