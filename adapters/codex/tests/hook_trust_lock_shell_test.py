"""hook-trust-lock.sh: the lock codex install takes when no Python runs.

It must exclude, and be recoverable by, the Python/Rust/Node owners."""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ADAPTER = Path(__file__).resolve().parents[1]
SHELL_LIB = ADAPTER / 'hook-trust-lock.sh'
HOOKS = ADAPTER / 'hooks.sh'
BASH = shutil.which('bash')
spec = importlib.util.spec_from_file_location('hook_trust_lock', ADAPTER / 'hook-trust-lock.py')
lock_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lock_module)


def tools_without_python(root):
    """System bin dirs minus every Python, so the scripts must do without."""
    tools = root / 'tools'
    tools.mkdir()
    if os.name == 'nt':
        # Git for Windows' usr/bin holds bash and coreutils but no Python.
        jq = Path(shutil.which('jq'))
        shutil.copy(jq, tools / jq.name)
        return os.pathsep.join([str(tools), str(Path(BASH).parent)])
    for directory in ('/usr/bin', '/bin'):
        for tool in Path(directory).iterdir():
            name = tool.name
            if name.startswith(('python', 'pydoc', '2to3', 'idle')) or name == 'py':
                continue
            if not os.path.lexists(tools / name):
                (tools / name).symlink_to(tool)
    if not (tools / 'jq').exists():
        (tools / 'jq').symlink_to(shutil.which('jq'))
    return str(tools)


class ShellHookTrustLockTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.lock = self.root / 'config.toml.atrium-trust-lock'

    def shell(self, script, timeout=15):
        return subprocess.run([BASH, '-c', 'source "$1"; ' + script, 'test', str(SHELL_LIB), str(self.lock)],
                              capture_output=True, text=True, timeout=timeout)

    def python_owner(self, pid=None, start=None):
        self.lock.mkdir()
        owner = dict(pid=os.getpid() if pid is None else pid,
                     startTime=lock_module.process_start(os.getpid()) if start is None else start,
                     nonce='python-owner', createdAt=int(time.time() * 1000))
        (self.lock / 'owner.json').write_text(json.dumps(owner))
        return owner

    def test_shell_owner_is_live_and_valid_to_the_python_peer(self):
        holder = subprocess.Popen(
            [BASH, '-c', 'source "$1"; trust_lock_acquire "$2" || exit 9; echo "$TRUST_LOCK_NONCE"; read -r _',
             'test', str(SHELL_LIB), str(self.lock)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(holder.stdout.close)
        self.addCleanup(holder.stdin.close)
        self.addCleanup(holder.kill)
        nonce = holder.stdout.readline().strip()
        self.assertTrue(nonce, 'shell holder never acquired')
        owner = lock_module.read_owner(self.lock)
        self.assertEqual(owner['pid'], holder.pid)
        self.assertTrue(lock_module.owner_running(owner), owner)
        lock_module.validate(self.lock, nonce)
        lock_module.recover(self.lock)
        self.assertEqual(lock_module.read_owner(self.lock), owner)
        # A crashed shell holder is recoverable by the peers.
        holder.kill()
        holder.wait()
        self.assertNotEqual(lock_module.acquire(self.lock, os.getpid()), nonce)

    def test_live_python_owner_blocks_the_shell(self):
        owner = self.python_owner()
        started = time.monotonic()
        result = self.shell('trust_lock_acquire "$2"')
        self.assertEqual(result.returncode, 1)
        self.assertLess(time.monotonic() - started, 10)
        self.assertEqual(lock_module.read_owner(self.lock), owner)

    def test_shell_recovers_a_dead_owner_and_releases_only_its_own_lock(self):
        self.python_owner(pid=2147483647, start='dead')
        result = self.shell('trust_lock_acquire "$2" || exit 9; trust_lock_validate "$2" "$TRUST_LOCK_NONCE" || exit 8;'
                            ' trust_lock_release "$2" old-nonce; [ -d "$2" ] || exit 7;'
                            ' trust_lock_release "$2" "$TRUST_LOCK_NONCE"; [ ! -e "$2" ]')
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_age_ceiling_applies_to_a_live_owner(self):
        self.python_owner()
        past = time.time() - 121
        os.utime(self.lock, (past, past))
        result = self.shell('trust_lock_acquire "$2" && echo "$TRUST_LOCK_NONCE"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(lock_module.read_owner(self.lock)['nonce'], result.stdout.strip())

    def test_ownerless_lock_waits_for_publication_grace(self):
        self.lock.mkdir()
        self.assertEqual(self.shell('trust_lock_acquire "$2"').returncode, 1)
        past = time.time() - 61
        os.utime(self.lock, (past, past))
        self.assertEqual(self.shell('trust_lock_acquire "$2"').returncode, 0)

    def test_expired_hold_fails_validation(self):
        self.python_owner()
        owner = lock_module.read_owner(self.lock)
        owner['createdAt'] -= lock_module.MAX_HOLD_MS + 1
        (self.lock / 'owner.json').write_text(json.dumps(owner))
        result = self.shell('trust_lock_validate "$2" python-owner')
        self.assertEqual(result.returncode, 1)
        self.assertIn('hook trust lock expired', result.stderr)


def available_bashes():
    """macOS ships bash 3.2 (no EPOCHREALTIME); Linux and Git Bash are newer."""
    seen, found = set(), []
    for candidate in ('/bin/bash', BASH, '/usr/bin/bash', '/opt/homebrew/bin/bash', '/usr/local/bin/bash'):
        if candidate and os.path.exists(candidate) and os.path.realpath(candidate) not in seen:
            seen.add(os.path.realpath(candidate))
            found.append(candidate)
    return found


class ShellRecoveryBoundaryTests(unittest.TestCase):
    """Never recover before the peers' precise ceilings, whatever the clock."""
    # A fractional mtime: the shell sees whole seconds and must not floor them.
    MTIME_MS = 1_700_000_000_900

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.lock = Path(temp.name) / 'config.toml.atrium-trust-lock'

    def lock_at(self, mtime_ms, owner=None):
        self.lock.mkdir()
        if owner is not None:
            (self.lock / 'owner.json').write_text(json.dumps(owner))
        os.utime(self.lock, ns=(mtime_ms * 1_000_000, mtime_ms * 1_000_000))

    def live_owner(self, created_ms):
        return dict(pid=os.getpid(), startTime=lock_module.process_start(os.getpid()),
                    nonce='live-owner', createdAt=created_ms)

    def recover(self, now_ms, bash):
        script = ('source "$1"; trust_lock_now_ms() { printf "%s\\n" "$NOW"; };'
                  ' trust_lock_recover "$2"; if [ -d "$2" ]; then echo held; else echo retired; fi')
        result = subprocess.run([bash, '-c', script, 'test', str(SHELL_LIB), str(self.lock)],
                                env={**os.environ, 'NOW': str(now_ms)}, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def check(self, cases):
        for bash in available_bashes():
            for label, mtime_ms, owner, now_ms, expected in cases:
                with self.subTest(bash=bash, case=label):
                    shutil.rmtree(self.lock, ignore_errors=True)
                    self.lock_at(mtime_ms, owner(now_ms) if owner else None)
                    self.assertEqual(self.recover(now_ms, bash), expected)

    def test_age_ceiling_on_a_live_owner(self):
        m, ceiling = self.MTIME_MS, lock_module.MAX_HOLD_MS
        recent = lambda now: self.live_owner(now - 1000)
        aligned = m - 900
        self.check([
            ('0.8 s below, mtime .900', m, recent, m + ceiling - 800, 'held'),
            ('1 ms below', m, recent, m + ceiling - 1, 'held'),
            ('at the boundary', m, recent, m + ceiling, 'held'),
            ('1 s above', m, recent, m + ceiling + 1000, 'retired'),
            ('1 ms below, whole-second mtime', aligned, recent, aligned + ceiling - 1, 'held'),
            ('1 s above, whole-second mtime', aligned, recent, aligned + ceiling + 1000, 'retired'),
        ])

    def test_publication_grace_on_an_ownerless_lock(self):
        m, grace = self.MTIME_MS, lock_module.PUBLICATION_MS
        self.check([
            ('0.8 s below, mtime .900', m, None, m + grace - 800, 'held'),
            ('1 ms below', m, None, m + grace - 1, 'held'),
            ('at the boundary', m, None, m + grace, 'held'),
            ('1 s above', m, None, m + grace + 1000, 'retired'),
        ])

    def test_owner_created_at_ceiling_is_exact(self):
        now, ceiling = self.MTIME_MS + 5000, lock_module.MAX_HOLD_MS
        self.check([
            ('1 ms below', self.MTIME_MS, lambda n: self.live_owner(n - ceiling + 1), now, 'held'),
            ('at the boundary', self.MTIME_MS, lambda n: self.live_owner(n - ceiling), now, 'retired'),
        ])

    def test_clock_rounds_toward_the_safe_side(self):
        # Plain readings never run ahead of real time; `ceil` never lags it.
        for bash in available_bashes():
            with self.subTest(bash=bash):
                before = time.time_ns() // 1_000_000
                result = subprocess.run([bash, '-c', 'source "$1"; trust_lock_now_ms; trust_lock_now_ms ceil',
                                         'test', str(SHELL_LIB)], capture_output=True, text=True, timeout=15)
                after = time.time_ns() // 1_000_000
                floor_ms, ceil_ms = (int(v) for v in result.stdout.split())
                self.assertLessEqual(floor_ms, after)
                self.assertGreaterEqual(ceil_ms, before)


class CodexInstallWithoutPythonTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.home = self.root / 'home'
        (self.home / '.codex').mkdir(parents=True)
        self.config = self.home / '.codex' / 'config.toml'
        self.config.write_text('# user line kept\nmodel = "gpt-x"\n')
        self.lock = Path(str(self.config) + '.atrium-trust-lock')
        self.env = dict(HOME=str(self.home), PATH=tools_without_python(self.root),
                        ATRIUM_DATA_DIR=str(self.root / 'data'))

    def hooks(self, subcommand):
        return subprocess.run([BASH, str(HOOKS), subcommand], env=self.env,
                              capture_output=True, text=True, timeout=30)

    def test_install_and_uninstall_take_and_release_the_lock(self):
        result = self.hooks('install')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('no runnable Python 3', result.stderr)
        self.assertFalse(self.lock.exists())
        self.assertNotIn('[hooks.state.', self.config.read_text())
        self.assertTrue(json.loads(self.hooks('status').stdout)['installed'])

        result = self.hooks('uninstall')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('leaving atrium', result.stderr)
        self.assertFalse(self.lock.exists())
        self.assertIn('# user line kept', self.config.read_text())

    def test_install_waits_for_a_live_peer_instead_of_writing_past_it(self):
        lock_module.acquire(self.lock, os.getpid())
        before = self.config.read_bytes()
        result = self.hooks('install')
        self.assertEqual(result.returncode, 1)
        self.assertIn('hook trust lock unavailable', result.stderr)
        self.assertEqual(self.config.read_bytes(), before)
        self.assertFalse((self.home / '.codex' / 'hooks.json').exists())


if __name__ == '__main__':
    unittest.main()
