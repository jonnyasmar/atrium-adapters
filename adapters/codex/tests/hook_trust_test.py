import os
import json
import re
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ADAPTER = Path(__file__).resolve().parents[1]

class HookTrustTests(unittest.TestCase):
    def test_new_and_clear_start_hooks_are_installed_with_matching_trust_hashes(self):
        manifest = json.loads((ADAPTER / 'hook-definitions.json').read_text())
        for group in manifest['hooks']['SessionStart']:
            for source in ['startup', 'resume', 'clear', 'new']:
                self.assertIsNotNone(re.fullmatch(group['matcher'], source), source)
            definition = next(d for d in manifest['definitions'] if d['event'] == 'SessionStart' and d['group'] == group)
            hook = group['hooks'][0]
            identity = {'event_name': definition['label'], 'matcher': group['matcher'],
                        'hooks': [{'type': 'command', 'command': hook['command'], 'async': False, 'timeout': hook['timeout']}]}
            digest = hashlib.sha256(json.dumps(identity, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
            self.assertEqual(definition['hash'], 'sha256:' + digest)

    def test_upgrade_and_temporary_revocation_preserve_disables(self):
        manifest = json.loads((ADAPTER / 'hook-definitions.json').read_text())
        guard = next(d for d in manifest['definitions'] if 'guard check' in d['group']['hooks'][0]['command'])
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            hooks = root / 'hooks.json'
            config = root / 'config.toml'
            key = f'{root.resolve()}/hooks.json:{guard["label"]}:0:0'
            env = {**os.environ, 'HOME': temporary, 'ATRIUM_DATA_DIR': str(root / 'data')}
            def run():
                return subprocess.run([sys.executable, str(ADAPTER / 'hook-trust.py'), str(hooks), str(config), str(ADAPTER / 'hook-definitions.json')], env=env, capture_output=True, text=True, check=True).stdout
            hooks.write_text(json.dumps({'hooks': {guard['event']: [guard['group']]}}))
            config.write_text(f'[hooks.state."{key}"]\nenabled = false\ntrusted_hash = "sha256:previous-generation"\n')
            upgraded = run()
            self.assertIn('enabled = false', upgraded)
            self.assertIn(guard['hash'], upgraded)
            config.write_text(upgraded)
            hooks.write_text('{"hooks":{}}')
            revoked = run()
            self.assertIn('enabled = false', revoked)
            config.write_text(revoked)
            hooks.write_text(json.dumps({'hooks': {guard['event']: [{'hooks': [{'type': 'command', 'command': 'echo user'}]}, guard['group']]}}))
            restored = run()
            self.assertNotIn(f'[hooks.state."{key}"]', restored)
            self.assertIn('enabled = false', restored)
            self.assertEqual(restored.count(guard['hash']), 1)

    def test_uninstall_with_missing_hooks_preserves_the_config(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            config = root / 'config.toml'
            content = 'model = "keep-me"\n\n[hooks.state."/user/hooks.json:stop:0:0"]\nenabled = true\ntrusted_hash = "sha256:user"\n'
            config.write_text(content)
            result = subprocess.run([sys.executable, str(ADAPTER / 'hook-trust.py'), str(root / 'hooks.json'), str(config), str(ADAPTER / 'hook-definitions.json'), '--uninstall'], env={**os.environ, 'HOME': temporary, 'ATRIUM_DATA_DIR': str(root / 'data')}, capture_output=True, text=True, check=True)
            self.assertEqual(result.stdout, content)

if __name__ == '__main__':
    unittest.main()
