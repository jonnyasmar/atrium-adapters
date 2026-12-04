import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class TerminalMessageContext(unittest.TestCase):
    def test_native_context_consumer_acknowledges_only_after_output(self):
        for adapter in ("claude-code", "codex"):
            for fail_output in (False, True):
                with self.subTest(adapter=adapter, fail_output=fail_output), tempfile.TemporaryDirectory() as directory:
                    folder = Path(directory)
                    (folder / "hook-port").write_text("12345")
                    native = folder / "native.json"
                    calls = folder / "calls.jsonl"
                    curl = folder / "curl"
                    curl.write_text('''#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
if args[-1].endswith('/api/terminal-message-receipt'):
    assert pathlib.Path(os.environ['NATIVE_OUTPUT']).stat().st_size > 0
    assert json.loads(args[args.index('--data-binary') + 1]) == {'token':'hook:receipt','ids':['one']}
    print('{"ok":true}')
else:
    assert 'X-Atrium-Message-Context: 1' in args
    print(json.dumps({'atriumContext':'[Message from sender] separate turn context', 'atriumMessageReceipt':{'token':'hook:receipt','ids':['one']}}))
with open(os.environ['CURL_CALLS'], 'a') as log:
    log.write(json.dumps(args) + '\\n')
''')
                    curl.chmod(0o755)
                    jq = folder / "jq"
                    jq.write_text('''#!/usr/bin/env python3
import os, sys
if os.environ['FAIL_OUTPUT'] == '1' and '--arg' in sys.argv:
    sys.exit(1)
os.execv(os.environ['REAL_JQ'], [os.environ['REAL_JQ'], *sys.argv[1:]])
''')
                    jq.chmod(0o755)
                    env = dict(os.environ, ATRIUM="1", ATRIUM_DATA_DIR=directory, ATRIUM_PANE_ID="fixture",
                               ATRIUM_CHAT_SDK_HOOKS="", PATH=directory + os.pathsep + os.environ["PATH"],
                               NATIVE_OUTPUT=str(native), CURL_CALLS=str(calls), REAL_JQ=shutil.which("jq"),
                               FAIL_OUTPUT=str(int(fail_output)))
                    with native.open("w") as output:
                        subprocess.run(["bash", str(ROOT / "adapters" / adapter / "inject-context.sh"), "user-prompt-submit"],
                                       input='{"session_id":"session","prompt":"human edited draft"}',
                                       text=True, stdout=output, env=env, check=True)
                    recorded = calls.read_text().splitlines()
                    self.assertEqual(len(recorded), 1 if fail_output else 2)
                    if not fail_output:
                        envelope = json.loads(native.read_text())["hookSpecificOutput"]
                        self.assertEqual(envelope["hookEventName"], "UserPromptSubmit")
                        self.assertEqual(envelope["additionalContext"], "[Message from sender] separate turn context")


if __name__ == "__main__":
    unittest.main()
