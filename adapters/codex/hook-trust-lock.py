"""Shared owner protocol: hook_trust/lock.rs and codexHookTrustLock.ts."""
import ctypes
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time
import uuid

MAX_HOLD_MS = 120_000
PUBLICATION_MS = 60_000

def process_start(pid, legacy_linux=False):
    if sys.platform == 'linux' and not legacy_linux:
        try:
            text = Path(f'/proc/{pid}/stat').read_text()
            ticks = text[text.rfind(')') + 1:].split()[19]
            if not ticks.isdecimal():
                raise ValueError('invalid process stat')
            return 'linux:' + ticks
        except FileNotFoundError:
            return ''
        except (OSError, ValueError, IndexError):
            pass
    if os.name == 'nt':
        from ctypes import wintypes
        kernel = ctypes.WinDLL('kernel32', use_last_error=True)
        kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        kernel.OpenProcess.restype = wintypes.HANDLE
        handle = kernel.OpenProcess(0x1000, False, pid)
        if not handle:
            if ctypes.get_last_error() == 87:
                return ''
            raise OSError('process identity unavailable')
        kernel.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(wintypes.FILETIME)] * 4
        kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        times = [wintypes.FILETIME() for _ in range(4)]
        try:
            if not kernel.GetProcessTimes(handle, *(ctypes.byref(t) for t in times)):
                raise OSError('process identity unavailable')
            if times[1].dwHighDateTime or times[1].dwLowDateTime:
                return ''
            return str((times[0].dwHighDateTime << 32) | times[0].dwLowDateTime)
        finally:
            kernel.CloseHandle(handle)
    result = subprocess.run(['ps', '-p', str(pid), '-o', 'lstart='], capture_output=True,
                            text=True, timeout=1, env={**os.environ, 'LC_ALL': 'C', 'TZ': 'UTC'})
    if result.returncode not in (0, 1):
        raise OSError('process identity unavailable')
    return ' '.join(result.stdout.split())

def read_owner(lock):
    try:
        owner = json.loads((lock / 'owner.json').read_text())
        if (isinstance(owner['pid'], int) and owner['pid'] > 0
                and isinstance(owner['startTime'], str) and owner['startTime']
                and isinstance(owner['nonce'], str) and owner['nonce']
                and isinstance(owner['createdAt'], (int, float)) and math.isfinite(owner['createdAt'])):
            return owner
    except (OSError, ValueError, KeyError, TypeError):
        pass
    return None

def retire(lock):
    tombstone = lock.with_name(lock.name + '.retired-' + uuid.uuid4().hex)
    lock.rename(tombstone)
    shutil.rmtree(tombstone, ignore_errors=True)

def owner_running(owner):
    expected = owner['startTime']
    actual = process_start(owner['pid'], sys.platform == 'linux' and not expected.startswith('linux:') and expected != 'windows-live')
    # Node uses native liveness on Windows without an external interpreter.
    # Its PID reuse is bounded by the hard age ceiling, not FILETIME equality.
    return bool(actual) and (expected == 'windows-live' or actual == expected)

def recover(lock):
    before = lock.stat()
    owner = read_owner(lock)
    now = time.time() * 1000
    age = now - before.st_mtime * 1000
    stale = age >= MAX_HOLD_MS or ((now - owner['createdAt'] >= MAX_HOLD_MS or not owner_running(owner)) if owner else age >= PUBLICATION_MS)
    if not stale:
        return
    after = lock.stat()
    if (before.st_dev, before.st_ino, before.st_mtime_ns) == (after.st_dev, after.st_ino, after.st_mtime_ns) and read_owner(lock) == owner:
        retire(lock)

def acquire(lock, pid):
    deadline = time.monotonic() + 5
    owner = dict(pid=pid, startTime=process_start(pid), nonce=uuid.uuid4().hex, createdAt=0)
    if not owner['startTime']:
        raise OSError('owner is no longer running')
    while True:
        try:
            lock.mkdir()
            try:
                owner['createdAt'] = int(time.time() * 1000)
                with (lock / 'owner.json').open('x') as file:
                    json.dump(owner, file)
            except BaseException:
                retire(lock)
                raise
            return owner['nonce']
        except FileExistsError:
            try:
                recover(lock)
            except FileNotFoundError:
                pass
            if time.monotonic() >= deadline:
                raise TimeoutError('hook trust lock unavailable')
            time.sleep(min(.025, max(.001, deadline - time.monotonic())))

def release(lock, nonce):
    owner = read_owner(lock)
    if owner and owner['nonce'] == nonce:
        try:
            retire(lock)
        except FileNotFoundError:
            pass

def validate(lock, nonce):
    owner = read_owner(lock)
    if not owner or owner['nonce'] != nonce or time.time() * 1000 - owner['createdAt'] >= MAX_HOLD_MS:
        raise OSError('hook trust lock expired')

if __name__ == '__main__':
    try:
        operation, lock = sys.argv[1], Path(sys.argv[2])
        if operation == 'run':
            # Python's native pid is stable across Git Bash's PID namespace.
            nonce = acquire(lock, os.getpid())
            try:
                result = subprocess.run(sys.argv[3:], timeout=MAX_HOLD_MS / 1000,
                    env={**os.environ, 'ATRIUM_CODEX_TRUST_LOCK': str(lock), 'ATRIUM_CODEX_TRUST_NONCE': nonce})
                sys.exit(result.returncode)
            finally:
                release(lock, nonce)
        elif operation == 'acquire':
            print(acquire(lock, int(sys.argv[3])))
        elif operation == 'validate':
            validate(lock, sys.argv[3])
        else:
            release(lock, sys.argv[3])
    except (OSError, ValueError, subprocess.SubprocessError):
        sys.exit(1)
