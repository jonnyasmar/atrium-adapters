#!/usr/bin/env python3
"""What the hook scripts send and answer when their input is not tidy JSON, and
Grok's final reply with Windows' jq, which ends its lines with CRLF (ATR-6667)."""

import http.server
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading

ROOT = pathlib.Path(__file__).resolve().parent.parent
received = []


class HookServer(http.server.BaseHTTPRequestHandler):
    """Like atrium's: 400 for a body that is not JSON, else context."""

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        try:
            received.append(json.loads(body))
        except ValueError:
            self.send_response(400)
            self.end_headers()
            return
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"atriumContext":"CONTEXT"}')

    def log_message(self, *_):
        pass


failed = 0


def check(name, ok, detail=""):
    global failed
    failed += not ok
    print(f"[{'PASS' if ok else 'FAIL'}] {name}{'' if ok else f': {detail}'}")


def executable(path, text):
    path.write_text(text)
    path.chmod(0o755)
    return path


with tempfile.TemporaryDirectory() as tmp:
    tmp = pathlib.Path(tmp)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), HookServer)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    (tmp / "hook-port").write_text(str(server.server_port))
    cli = executable(tmp / "atrium", '#!/usr/bin/env bash\n[ "$2" != resolve-prompt-sigils ] || printf %s "$SIGILS"\n')
    env = {k: v for k, v in os.environ.items() if not k.startswith("ATRIUM")}
    env.update(ATRIUM="1", ATRIUM_PANE_ID="p", ATRIUM_DATA_DIR=str(tmp), ATRIUM_CLI_PATH=str(cli), HOME=str(tmp), SIGILS="{}")

    def run(script, stdin, *args, cwd=None, **extra):
        received.clear()
        return subprocess.run(["bash", str(script), *args], input=stdin, capture_output=True, text=True,
                              env={**env, **extra}, cwd=cwd)

    for adapter in ("claude-code", "codex", "grok"):
        script = ROOT / "adapters" / adapter / "inject-context.sh"
        for event in ("session-start", "pre-tool-use"):
            mark = {"atriumNotebookHook": True} if (adapter, event) == ("claude-code", "session-start") else {}
            for what, stdin, sent in (("indented JSON arrives whole", '\n  {"source":"startup"}', {"source": "startup"}),
                                      ("broken JSON still gets context", "{bad", {}),
                                      ("empty input still gets context", "", {})):
                result = run(script, stdin, event)
                check(f"{adapter} {event}: {what}",
                      received == [{**sent, **mark}] and "CONTEXT" in result.stdout and not result.stderr,
                      (received, result.stdout[:200], result.stderr[:200]))

    antigravity = ROOT / "adapters/antigravity"
    for sigils in ("123", "[]", '"x"', '{"hookSpecificOutput":7}', "nonsense"):
        result = run(antigravity / "inject-context.sh", '{"invocationNum":0}', SIGILS=sigils)
        check(f"antigravity: context survives odd sigils ({sigils})",
              result.returncode == 0 and "CONTEXT" in result.stdout, (result.returncode, result.stdout[:200]))
    result = run("inject-context.sh", '{"invocationNum":0}', cwd=antigravity)
    check("antigravity: context when run by its bare name", "CONTEXT" in result.stdout, result.stderr[:200])

    # Grok's final reply.
    crlf = tmp / "crlf"
    crlf.mkdir()
    executable(crlf / "jq", f'#!/usr/bin/env bash\nset -o pipefail\n{shutil.which("jq")} "$@" | sed "s/$/\\r/"\n')
    windows = {"PATH": f"{crlf}:{env['PATH']}"}
    history = tmp / ".grok/sessions/%2Fw/s1/chat_history.jsonl"
    history.parent.mkdir(parents=True)

    def lines(*entries, end="\n"):
        history.write_text("".join((e if isinstance(e, str) else json.dumps(e)) + end for e in entries))

    def reply(name, want, payload, **extra):
        result = run(ROOT / "adapters/grok/normalize-hook-payload.sh", json.dumps(payload), "stop", **extra)
        try:
            got = json.loads(result.stdout).get("last_assistant_message")
        except ValueError:
            got = result.stdout[:200]
        check(f"grok stop: {name}", got == want, got)

    by_path = {"sessionId": "s1", "cwd": "/w", "transcriptPath": str(history)}
    by_session = {"sessionId": "s1", "cwd": "/w"}
    said = {"type": "assistant", "content": "Done é.\nSecond line."}
    for system, extra in (("this jq", {}), ("CRLF jq", windows)):
        lines({"type": "assistant", "content": "old"}, said, {"type": "assistant", "content": ""}, {"type": "tool"})
        reply(f"the reply, found by its path ({system})", said["content"], by_path, **extra)
        reply(f"the reply, found by its session ({system})", said["content"], by_session, **extra)
        lines(said, "123", "[]", '"x"', "{broken", {"type": "assistant", "content": ["x"]})
        reply(f"odd lines don't lose the reply ({system})", said["content"], by_path, **extra)
        lines(said, end="\r\n")
        reply(f"a history with CRLF lines ({system})", said["content"], by_path, **extra)
        lines({"type": "user", "content": "hi"})
        reply(f"no reply adds no field ({system})", None, by_path, **extra)
    server.shutdown()

print(f"{failed} failed")
sys.exit(1 if failed else 0)
