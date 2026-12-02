import glob, hashlib, json, os, re, sys
from pathlib import Path

hooks_path = Path(sys.argv[1])
config_path = Path(sys.argv[2])
ACCOUNT_HOME_RE = re.compile(r'[\\/]codex-accounts[\\/][^\\/]+[\\/]home[\\/]hooks\.json$')

def canonical_hooks_file(path):
    # Codex canonicalizes CODEX_HOME and appends hooks.json without resolving
    # the file itself, so an alias keeps its own key.
    return os.path.join(os.path.realpath(os.path.dirname(path)), 'hooks.json')

def same_file(a, b):
    try:
        return os.path.samefile(a, b)
    except OSError:
        return False

# Map atrium's PascalCase event names to codex's snake_case state-key labels.
# `hook_event_key_label` in codex-rs/hooks/src/lib.rs is the source of truth.
# SessionEnd / SubagentStart / SubagentStop are first-class as of codex
# 0.145+ (see codex-rs/hooks/src/events/{session_end,common}.rs).
EVENT_LABELS = {
    'PreToolUse': 'pre_tool_use',
    'PermissionRequest': 'permission_request',
    'PostToolUse': 'post_tool_use',
    'PreCompact': 'pre_compact',
    'PostCompact': 'post_compact',
    'SessionStart': 'session_start',
    'SessionEnd': 'session_end',
    'UserPromptSubmit': 'user_prompt_submit',
    'SubagentStart': 'subagent_start',
    'SubagentStop': 'subagent_stop',
    'Stop': 'stop',
}

# Codex hashes the identity *after* normalizing the matcher via
# `matcher_pattern_for_event` (codex-rs/hooks/src/events/common.rs), which
# unconditionally drops the matcher for these two events — they don't have
# tool/session matchers conceptually. SessionEnd / SubagentStart /
# SubagentStop KEEP their matchers (reason / agent_type). If we leave the
# hooks.json matcher in the identity for NO_MATCHER events, codex's
# current_hash diverges from ours and the hook gets flagged "Modified"
# instead of "Trusted".
NO_MATCHER_EVENTS = {'user_prompt_submit', 'stop'}

def compute_hash(label, matcher, command, timeout_sec, status_message):
    # Mirrors NormalizedHookIdentity → toml::Value → serde_json::to_value →
    # canonical_json (recursive key sort) → serde_json::to_vec → sha256.
    # Fields with `Option::None` in Rust are omitted by toml (which can't
    # represent null), so we omit them here too. `status_message` and
    # `matcher` are the only optionals in our shape.
    handler = {"type": "command", "command": command, "async": False}
    if timeout_sec is not None:
        handler["timeout"] = timeout_sec
    if status_message is not None:
        handler["statusMessage"] = status_message
    identity = {"event_name": label, "hooks": [handler]}
    if matcher is not None and label not in NO_MATCHER_EVENTS:
        identity["matcher"] = matcher
    canonical = json.dumps(identity, sort_keys=True, separators=(',', ':'))
    return f"sha256:{hashlib.sha256(canonical.encode()).hexdigest()}"

data = json.loads(hooks_path.read_text(encoding='utf-8') or '{}') if hooks_path.exists() else {}
expected = json.loads(Path(sys.argv[3]).read_text(encoding='utf-8'))['definitions']
text = config_path.read_text(encoding='utf-8') if config_path.exists() else ''
state_re = re.compile(r'^\s*\[\s*hooks\.state\.\s*"((?:[^"\\]|\\.)*)"\s*\]\s*$')

def unescape(raw):
    return re.sub(r'\\(["\\])', r'\1', raw)

def key_file(key):
    parts = key.rsplit(':', 3)
    return parts[0] if len(parts) == 4 else None

existing_keys = []
disabled_keys = set()
trusted_hashes = {}
current_key = None
for line in text.splitlines():
    m = state_re.match(line)
    if m:
        current_key = unescape(m.group(1))
        existing_keys.append(current_key)
    elif line.lstrip().startswith('['):
        current_key = None
    elif current_key and re.match(r'^\s*enabled\s*=\s*false(?:\s*#.*)?\s*$', line):
        disabled_keys.add(current_key)
    elif current_key:
        digest = re.match(r'^\s*trusted_hash\s*=\s*"([^"\n]*)"', line)
        if digest:
            trusted_hashes[current_key] = digest.group(1)

# Every spelling of a hooks file that is this one: the canonical home, each
# atrium instance's account homes, and any alias an earlier install trusted.
shared_file = canonical_hooks_file(str(hooks_path))
candidates = {str(hooks_path)}
user_home = os.environ.get('HOME') or os.path.expanduser('~')
candidates.update(glob.glob(os.path.join(user_home, '.atrium*', 'codex-accounts', '*', 'home', 'hooks.json')))
data_dir = os.environ.get('ATRIUM_DATA_DIR')
if data_dir:
    candidates.update(glob.glob(os.path.join(data_dir, 'codex-accounts', '*', 'home', 'hooks.json')))
