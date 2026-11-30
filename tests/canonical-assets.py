"""Canonical assets atrium pushes to every install.

Two checks:

- Every listed sha256 matches the file on disk. atrium refuses an asset whose
  bytes don't match its digest, and one stale digest skips the whole refresh
  with only a warning, so an edit that forgets the digest silently never ships.
- `atrium-context.md` stays within its budget. It is the base rules every agent
  receives at session start; on adapters that inject the whole manifest in one
  hook it shares Claude Code's ~10,000-character cap with the agent and skills
  sections, so growth has to be a decision, not drift.
"""

import hashlib
import json
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
CONTEXT_CHAR_CAP = 4_800


class CanonicalAssetTests(unittest.TestCase):
    def test_every_digest_matches_its_file(self):
        manifest = json.loads((ROOT / "canonical-assets.json").read_text())
        for asset in manifest["assets"]:
            with self.subTest(asset=asset["id"]):
                body = (ROOT / asset["remotePath"]).read_bytes()
                self.assertEqual(
                    hashlib.sha256(body).hexdigest(),
                    asset["sha256"],
                    f"refresh the sha256 for {asset['remotePath']}",
                )

    def test_base_context_stays_within_its_budget(self):
        text = (ROOT / "adapters/shared/atrium-context.md").read_text(encoding="utf-8")
        self.assertLessEqual(
            len(text),
            CONTEXT_CHAR_CAP,
            f"atrium-context.md is {len(text)} characters; the cap is {CONTEXT_CHAR_CAP}",
        )

class DirectorDashboardRules(unittest.TestCase):
    def test_dashboard_rules_keep_every_fact(self):
        reference = (ROOT / "skills/atrium/references/hq.md").read_text()
        self.assertIn('## Director dashboard rules\n\nRead these before updating your dashboard. `{note}` means your dashboard note id, supplied by your rules.\n\nYour dashboard\n- Your dashboard is canvas note {note}, a quick action in your drawer: the owner opens it beside your chat, and on the phone. Your drawer and Activity show your initiatives live, each with its state (waiting on the owner, working, new) and under it its subtasks, side chats, notes and pages, so never repeat those, their states or counts of them ("4 delegations done"), and drop sections that do at your next update. The board is for what only you know: questions waiting on the owner, decisions, context, notes. Make it glanceable and visual, as the skill\'s `references/dashboard-design.md` shows. Update it as those change, never every turn (`atrium note canvas-patch` a section, `atrium note write` all of it), then look at it: `atrium note preview`.\n- On an atrium too old for initiatives, your dashboard sits in your dock\'s Overview beside live blocks of your chats, work, browser, routines and attached items: never repeat those either.', reference)

    def test_the_removed_dock_is_never_a_newer_atrium_instruction(self):
        reference = (ROOT / "skills/atrium/references/hq.md").read_text()
        self.assertNotIn("Director dashboard and dock rules", reference)
        self.assertNotIn("attach it to your `atrium-dock`", reference)
        self.assertNotIn("the dock turns to", reference)

if __name__ == "__main__":
    unittest.main()
