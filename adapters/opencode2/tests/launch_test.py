import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

from jsonschema import Draft202012Validator


ADAPTER = Path(__file__).resolve().parents[1]
ROOT = ADAPTER.parents[1]
LAUNCHER = str(ADAPTER / "opencode2-launch.sh")
HEAD = ["env", "OPENCODE_DISABLE_AUTOUPDATE=1"]


def run(script, *args, stdin=None):
    result = subprocess.run(
        ["bash", str(ADAPTER / script), *args],
        input=stdin,
        check=True,
        capture_output=True,
        text=True,
    )
    return json.loads(result.stdout)


def launch(flags):
    return run("build_launch_command.sh", flags if isinstance(flags, str) else json.dumps(flags))["command"]


def resume(session_id, flags):
    return run("build_resume_command.sh", session_id, json.dumps(flags))["command"]


class LaunchCommandTests(unittest.TestCase):
    def test_launcher_schema_and_options(self):
        launcher = json.loads((ADAPTER / "launcher_options.json").read_text())
        schema = json.loads((ROOT / "schemas/methods/launcher_options.schema.json").read_text())
        Draft202012Validator(schema).validate(launcher)
        opts = {row["key"]: row for row in launcher["options"]}

        effort = opts["effort"]
        self.assertEqual(effort["choices"], ["none", "minimal", "low", "medium", "high", "xhigh", "max"])
        self.assertEqual(effort["default"], "")
        self.assertNotIn("--verbose", effort["description"])

        model_values = [c["value"] if isinstance(c, dict) else c for c in opts["model"]["choices"]]
        self.assertIn("google-ai-plan/gemini-4-hydrogen", model_values)
        self.assertIn("google-ai-plan/gemini-4-neon", model_values)
        self.assertIn("opencode/big-pickle", model_values)

        efforts = {c["value"]: c.get("efforts") for c in opts["model"]["choices"] if isinstance(c, dict)}
        self.assertEqual(efforts["google-ai-plan/gemini-4-hydrogen"], ["low", "medium", "high", "xhigh"])
        self.assertEqual(efforts["google-ai-plan/gemini-4-neon"], ["low", "medium", "high", "xhigh"])
        self.assertEqual(efforts["google-ai-plan/gemini-4-carbon"], ["low", "medium", "high"])
        self.assertEqual(efforts["google-ai-plan/gemini-3.5-flash-lite"], ["minimal", "low", "medium", "high"])

        codemode_values = [c["value"] for c in opts["codeMode"]["choices"]]
        self.assertEqual(codemode_values, ["full", "repl", "agents"])
        self.assertEqual(opts["codeMode"]["default"], "")

        # Removed 1.x root flags and --server (conflicts with forced --standalone) must not be suggested.
        suggested = {row["flag"] for row in launcher.get("suggestedFlags", [])}
        for removed in ("--agent", "--model", "--fork", "--pure", "--port", "--hostname", "--cors", "--server"):
            self.assertNotIn(removed, suggested)

    def test_bare_and_passthrough_flags_invoke_opencode2_standalone(self):
        cases = [
            ({}, []),
            ({"autoApprove": True}, ["--auto"]),
            ({"permissionMode": "auto"}, ["--auto"]),
            ({"extraArgs": "--log-level debug  --print-logs"}, ["--log-level", "debug", "--print-logs"]),
            ({"autoApprove": False, "model": "", "agent": "", "codeMode": "", "extraArgs": ""}, []),
        ]
        for flags, tail in cases:
            with self.subTest(flags=flags):
                self.assertEqual(launch(flags), HEAD + ["opencode2", "--standalone"] + tail)

    def test_malformed_flags_fall_back_to_bare_launch(self):
        for flags in ("not json", "[]", '"string"'):
            with self.subTest(flags=flags):
                self.assertEqual(launch(flags), HEAD + ["opencode2", "--standalone"])

    def test_model_agent_and_2x_features_never_emit_removed_cli_flags(self):
        cmd = launch({
            "model": "google-ai-plan/gemini-4-neon",
            "effort": "high",
            "agent": "plan",
            "codeMode": "agents",
            "todo": True,
            "sessionSearch": True,
            "compactionJobs": True,
            "autoApprove": True,
            "extraArgs": "--log-level warn",
        })
        self.assertNotIn("--model", cmd)
        self.assertNotIn("--agent", cmd)
        self.assertEqual(
            cmd,
            HEAD + [
                LAUNCHER,
                "--atrium-model", "google-ai-plan/gemini-4-neon",
                "--atrium-effort", "high",
                "--atrium-agent", "plan",
                "--atrium-codemode", "agents",
                "--atrium-todo",
                "--atrium-session-search",
                "--atrium-compaction-jobs",
                "--",
                "--auto",
                "--log-level", "warn",
            ],
        )

    def test_effort_requires_model_and_safe_token(self):
        for flags in (
            {"effort": "high"},
            {"effort": "hi gh", "model": "a/b"},
            {"effort": "high;rm", "model": "a/b"},
            {"effort": 3, "model": "a/b"},
        ):
            with self.subTest(flags=flags):
                self.assertNotIn("--atrium-effort", launch(flags))

    def test_invalid_codemode_values_are_ignored(self):
        for value in ("", "unknown", "full;rm", True):
            with self.subTest(value=value):
                self.assertEqual(launch({"codeMode": value}), HEAD + ["opencode2", "--standalone"])

    def test_resume_survives_posix_quoting_and_mirrors_launch(self):
        command = resume("ses_1", {})
        self.assertEqual(command, HEAD + ["opencode2", "--standalone", "--session", "ses_1"])
        quoted = " ".join("'" + word.replace("'", "'\\''") + "'" for word in command)
        result = subprocess.run(
            ["bash", "-c", quoted.replace("'opencode2'", "'true'", 1)],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

        resumed = resume('ses_"1', {
            "model": "google-ai-plan/gemini-4-hydrogen",
            "effort": "low",
            "agent": "plan",
            "codeMode": "repl",
            "autoApprove": True,
        })
        self.assertEqual(
            resumed,
            HEAD + [
                LAUNCHER,
                "--atrium-model", "google-ai-plan/gemini-4-hydrogen",
                "--atrium-effort", "low",
                "--atrium-agent", "plan",
                "--atrium-codemode", "repl",
                "--",
                "--auto",
                "--session", 'ses_"1',
            ],
        )


class LaunchWrapperTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        stub = Path(cls.tmp.name) / "opencode2"
        stub.write_text(
            "#!/usr/bin/env bash\n"
            "m=\"${XDG_STATE_HOME-}/opencode/model.json\"\n"
            "echo appended >> \"${XDG_STATE_HOME-}/opencode/prompt-history.jsonl\"\n"
            "jq -nc --arg args \"$*\" --arg cfg \"${OPENCODE_CONFIG_CONTENT-}\" "
            "--arg xdg \"${XDG_STATE_HOME-}\" --arg real \"${ATRIUM_OC2_REAL_XDG_STATE_HOME-unset}\" --slurpfile mj <(cat \"$m\" 2>/dev/null || echo '{}') "
            "'{$args, $cfg, $xdg, $real, variant: ($mj[0].variant // {}), kv: ($xdg != \"\" and ($xdg | test(\"atrium-opencode2-state\")))}'\n"
        )
        stub.chmod(stub.stat().st_mode | stat.S_IXUSR)
        cls.path = f"{cls.tmp.name}{os.pathsep}{os.environ['PATH']}"

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def wrap(self, *args, config=None):
        env = {**os.environ, "PATH": self.path}
        env.pop("OPENCODE_CONFIG_CONTENT", None)
        if config is not None:
            env["OPENCODE_CONFIG_CONTENT"] = config
        result = subprocess.run(
            ["bash", LAUNCHER, *args],
            env=env,
            check=True,
            capture_output=True,
            text=True,
        )
        return json.loads(result.stdout)

    def test_sets_google_ultra_model_and_effort_in_config_content(self):
        out = self.wrap("--atrium-model", "google-ai-plan/gemini-4-neon", "--atrium-effort", "high", "--", "--auto")
        self.assertEqual(out["args"], "--standalone --auto")
        self.assertEqual(json.loads(out["cfg"]), {"model": "google-ai-plan/gemini-4-neon#high"})

    def _state_wrap(self, real_state, *args, extra_env=None):
        env = {**os.environ, "PATH": self.path, "XDG_STATE_HOME": str(real_state), "TMPDIR": str(real_state.parent)}
        env.update(extra_env or {})
        env.pop("OPENCODE_CONFIG_CONTENT", None)
        r = subprocess.run(["bash", LAUNCHER, *args], env=env, check=True, capture_output=True, text=True)
        return json.loads(r.stdout)

    def test_requested_effort_beats_remembered_variant_per_model(self):
        with tempfile.TemporaryDirectory() as d:
            real = Path(d) / "state"
            (real / "opencode").mkdir(parents=True)
            original = '{"variant":{"google-ai-plan/gemini-4-hydrogen":"high","other/x":"low"}}'
            (real / "opencode" / "model.json").write_text(original)
            (real / "opencode" / "kv.json").write_text("{}")
            for model, effort in [("google-ai-plan/gemini-4-hydrogen", "medium"), ("google-ai-plan/gemini-4-neon", "xhigh")]:
                out = self._state_wrap(real, "--atrium-model", model, "--atrium-effort", effort, "--")
                self.assertTrue(out["kv"])
                self.assertEqual(out["variant"][model], effort)
                self.assertEqual(out["variant"]["other/x"], "low")
                self.assertEqual(json.loads(out["cfg"])["model"], f"{model}#{effort}")
            self.assertEqual((real / "opencode" / "model.json").read_text(), original)

    def test_effort_without_model_or_effort_leaves_state_home_alone(self):
        with tempfile.TemporaryDirectory() as d:
            real = Path(d) / "state"
            (real / "opencode").mkdir(parents=True)
            out = self._state_wrap(real, "--atrium-model", "a/b", "--")
            self.assertEqual(out["xdg"], str(real))

    @staticmethod
    def _alive(out):
        # the stub exits right away; pin its dir to this live test process
        Path(out["xdg"], "pid").write_text(str(os.getpid()))

    def test_concurrent_launches_keep_their_own_state(self):
        with tempfile.TemporaryDirectory() as d:
            real = Path(d) / "state"
            (real / "opencode").mkdir(parents=True)
            (real / "opencode" / "model.json").write_text('{"variant":{}}')
            m = "google-ai-plan/gemini-4-hydrogen"
            a = self._state_wrap(real, "--atrium-model", m, "--atrium-effort", "medium", "--")
            self._alive(a)
            b = self._state_wrap(real, "--atrium-model", m, "--atrium-effort", "medium", "--")
            self.assertNotEqual(a["xdg"], b["xdg"])
            self.assertEqual(json.loads(Path(a["xdg"], "opencode", "model.json").read_text())["variant"][m], "medium")
            self.assertEqual(oct(Path(a["xdg"]).stat().st_mode & 0o777), "0o700")

    def test_dead_pid_dirs_are_pruned_live_ones_kept(self):
        with tempfile.TemporaryDirectory() as d:
            real = Path(d) / "state"
            (real / "opencode").mkdir(parents=True)
            pool = Path(d) / f"atrium-opencode2-state-{os.getuid()}"
            dead, live = pool / "s.dead", pool / "s.live"
            for p, pid in ((dead, "999999"), (live, str(os.getpid()))):
                p.mkdir(parents=True)
                (p / "pid").write_text(pid)
            self._state_wrap(real, "--atrium-model", "a/b", "--atrium-effort", "low", "--")
            self.assertFalse(dead.exists())
            self.assertTrue(live.exists())

    def test_nested_launch_resolves_real_state_and_keeps_parent_dir(self):
        with tempfile.TemporaryDirectory() as d:
            real = Path(d) / "state"
            (real / "opencode").mkdir(parents=True)
            (real / "opencode" / "model.json").write_text('{"variant":{"a/b":"high"}}')
            outer = self._state_wrap(real, "--atrium-model", "a/b", "--atrium-effort", "low", "--")
            self.assertEqual(outer["real"], str(real))
            self._alive(outer)
            inner = self._state_wrap(
                Path(outer["xdg"]), "--atrium-model", "a/b", "--atrium-effort", "medium", "--",
                extra_env={"ATRIUM_OC2_REAL_XDG_STATE_HOME": outer["real"], "TMPDIR": str(real.parent)},
            )
            self.assertEqual(inner["real"], str(real))
            self.assertEqual(inner["variant"]["a/b"], "medium")
            self.assertTrue(Path(outer["xdg"], "opencode", "model.json").is_file())

    def test_users_prompt_history_and_files_are_never_linked_or_touched(self):
        with tempfile.TemporaryDirectory() as d:
            real = Path(d) / "state"
            (real / "opencode" / "prompt-media").mkdir(parents=True)
            hist = real / "opencode" / "prompt-history.jsonl"
            hist.write_text("mine\n")
            (real / "opencode" / "service.json").write_text("{}")
            (real / "opencode" / "model.json").write_text("{}")
            out = self._state_wrap(real, "--atrium-model", "a/b", "--atrium-effort", "low", "--")
            self.assertEqual(hist.read_text(), "mine\n")
            priv = Path(out["xdg"], "opencode")
            self.assertEqual(sorted(p.name for p in priv.iterdir() if p.is_symlink()), [])
            self.assertFalse((priv / "service.json").exists())
            self.assertFalse((priv / "prompt-media").exists())

    def test_linux_unset_xdg_state_home_uses_home_default_and_reports_it_empty(self):
        with tempfile.TemporaryDirectory() as d:
            home = Path(d) / "home"
            (home / ".local" / "state" / "opencode").mkdir(parents=True)
            (home / ".local" / "state" / "opencode" / "model.json").write_text('{"variant":{"a/b":"high"}}')
            env = {**os.environ, "PATH": self.path, "HOME": str(home), "TMPDIR": d}
            for k in ("XDG_STATE_HOME", "ATRIUM_OC2_REAL_XDG_STATE_HOME", "OPENCODE_CONFIG_CONTENT"):
                env.pop(k, None)
            r = subprocess.run(["bash", LAUNCHER, "--atrium-model", "a/b", "--atrium-effort", "low", "--"],
                               env=env, check=True, capture_output=True, text=True)
            out = json.loads(r.stdout)
            self.assertEqual(out["real"], "")
            self.assertEqual(out["variant"]["a/b"], "low")

    def test_inline_model_variant_without_effort_flag_still_overrides(self):
        with tempfile.TemporaryDirectory() as d:
            real = Path(d) / "state"
            (real / "opencode").mkdir(parents=True)
            (real / "opencode" / "model.json").write_text('{"variant":{"a/b":"high"}}')
            out = self._state_wrap(real, "--atrium-model", "a/b#medium", "--")
            self.assertEqual(out["variant"]["a/b"], "medium")

    def test_sets_agent_model_and_merges_existing_config(self):
        existing = {"provider": {"atrium_x": {"name": "X"}}, "agents": {"plan": {"mode": "primary"}}}
        out = self.wrap(
            "--atrium-model", "google-ai-plan/gemini-4-hydrogen",
            "--atrium-effort", "xhigh",
            "--atrium-agent", "plan",
            "--atrium-codemode", "agents",
            "--atrium-todo",
            "--atrium-session-search",
            "--atrium-compaction-jobs",
            "--",
            "--session", "ses_42",
            config=json.dumps(existing),
        )
        self.assertEqual(out["args"], "--standalone --session ses_42")
        self.assertEqual(
            json.loads(out["cfg"]),
            {
                "provider": {"atrium_x": {"name": "X"}},
                "model": "google-ai-plan/gemini-4-hydrogen#xhigh",
                "default_agent": "plan",
                "agents": {
                    "plan": {
                        "mode": "primary",
                        "model": "google-ai-plan/gemini-4-hydrogen#xhigh",
                    }
                },
                "experimental": {
                    "full_codemode": True,
                    "codemode_repl": True,
                    "codemode_agents": True,
                    "todo": True,
                    "sqlite_fts": True,
                    "compaction_jobs": True,
                },
            },
        )

    def test_codemode_levels(self):
        full = self.wrap("--atrium-codemode", "full", "--")
        self.assertEqual(json.loads(full["cfg"]), {"experimental": {"full_codemode": True}})
        repl = self.wrap("--atrium-codemode", "repl", "--")
        self.assertEqual(json.loads(repl["cfg"]), {"experimental": {"full_codemode": True, "codemode_repl": True}})

    def test_preserves_unparseable_existing_config(self):
        self.assertEqual(self.wrap("--atrium-model", "a/b", "--", config="not json")["cfg"], "not json")
        self.assertEqual(self.wrap("--atrium-model", "a/b", "--", config="[]")["cfg"], "[]")


class NormalizerTests(unittest.TestCase):
    def normalize(self, payload):
        return run("normalize-hook-payload.sh", "post-tool-use", stdin=json.dumps(payload))

    def test_v2_path_and_patch_renames(self):
        edit = self.normalize({"tool": "edit", "args": {"path": "/repo/a.ts"}})
        self.assertEqual(edit["_atrium"], {"writeKind": "edit", "filePaths": ["/repo/a.ts"], "lineStart": None, "lineEnd": None})

        write = self.normalize({"tool": "write", "args": {"path": "/repo/b.ts", "content": "hi"}})
        self.assertEqual(write["_atrium"], {"writeKind": "write", "filePaths": ["/repo/b.ts"], "lineStart": None, "lineEnd": None})

        patch = self.normalize({"tool": "patch", "args": {"patchText": "*** Begin Patch"}})
        self.assertEqual(patch["_atrium"], {"writeKind": "patch", "filePaths": [], "lineStart": None, "lineEnd": None})

    def test_v1_fallbacks_and_non_write_passthrough(self):
        legacy_edit = self.normalize({"tool": "edit", "args": {"filePath": "/repo/old.ts"}})
        self.assertEqual(legacy_edit["_atrium"]["filePaths"], ["/repo/old.ts"])

        legacy_patch = self.normalize({"tool": "apply_patch", "args": {"patchText": "***"}})
        self.assertEqual(legacy_patch["_atrium"]["writeKind"], "patch")

        read = self.normalize({"tool": "read", "args": {"path": "/repo/a.ts"}})
        self.assertNotIn("_atrium", read)


class HookCoexistenceTests(unittest.TestCase):
    def test_coexistence_with_opencode_1x_hooks_does_not_register_directory(self):
        v1 = ROOT / "adapters/opencode"
        v2 = ADAPTER
        with tempfile.TemporaryDirectory() as home:
            env = {**os.environ, "HOME": home}
            subprocess.run(["bash", str(v1 / "hooks.sh"), "install"], env=env, check=True, capture_output=True)
            subprocess.run(["bash", str(v2 / "hooks.sh"), "install"], env=env, check=True, capture_output=True)

            st1 = json.loads(subprocess.run(["bash", str(v1 / "hooks.sh"), "status"], env=env, check=True, capture_output=True, text=True).stdout)
            st2 = json.loads(subprocess.run(["bash", str(v2 / "hooks.sh"), "status"], env=env, check=True, capture_output=True, text=True).stdout)
            self.assertTrue(st1["installed"])
            self.assertTrue(st2["installed"])

            cfg = json.loads((Path(home) / ".config/opencode/opencode.json").read_text())
            self.assertEqual(cfg.get("plugin"), [f"file://{home}/.config/opencode/plugins/atrium.js"])

            subprocess.run(["bash", str(v1 / "tests/install.assert.sh"), "opencode"], env=env, check=True, capture_output=True)
            subprocess.run(["bash", str(v2 / "tests/install.assert.sh"), "opencode2"], env=env, check=True, capture_output=True)

            subprocess.run(["bash", str(v2 / "hooks.sh"), "uninstall"], env=env, check=True, capture_output=True)
            st1_after = json.loads(subprocess.run(["bash", str(v1 / "hooks.sh"), "status"], env=env, check=True, capture_output=True, text=True).stdout)
            st2_after = json.loads(subprocess.run(["bash", str(v2 / "hooks.sh"), "status"], env=env, check=True, capture_output=True, text=True).stdout)
            self.assertTrue(st1_after["installed"])
            self.assertFalse(st2_after["installed"])


class InstallUpgradeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        manifest = json.loads((ADAPTER / "adapter.json").read_text())
        cls.macos_cmd = manifest["install"]["macos"]["cmd"]
        cls.linux_cmd = manifest["install"]["linux"]["cmd"]

    def make_exec(self, path: Path, body: str):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(body)
        path.chmod(0o755)

    def run_install(self, cmd: str, home: Path, extra_path: Path, extra_env=None):
        env = {
            "HOME": str(home),
            "PATH": f"{extra_path}:/usr/bin:/bin",
        }
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ["bash", "-c", cmd],
            env=env,
            capture_output=True,
            text=True,
        )

    def test_fresh_install_runs_npm_and_never_falls_back_to_dot_local(self):
        for platform, cmd in (("macos", self.macos_cmd), ("linux", self.linux_cmd)):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                home = root / "home"
                home.mkdir()
                bins = root / "bin"
                log = root / "npm.log"
                self.make_exec(bins / "npm", f'#!/bin/sh\necho "npm $*" >> "{log}"\nexit 0\n')
                res = self.run_install(cmd, home, bins)
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(log.read_text().strip(), "npm install -g --allow-scripts=@opencode/cli @opencode/cli")

                # On npm failure, fail plainly and NEVER retry into ~/.local.
                log.write_text("")
                self.make_exec(bins / "npm", f'#!/bin/sh\necho "npm $*" >> "{log}"\nexit 1\n')
                fail = self.run_install(cmd, home, bins)
                self.assertNotEqual(fail.returncode, 0)
                self.assertIn("failed", fail.stderr)
                self.assertEqual(len(log.read_text().strip().splitlines()), 1)
                self.assertFalse((home / ".local").exists())

    def setUp(self):
        manifest = json.loads((ADAPTER / "adapter.json").read_text())
        self.update_cmd = manifest["updateCommand"]

    def test_upgrade_from_npm_1x_uninstalls_then_installs_in_same_prefix(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            home.mkdir()
            prefix = root / "npm-prefix"
            log = root / "npm.log"
            target = prefix / "lib/node_modules/opencode-ai/bin/opencode"
            self.make_exec(target, '#!/bin/sh\n[ "$1" = --version ] && echo "1.19.6"\n')
            (prefix / "bin").mkdir(parents=True, exist_ok=True)
            (prefix / "bin/opencode").symlink_to("../lib/node_modules/opencode-ai/bin/opencode")
            v2_target = prefix / "lib/node_modules/@opencode/cli/bin/opencode"
            self.make_exec(
                prefix / "bin/npm",
                f'#!/bin/sh\n'
                f'echo "npm $*" >> "{log}"\n'
                f'if [ "$1" = install ]; then\n'
                f'  mkdir -p "{v2_target.parent}"\n'
                f'  printf \'#!/bin/sh\\n[ "$1" = --version ] && echo "opencode v2.5.1"\\n\' > "{v2_target}"\n'
                f'  chmod +x "{v2_target}"\n'
                f'  ln -sf "../lib/node_modules/@opencode/cli/bin/opencode" "{prefix}/bin/opencode"\n'
                f'  ln -sf "../lib/node_modules/@opencode/cli/bin/opencode" "{prefix}/bin/opencode2"\n'
                f'fi\n'
                f'exit 0\n',
            )

            res = self.run_install(self.macos_cmd, home, prefix / "bin")
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("replaces your existing OpenCode 1 install", res.stdout)
            lines = log.read_text().strip().splitlines()
            expected_prefix = str(prefix)
            self.assertEqual(lines, [
                f"npm uninstall -g --prefix {expected_prefix} opencode-ai",
                f"npm install -g --allow-scripts=@opencode/cli --prefix {expected_prefix} @opencode/cli",
            ])
            # @opencode/cli already installed bin/opencode2 on PATH, so no ~/.opencode wrapper needed.
            self.assertFalse((home / ".opencode/bin/opencode2").exists())

    def test_upgrade_from_homebrew_core_and_tap_creates_opencode2_wrapper(self):
        for tap, expected_cmds in (
            ("homebrew/core", ["brew upgrade opencode"]),
            ("anomalyco/tap", ["brew uninstall opencode", "brew install anomalyco/tap/opencode-v2"]),
        ):
            with self.subTest(tap=tap), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                home = root / "home"
                home.mkdir()
                brew_root = root / "homebrew"
                log = root / "brew.log"
                cellar_bin = brew_root / "Cellar/opencode/1.19.6/bin/opencode"
                self.make_exec(cellar_bin, '#!/bin/sh\n[ "$1" = --version ] && echo "1.19.6"\n')
                receipt = brew_root / "Cellar/opencode/1.19.6/INSTALL_RECEIPT.json"
                receipt.write_text(json.dumps({"source": {"tap": tap}}))
                (brew_root / "bin").mkdir(parents=True, exist_ok=True)
                (brew_root / "bin/opencode").symlink_to("../Cellar/opencode/1.19.6/bin/opencode")
                v2_cellar = brew_root / "Cellar/opencode/2.5.1/bin/opencode"
                self.make_exec(
                    brew_root / "bin/brew",
                    f'#!/bin/sh\n'
                    f'echo "brew $*" >> "{log}"\n'
                    f'if [ "$1" = upgrade ] || [ "$1" = install ]; then\n'
                    f'  mkdir -p "{v2_cellar.parent}"\n'
                    f'  printf \'#!/bin/sh\\n[ "$1" = --version ] && echo "opencode v2.5.1"\\n\' > "{v2_cellar}"\n'
                    f'  chmod +x "{v2_cellar}"\n'
                    f'  ln -sf "../Cellar/opencode/2.5.1/bin/opencode" "{brew_root}/bin/opencode"\n'
                    f'fi\n'
                    f'exit 0\n',
                )

                res = self.run_install(self.macos_cmd, home, brew_root / "bin")
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertIn("replaces your existing OpenCode 1 install", res.stdout)
                self.assertEqual(log.read_text().strip().splitlines(), expected_cmds)
                shim = home / ".opencode/bin/opencode2"
                self.assertTrue(shim.is_file())
                self.assertFalse(shim.is_symlink())
                self.assertIn(f"# target={brew_root / 'bin/opencode'}", shim.read_text())
                ver_out = subprocess.run([str(shim), "--version"], capture_output=True, text=True, check=True)
                self.assertEqual(ver_out.stdout.strip(), "opencode v2.5.1")

    def test_homebrew_wrapper_routes_check_update_and_update_command(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            home.mkdir()
            brew_root = root / "homebrew"
            curl_log = root / "curl.log"
            brew_log = root / "brew.log"
            cellar_bin = brew_root / "Cellar/opencode/2.5.0/bin/opencode"
            self.make_exec(cellar_bin, '#!/bin/sh\n[ "$1" = --version ] && echo "opencode v2.5.0"\n')
            (brew_root / "Cellar/opencode/2.5.0/INSTALL_RECEIPT.json").write_text(
                json.dumps({"source": {"tap": "homebrew/core"}})
            )
            (brew_root / "bin").mkdir(parents=True, exist_ok=True)
            (brew_root / "bin/opencode").symlink_to("../Cellar/opencode/2.5.0/bin/opencode")
            self.make_exec(brew_root / "bin/brew", f'#!/bin/sh\necho "brew $*" >> "{brew_log}"\nexit 0\n')
            # Create the wrapper via the real "already 2.x" install path.
            res = self.run_install(self.macos_cmd, home, brew_root / "bin")
            self.assertEqual(res.returncode, 0, res.stderr)
            shim_dir = home / ".opencode/bin"
            self.assertFalse((shim_dir / "opencode2").is_symlink())

            self.make_exec(
                brew_root / "bin/curl",
                f'#!/bin/sh\nfor a in "$@"; do last="$a"; done\necho "$last" >> "{curl_log}"\necho \'{{"versions":{{"stable":"2.5.1"}}}}\'\n',
            )
            env = {**os.environ, "HOME": str(home), "PATH": f"{shim_dir}:{brew_root / 'bin'}:/opt/homebrew/bin:/usr/bin:/bin"}
            out = json.loads(subprocess.run(["bash", str(ADAPTER / "check_update.sh")], env=env, capture_output=True, text=True, check=True).stdout)
            self.assertEqual(out, {"installedVersion": "2.5.0", "latestVersion": "2.5.1", "updateAvailable": True})
            self.assertEqual(curl_log.read_text().strip(), "https://formulae.brew.sh/api/formula/opencode.json")

            upd = subprocess.run(self.update_cmd, env=env, capture_output=True, text=True, check=True)
            self.assertEqual(upd.returncode, 0)
            self.assertEqual(brew_log.read_text().strip(), "brew upgrade opencode")

    def test_upgrade_from_mise_1x_path_activation_targets_mise_shim_not_versioned_install(self):
        for plugin, expected in (
            ("opencode", ["mise upgrade --bump opencode"]),
            ("npm:opencode-ai", ["mise unuse -g npm:opencode-ai", "mise use -g npm:@opencode/cli@latest"]),
        ):
            with self.subTest(plugin=plugin), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                home = root / "home"
                home.mkdir()
                mise_data = root / "share/mise"
                shims = mise_data / "shims"
                log = root / "mise.log"
                old_bin = mise_data / "installs/opencode/1.19.6/bin/opencode"
                v250_bin = mise_data / "installs/opencode/2.5.0/bin/opencode"
                v246_bin = mise_data / "installs/opencode/2.4.6/bin/opencode"
                self.make_exec(old_bin, '#!/bin/sh\n[ "$1" = --version ] && echo "1.19.6"\n')
                state_file = root / "mise-current"
                state_file.write_text(str(old_bin))
                stubs = root / "stubs"
                self.make_exec(
                    stubs / "mise",
                    f'#!/bin/sh\n'
                    f'prog="$(basename "$0")"\n'
                    f'if [ "$prog" != "mise" ]; then\n'
                    f'  if [ "$prog" != "opencode" ] && [ "$prog" != "opencode2" ]; then\n'
                    f'    echo "mise ERROR $prog is not a valid shim" >&2; exit 1\n'
                    f'  fi\n'
                    f'  exec "$(cat "{state_file}")" "$@"\n'
                    f'fi\n'
                    f'if [ "$1" = which ] && [ "$2" = --plugin ]; then echo "{plugin}"; exit 0; fi\n'
                    f'if [ "$1" = which ]; then cat "{state_file}"; exit 0; fi\n'
                    f'echo "mise $*" >> "{log}"\n'
                    f'if [ "$1" = upgrade ] || [ "$1" = use ]; then\n'
                    f'  mkdir -p "{v250_bin.parent}"\n'
                    f'  printf \'#!/bin/sh\\n[ "$1" = --version ] && echo "opencode v2.5.0"\\n\' > "{v250_bin}"\n'
                    f'  chmod +x "{v250_bin}"\n'
                    f'  printf "%s" "{v250_bin}" > "{state_file}"\n'
                    f'fi\n'
                    f'exit 0\n',
                )
                # Real mise maintains $MISE_DATA_DIR/shims/opencode even in PATH-activation mode.
                shims.mkdir(parents=True, exist_ok=True)
                (shims / "opencode").symlink_to(stubs / "mise")

                # PATH holds installs/opencode/1.19.6/bin (no shims on PATH).
                res = self.run_install(self.macos_cmd, home, Path(f"{old_bin.parent}:{stubs}"))
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertIn("replaces your existing OpenCode 1 install", res.stdout)
                self.assertEqual(log.read_text().strip().splitlines(), expected)
                shim = home / ".opencode/bin/opencode2"
                self.assertTrue(shim.is_file())
                self.assertFalse(shim.is_symlink())
                shim_text = shim.read_text()
                self.assertNotIn("/mise/installs/", shim_text)
                self.assertIn(f"# target={shims / 'opencode'}", shim_text)
                ver_out = subprocess.run([str(shim), "--version"], capture_output=True, text=True, check=True)
                self.assertEqual(ver_out.stdout.strip(), "opencode v2.5.0")

                # Switching active version to 2.4.6 and pruning 2.5.0 keeps opencode2 working.
                self.make_exec(v246_bin, '#!/bin/sh\n[ "$1" = --version ] && echo "opencode v2.4.6"\n')
                state_file.write_text(str(v246_bin))
                v250_bin.unlink()
                ver_after_prune = subprocess.run([str(shim), "--version"], capture_output=True, text=True, check=True)
                self.assertEqual(ver_after_prune.stdout.strip(), "opencode v2.4.6")

    def test_reinstall_repairs_dead_atrium_wrapper_in_mise_path_mode(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            home.mkdir()
            mise_data = root / "share/mise"
            shims = mise_data / "shims"
            stubs = root / "stubs"
            v246_bin = mise_data / "installs/opencode/2.4.6/bin/opencode"
            self.make_exec(v246_bin, '#!/bin/sh\n[ "$1" = --version ] && echo "opencode v2.4.6"\n')
            self.make_exec(
                stubs / "mise",
                f'#!/bin/sh\n'
                f'prog="$(basename "$0")"\n'
                f'if [ "$prog" != "mise" ]; then\n'
                f'  [ "$prog" = "opencode" ] || {{ echo "mise ERROR $prog is not a valid shim" >&2; exit 1; }}\n'
                f'  exec "{v246_bin}" "$@"\n'
                f'fi\n'
                f'exit 0\n',
            )
            shims.mkdir(parents=True, exist_ok=True)
            (shims / "opencode").symlink_to(stubs / "mise")

            # Simulate a dead atrium wrapper left behind after `mise prune` removed 2.5.0.
            dead_target = mise_data / "installs/opencode/2.5.0/bin/opencode"
            shim = home / ".opencode/bin/opencode2"
            self.make_exec(
                shim,
                f"#!/bin/sh\n# atrium-opencode2-shim\n# target={dead_target}\nexec '{dead_target}' \"$@\"\n",
            )
            broken = subprocess.run([str(shim), "--version"], capture_output=True, text=True)
            self.assertNotEqual(broken.returncode, 0)

            # Re-running Install (even with ~/.opencode/bin on PATH) repairs the dead
            # atrium wrapper and redirects it to $MISE_DATA_DIR/shims/opencode.
            res = self.run_install(self.macos_cmd, home, Path(f"{shim.parent}:{v246_bin.parent}:{stubs}"))
            self.assertEqual(res.returncode, 0, res.stderr)
            repaired_text = shim.read_text()
            self.assertNotIn("/mise/installs/", repaired_text)
            self.assertIn(f"# target={shims / 'opencode'}", repaired_text)
            fixed = subprocess.run([str(shim), "--version"], capture_output=True, text=True, check=True)
            self.assertEqual(fixed.stdout.strip(), "opencode v2.4.6")

    def test_mise_argv0_shim_wrapper_runs_for_upgrade_and_already_2x(self):
        for initial_version, expect_upgrade in (("1.19.6", True), ("2.5.0", False)):
            with self.subTest(initial_version=initial_version), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                home = root / "home"
                home.mkdir()
                mise_data = root / "share/mise"
                shims = mise_data / "shims"
                stubs = root / "stubs"
                log = root / "mise.log"
                ver_file = root / "version"
                ver_file.write_text(initial_version)

                # Real mise dispatches shims by basename(argv[0]) and rejects `opencode2`.
                self.make_exec(
                    stubs / "mise",
                    f'#!/bin/sh\n'
                    f'prog="$(basename "$0")"\n'
                    f'if [ "$prog" != "mise" ]; then\n'
                    f'  if [ "$prog" != "opencode" ]; then\n'
                    f'    echo "mise ERROR $prog is not a valid shim" >&2\n'
                    f'    exit 1\n'
                    f'  fi\n'
                    f'  if [ "$1" = --version ]; then\n'
                    f'    printf "opencode v%s\\n" "$(cat "{ver_file}")"\n'
                    f'    exit 0\n'
                    f'  fi\n'
                    f'  exit 0\n'
                    f'fi\n'
                    f'if [ "$1" = which ] && [ "$2" = --plugin ]; then echo "opencode"; exit 0; fi\n'
                    f'if [ "$1" = which ]; then echo "{shims}/opencode"; exit 0; fi\n'
                    f'if [ "$1" = latest ]; then echo "2.5.1"; exit 0; fi\n'
                    f'echo "mise $*" >> "{log}"\n'
                    f'if [ "$1" = upgrade ]; then printf "2.5.0" > "{ver_file}"; fi\n'
                    f'exit 0\n',
                )
                shims.mkdir(parents=True, exist_ok=True)
                (shims / "opencode").symlink_to(stubs / "mise")

                res = self.run_install(self.macos_cmd, home, Path(f"{shims}:{stubs}"))
                self.assertEqual(res.returncode, 0, res.stderr)
                if expect_upgrade:
                    self.assertEqual(log.read_text().strip(), "mise upgrade --bump opencode")
                else:
                    self.assertIn("already installed", res.stdout)
                    self.assertFalse(log.exists())

                shim = home / ".opencode/bin/opencode2"
                self.assertTrue(shim.is_file())
                self.assertFalse(shim.is_symlink())
                self.assertIn(f"# target={shims / 'opencode'}", shim.read_text())

                # Running the wrapper passes argv[0] = shims/opencode so mise succeeds.
                ver_out = subprocess.run([str(shim), "--version"], capture_output=True, text=True)
                self.assertEqual(ver_out.returncode, 0, ver_out.stderr)
                self.assertEqual(ver_out.stdout.strip(), "opencode v2.5.0")

                # check_update.sh and updateCommand both recognize the wrapper as mise-managed.
                env = {**os.environ, "HOME": str(home), "PATH": f"{shim.parent}:{shims}:{stubs}:/opt/homebrew/bin:/usr/bin:/bin"}
                chk = json.loads(subprocess.run(["bash", str(ADAPTER / "check_update.sh")], env=env, capture_output=True, text=True, check=True).stdout)
                self.assertEqual(chk, {"installedVersion": "2.5.0", "latestVersion": "2.5.1", "updateAvailable": True})
                log.write_text("")
                subprocess.run(self.update_cmd, env=env, capture_output=True, text=True, check=True)
                self.assertEqual(log.read_text().strip(), "mise upgrade --bump opencode")

    def test_upgrade_from_standalone_curl_1x_runs_upgrade_major(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            log = root / "opencode.log"
            ver_file = root / "version"
            ver_file.write_text("1.19.6")
            oc = home / ".opencode/bin/opencode"
            self.make_exec(
                oc,
                f'#!/bin/sh\n'
                f'if [ "$1" = --version ]; then cat "{ver_file}"; exit 0; fi\n'
                f'echo "opencode $*" >> "{log}"\n'
                f'printf "opencode v2.5.1\\n" > "{ver_file}"\n'
                f'exit 0\n',
            )
            res = self.run_install(self.macos_cmd, home, root / "empty-bin")
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("replaces your existing OpenCode 1 install", res.stdout)
            self.assertEqual(log.read_text().strip(), "opencode upgrade --major")
            shim = home / ".opencode/bin/opencode2"
            self.assertTrue(shim.is_file())
            self.assertFalse(shim.is_symlink())
            ver_out = subprocess.run([str(shim), "--version"], capture_output=True, text=True, check=True)
            self.assertEqual(ver_out.stdout.strip(), "opencode v2.5.1")

    def test_failed_upgrade_major_exiting_zero_leaves_no_shim(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            oc = home / ".opencode/bin/opencode"
            # Mimics 1.19.6 `upgrade --major` failing (network/choco/No prompt) yet exiting 0.
            self.make_exec(
                oc,
                '#!/bin/sh\n'
                'if [ "$1" = --version ]; then echo "1.19.6"; exit 0; fi\n'
                'echo "Upgrade failed for curl." >&2\n'
                'exit 0\n',
            )
            res = self.run_install(self.macos_cmd, home, root / "empty-bin")
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("did not produce OpenCode 2", res.stderr)
            self.assertIn("1.19.6", res.stderr)
            self.assertFalse((home / ".opencode/bin/opencode2").exists())

    def test_ensure_shim_never_overwrites_existing_regular_file(self):
        # Case 1: unknown-method install puts upstream's own ~/.opencode/bin/opencode2
        # while ~/.opencode/bin is NOT on PATH and old 1.19.6 remains on PATH.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            bins = root / "bin"
            upstream_shim = home / ".opencode/bin/opencode2"
            upstream_body = '#!/bin/sh\n# upstream-opencode2-wrapper\necho "opencode v2.5.1"\n'
            self.make_exec(
                bins / "opencode",
                f'#!/bin/sh\n'
                f'if [ "$1" = --version ]; then echo "1.19.6"; exit 0; fi\n'
                f'mkdir -p "{upstream_shim.parent}"\n'
                f'cat > "{upstream_shim}" <<\'EOF\'\n{upstream_body}EOF\n'
                f'chmod +x "{upstream_shim}"\n'
                f'exit 0\n',
            )
            res = self.run_install(self.macos_cmd, home, bins)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertFalse(upstream_shim.is_symlink())
            self.assertEqual(upstream_shim.read_text(), upstream_body)

        # Case 2: existing regular file at ~/.opencode/bin/opencode2 that is NOT v2
        # must never be overwritten.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            bins = root / "bin"
            self.make_exec(bins / "opencode", '#!/bin/sh\n[ "$1" = --version ] && echo "opencode v2.5.1"\n')
            custom = home / ".opencode/bin/opencode2"
            custom_body = '#!/bin/sh\necho "custom-user-script 1.0.0"\n'
            self.make_exec(custom, custom_body)

            res = self.run_install(self.macos_cmd, home, bins)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("refusing to overwrite", res.stderr)
            self.assertEqual(custom.read_text(), custom_body)

    def test_already_2x_without_shim_creates_wrapper_without_reinstalling(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            home.mkdir()
            bins = root / "bin"
            log = root / "npm.log"
            self.make_exec(bins / "opencode", '#!/bin/sh\n[ "$1" = --version ] && echo "opencode v2.5.1"\n')
            self.make_exec(bins / "npm", f'#!/bin/sh\necho "npm $*" >> "{log}"\nexit 0\n')

            res = self.run_install(self.macos_cmd, home, bins)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("already installed", res.stdout)
            self.assertFalse(log.exists())
            shim = home / ".opencode/bin/opencode2"
            self.assertTrue(shim.is_file())
            self.assertFalse(shim.is_symlink())
            self.assertIn(f"# target={bins / 'opencode'}", shim.read_text())
            ver_out = subprocess.run([str(shim), "--version"], capture_output=True, text=True, check=True)
            self.assertEqual(ver_out.stdout.strip(), "opencode v2.5.1")


if __name__ == "__main__":
    unittest.main()