candidates.update(filter(None, (key_file(k) for k in existing_keys)))
managed = {shared_file, str(hooks_path)}
targets = [shared_file]
for candidate in sorted(candidates):
    if candidate in managed or not same_file(candidate, hooks_path):
        continue
    alias = canonical_hooks_file(candidate)
    managed.update({candidate, alias})
    if alias not in targets:
        targets.append(alias)

state_entries = {}
for event_pascal, groups in (data.get('hooks') or {}).items():
    label = EVENT_LABELS.get(event_pascal)
    if not label:
        # Unknown PascalCase keys (typos / future events we haven't mapped
        # yet) are skipped — codex won't match an unmapped label in
        # hooks.state either, so pre-trusting them is wasted work.
        continue
    for gi, group in enumerate(groups or []):
        matcher = group.get('matcher')
        for hi, h in enumerate(group.get('hooks') or []):
            if h.get('type') != 'command':
                continue
            if not any(d['event'] == event_pascal and d['group'] == group for d in expected):
                continue
            command = h.get('command') or ''
            if not command.strip():
                continue
            t = h.get('timeout')
            timeout_sec = max(1, int(t)) if t is not None else 600
            status_message = h.get('statusMessage')
            digest = compute_hash(label, matcher, command, timeout_sec, status_message)
            for target in targets:
                state_entries[f"{target}:{label}:{gi}:{hi}"] = digest

known_hashes = {d['hash'] for d in expected}
disabled_identities = {(os.path.normcase(key_file(key) or ""), trusted_hashes.get(key)) for key in disabled_keys}
resolved_keys = set()
if '--disabled' in sys.argv:
    # Capture disables before install changes positions. A disabled entry need
    # not have a trusted_hash yet; its exact old definition supplies identity.
    for key in disabled_keys:
        if trusted_hashes.get(key) not in known_hashes and key in state_entries:
            disabled_identities.add((os.path.normcase(key_file(key) or ""), state_entries[key]))
            resolved_keys.add(key)
    print(json.dumps({'identities': list(disabled_identities), 'resolvedKeys': list(resolved_keys)}))
    sys.exit(0)
if '--disabled-identities' in sys.argv:
    snapshot = json.loads(sys.argv[sys.argv.index('--disabled-identities') + 1])
    if isinstance(snapshot, dict):
        resolved_keys.update(snapshot['resolvedKeys'])
        snapshot = snapshot['identities']
    disabled_identities.update(tuple(value) for value in snapshot)
for key in disabled_keys:
    if key in state_entries and key not in resolved_keys and trusted_hashes.get(key) not in known_hashes:
        disabled_identities.add((os.path.normcase(key_file(key) or ""), state_entries[key]))
def owned(key):
    path = key_file(key)
    if key in state_entries:
        return True
    # Paths alone never establish ownership, including deleted aliases.
    return (path in managed or bool(ACCOUNT_HOME_RE.search(path or ''))) and trusted_hashes.get(key) in known_hashes

# Strip the entries this install owns (see `owned`) and the bare
# [hooks.state] header; rewrite ours from scratch so stale hashes don't
# accumulate. Every other line, other trust entries included, is kept.
section_re = re.compile(r'^\s*\[\s*([^\]]+?)\s*\]\s*$')
placed_identities = {(os.path.normcase(key_file(key) or ""), digest) for key, digest in state_entries.items()}
out, dropping = [], False
for line in text.splitlines():
    m = state_re.match(line)
    if m:
        key = unescape(m.group(1))
        identity = (os.path.normcase(key_file(key) or ""), trusted_hashes.get(key))
        placed = '--uninstall' not in sys.argv and (key in state_entries or identity in placed_identities)
        dropping = owned(key) and ('--uninstall' in sys.argv or key not in disabled_keys or placed)
        if dropping:
            continue
    else:
        m = section_re.match(line)
        if m:
            dropping = m.group(1).strip() == 'hooks.state'
            if dropping:
                continue
    if not dropping:
        out.append(line)
while out and not out[-1].strip():
    out.pop()
text_clean = ('\n'.join(out) + '\n') if out else ''

def toml_quoted_key(s: str) -> str:
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'

parts = [text_clean]
if state_entries and '--uninstall' not in sys.argv:
    parts.append('\n')
    for key in sorted(state_entries.keys()):
        parts.append(f'[hooks.state.{toml_quoted_key(key)}]\n')
        parts.append('enabled = false\n' if (os.path.normcase(key_file(key) or ""), state_entries[key]) in disabled_identities else 'enabled = true\n')
        parts.append(f'trusted_hash = "{state_entries[key]}"\n')

# Bytes, not text: a Windows interpreter would write cp1252 and CRLF.
sys.stdout.buffer.write(''.join(parts).encode('utf-8'))
