import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / 'hook-trust-lock.py'
spec = importlib.util.spec_from_file_location('hook_trust_lock', SCRIPT)
lock_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lock_module)


class HookTrustLockTests(unittest.TestCase):
    def test_linux_uses_proc_without_a_ps_executable(self):
        fields = ['S'] + ['0'] * 18 + ['12345'] + ['0'] * 5
        with patch.object(lock_module.sys, 'platform', 'linux'), patch.object(Path, 'read_text', return_value='17 (name with ) parentheses) ' + ' '.join(fields)), patch.object(lock_module.subprocess, 'run', side_effect=FileNotFoundError('no ps')):
            self.assertEqual(lock_module.process_start(17), 'linux:12345')

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.lock = Path(self.temp.name) / 'config.toml.atrium-trust-lock'

    def owner(self, pid=None, start=None):
        self.lock.mkdir()
        owner = dict(pid=os.getpid() if pid is None else pid,
                     startTime=lock_module.process_start(os.getpid()) if start is None else start,
                     nonce='existing', createdAt=int(time.time() * 1000))
        (self.lock / 'owner.json').write_text(json.dumps(owner))
        return owner

    def acquire(self):
        return lock_module.acquire(self.lock, os.getpid())

    def test_dead_owner(self):
        self.owner(pid=2147483647, start='dead')
        nonce = self.acquire()
        self.assertNotEqual(nonce, 'existing')
        lock_module.release(self.lock, nonce)
        self.assertFalse(self.lock.exists())

    def test_reused_pid(self):
        self.owner(start='another process lifetime')
        self.assertNotEqual(self.acquire(), 'existing')

    def test_live_owner_is_not_stolen(self):
        owner = self.owner()
        with patch.object(lock_module.time, 'monotonic', side_effect=[0, 10]):
            with self.assertRaises(TimeoutError):
                self.acquire()
        self.assertEqual(lock_module.read_owner(self.lock), owner)

    def test_sidecar_liveness_owner_is_not_stolen(self):
        owner = self.owner(start='windows-live')
        with patch.object(lock_module.time, 'monotonic', side_effect=[0, 10]):
            with self.assertRaises(TimeoutError):
                self.acquire()
        self.assertEqual(lock_module.read_owner(self.lock), owner)

    def test_dead_sidecar_liveness_owner_is_recovered(self):
        self.owner(pid=2147483647, start='windows-live')
        self.assertNotEqual(self.acquire(), 'existing')

    def test_sidecar_liveness_owner_reuse_is_bounded_by_age(self):
        owner = self.owner(start='windows-live')
        owner['createdAt'] -= lock_module.MAX_HOLD_MS + 1
        (self.lock / 'owner.json').write_text(json.dumps(owner))
        self.assertNotEqual(self.acquire(), 'existing')

    def test_ownerless_publication_grace(self):
        self.lock.mkdir()
        with patch.object(lock_module.time, 'monotonic', side_effect=[0, 10]):
            with self.assertRaises(TimeoutError):
                self.acquire()
        past = time.time() - 61
        os.utime(self.lock, (past, past))
        self.assertTrue(self.acquire())

    def test_age_ceiling_applies_to_a_live_owner(self):
        self.owner()
        past = time.time() - 121
        os.utime(self.lock, (past, past))
        self.assertNotEqual(self.acquire(), 'existing')

    def test_release_frees_lock_name_even_if_tombstone_cleanup_fails(self):
        nonce = self.acquire()
        with patch.object(lock_module.shutil, 'rmtree'):
            lock_module.release(self.lock, nonce)
        self.assertFalse(self.lock.exists())
        self.assertTrue(list(self.lock.parent.glob('*.retired-*')))
        self.assertTrue(self.acquire())

    def test_old_holder_cannot_remove_successor(self):
        nonce = self.acquire()
        lock_module.release(self.lock, 'old nonce')
        self.assertEqual(lock_module.read_owner(self.lock)['nonce'], nonce)

    def test_runner_owns_lock_with_its_native_pid_and_releases_on_child_exit(self):
        code = "import json,os,sys; from pathlib import Path; o=json.loads((Path(sys.argv[1])/'owner.json').read_text()); assert o['pid']==os.getppid(); sys.exit(3)"
        result = subprocess.run([sys.executable, str(SCRIPT), 'run', str(self.lock), sys.executable, '-c', code, str(self.lock)], timeout=10)
        self.assertEqual(result.returncode, 3)
        self.assertFalse(self.lock.exists())


if __name__ == '__main__':
    unittest.main()
