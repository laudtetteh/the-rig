#!/usr/bin/env python3
"""Focused tests for the #1075 uninstall work: the read-only planner (slice S2)
and the two-phase pre-install baseline capture (slice S1).

Run from the repository root:

    python3 tests/test_uninstall_plan.py

`tests/test_uninstall_plan.bats` invokes this file so the suite's single
per-file CI weight still covers every case. All fixtures are synthetic: no
installer run, no network, no writes outside a temporary directory.
"""

import copy
import hashlib
import importlib.util
import io
import json
import os
import pathlib
import re
import stat
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

ROOT = pathlib.Path(__file__).resolve().parent.parent
PLANNER = ROOT / "installer" / "uninstall-plan.py"
BASELINE = ROOT / "installer" / "install-baseline.py"


def _load_module():
    spec = importlib.util.spec_from_file_location("uninstall_plan", PLANNER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


uninstall_plan = _load_module()


def sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def file_state(text):
    return {
        "state": "file",
        "sha256": sha(text),
        "mode": "644",
        "size": len(text.encode("utf-8")),
    }


class PlannerTest(unittest.TestCase):
    def rows(self, result):
        return {row["path"]: row for row in result["rows"]}

    def assert_row(self, result, path, action, reason):
        row = self.rows(result).get(path)
        self.assertIsNotNone(row, f"no row for {path}: {json.dumps(result, indent=2)}")
        self.assertEqual((row["action"], row["reason"]), (action, reason), row)
        return row

    # -- core decision table -------------------------------------------------

    def test_rig_owned_unchanged_file_is_deleted(self):
        baseline = {
            "schema_version": 1,
            "paths": {"bin/rig": {"before": {"state": "absent"}, "after": file_state("v1")}},
        }
        manifest = {"entries": {"bin/rig": {"owner": "rig", "sha256": sha("v1")}}}
        tree = {"paths": {"bin/rig": file_state("v1")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        row = self.assert_row(result, "bin/rig", "delete", "rig-owned-unchanged")
        self.assertEqual(row["before"], {"state": "absent"})
        self.assertEqual(result["status"], "ok")

    def test_pre_existing_file_is_restored_not_deleted(self):
        baseline = {
            "schema_version": 1,
            "paths": {
                "CLAUDE.md": {
                    "before": file_state("user prose"),
                    "after": file_state("rig prose"),
                }
            },
        }
        manifest = {"entries": {"CLAUDE.md": {"owner": "rig", "sha256": sha("rig prose")}}}
        tree = {"paths": {"CLAUDE.md": file_state("rig prose")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        row = self.assert_row(result, "CLAUDE.md", "restore", "restore-baseline")
        self.assertEqual(row["before"]["sha256"], sha("user prose"))

    def test_user_owned_path_is_never_deleted(self):
        baseline = {
            "schema_version": 1,
            "paths": {"notes.md": {"before": {"state": "absent"}, "after": file_state("mine")}},
        }
        manifest = {"entries": {"notes.md": {"owner": "user", "sha256": sha("mine")}}}
        tree = {"paths": {"notes.md": file_state("mine")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "notes.md", "keep", "owner-user")
        self.assertFalse(
            any(row["action"] in ("delete", "restore") for row in result["rows"]), result
        )

    def test_user_owned_path_is_kept_even_without_a_baseline(self):
        manifest = {"entries": {"CLAUDE.md": {"owner": "user", "sha256": sha("mine")}}}
        tree = {"paths": {"CLAUDE.md": file_state("mine")}}
        result = uninstall_plan.plan(None, manifest, tree)
        self.assert_row(result, "CLAUDE.md", "keep", "owner-user")

    def test_modified_rig_file_is_kept(self):
        baseline = {
            "schema_version": 1,
            "paths": {"hook.sh": {"before": {"state": "absent"}, "after": file_state("installed")}},
        }
        manifest = {"entries": {"hook.sh": {"owner": "rig", "sha256": sha("installed")}}}
        tree = {"paths": {"hook.sh": file_state("user edited")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "hook.sh", "keep", "user-modified")

    def test_baseline_only_path_is_not_deleted(self):
        # The baseline says Rig wrote these bytes, but no manifest entry proves
        # ownership. Baseline alone is not grounds for destruction.
        baseline = {
            "schema_version": 1,
            "paths": {"bin/rig": {"before": {"state": "absent"}, "after": file_state("v1")}},
        }
        tree = {"paths": {"bin/rig": file_state("v1")}}
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "bin/rig", "keep", "unrestorable")
        self.assertFalse(any(row["action"] == "delete" for row in result["rows"]), result)

    def test_manifest_mismatch_does_not_delete_on_a_baseline_after_match(self):
        baseline = {
            "schema_version": 1,
            "paths": {"bin/rig": {"before": {"state": "absent"}, "after": file_state("v1")}},
        }
        manifest = {"entries": {"bin/rig": {"owner": "rig", "sha256": sha("different")}}}
        tree = {"paths": {"bin/rig": file_state("v1")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "bin/rig", "keep", "user-modified")
        self.assertFalse(any(row["action"] == "delete" for row in result["rows"]), result)

    def test_manifest_path_missing_from_baseline_is_kept_not_blocked(self):
        # The installer manages the path but no pre-install state exists, so it
        # can never be proven removable. It is kept and reported; it does not
        # refuse the plan (a dry run deletes nothing).
        baseline = {"schema_version": 1, "paths": {}}
        manifest = {"entries": {"bin/rig": {"owner": "rig", "sha256": sha("v1")}}}
        tree = {"paths": {"bin/rig": file_state("v1")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "bin/rig", "keep", "unbaselined")
        self.assertEqual(result["status"], "ok")
        self.assertFalse(any(row["action"] == "delete" for row in result["rows"]), result)

    def test_unowned_current_path_under_managed_prefix_is_kept(self):
        tree = {"paths": {".rig/processes/workflow.md": file_state("unknown")}}
        result = uninstall_plan.plan({"schema_version": 1, "paths": {}}, {}, tree)
        self.assert_row(result, ".rig/processes/workflow.md", "keep", "unbaselined-unowned")

    def test_legacy_manifest_without_owner_is_kept(self):
        baseline = {
            "schema_version": 1,
            "paths": {"bin/rig": {"before": {"state": "absent"}, "after": file_state("v1")}},
        }
        manifest = {"entries": {"bin/rig": {"sha256": sha("v1")}}}
        tree = {"paths": {"bin/rig": file_state("v1")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "bin/rig", "keep", "legacy-no-owner")

    # -- baseline absence ----------------------------------------------------

    def test_missing_baseline_refuses_with_a_full_inventory(self):
        manifest = {
            "entries": {
                "bin/rig": {"owner": "rig", "sha256": sha("v1")},
                ".claude/hooks/a.sh": {"owner": "rig", "sha256": sha("hook")},
                "CLAUDE.md": {"owner": "user", "sha256": sha("prose")},
            }
        }
        tree = {
            "paths": {
                "bin/rig": file_state("v1"),
                ".claude/hooks/a.sh": file_state("hook"),
                "CLAUDE.md": file_state("prose"),
            }
        }
        result = uninstall_plan.plan(None, manifest, tree)
        self.assertEqual(result["status"], "refused")
        self.assertEqual(result["baseline"], "missing")
        self.assert_row(result, "bin/rig", "refuse", "no-baseline")
        self.assert_row(result, ".claude/hooks/a.sh", "refuse", "no-baseline")
        self.assert_row(result, "CLAUDE.md", "keep", "owner-user")
        self.assertEqual(
            [row["action"] for row in result["rows"]],
            ["refuse", "keep", "refuse"],
        )

    def test_incomplete_baseline_refuses(self):
        baseline = {"schema_version": 1, "complete": False, "paths": {}}
        manifest = {"entries": {"bin/rig": {"owner": "rig", "sha256": sha("v1")}}}
        result = uninstall_plan.plan(baseline, manifest, {"paths": {}})
        self.assert_row(result, "bin/rig", "refuse", "incomplete-baseline")

    # -- merged configs ------------------------------------------------------

    def test_merged_config_at_recorded_after_restores_pre_merge_bytes(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".claude/settings.json": {
                    "before": file_state('{"user": true}'),
                    "after": file_state('{"user": true, "rig": true}'),
                }
            },
        }
        manifest = {"entries": {}}
        tree = {"paths": {".claude/settings.json": file_state('{"user": true, "rig": true}')}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, ".claude/settings.json", "restore", "merged-config-restore")

    def test_merged_config_created_by_rig_is_deleted(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".codex/hooks.json": {
                    "before": {"state": "absent"},
                    "after": file_state('{"hooks": {}}'),
                }
            },
        }
        tree = {"paths": {".codex/hooks.json": file_state('{"hooks": {}}')}}
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, ".codex/hooks.json", "delete", "merged-config-created")

    def test_merged_config_edited_after_install_is_kept(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".claude/settings.json": {
                    "before": file_state('{"user": true}'),
                    "after": file_state('{"user": true, "rig": true}'),
                }
            },
        }
        tree = {"paths": {".claude/settings.json": file_state('{"user": true, "rig": true, "x": 1}')}}
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, ".claude/settings.json", "keep", "user-edited-config")

    def test_edited_json_merged_config_is_surgically_unmerged_preserving_indent(self):
        before = '{\n    "user": true\n}\n'
        after = (
            '{\n  "user": true,\n  "rigHooks": {\n    "PreToolUse": []\n  }\n}\n'
        )
        current = (
            '{\n    "user": true,\n    "userAdded": 1,\n'
            '    "rigHooks": {\n        "PreToolUse": []\n    }\n}\n'
        )
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".claude/settings.json": {
                    "before": file_state(before),
                    "after": file_state(after),
                }
            },
        }
        tree = {"paths": {".claude/settings.json": file_state(current)}}
        result = uninstall_plan.plan(
            baseline,
            {},
            tree,
            {"merged_contents": {
                ".claude/settings.json": {
                    "before": before, "after": after, "current": current
                }
            }},
        )
        row = self.assert_row(
            result, ".claude/settings.json", "restore", "merged-config-unmerge"
        )
        self.assertEqual(row["current"]["sha256"], sha(current))
        merged = uninstall_plan.surgical_unmerge(
            ".claude/settings.json", before, after, current
        )
        self.assertTrue(merged["ok"] and merged["changed"], merged)
        parsed = json.loads(merged["text"])
        self.assertEqual(parsed, {"user": True, "userAdded": 1})
        self.assertIn('\n    "user": true,', merged["text"])
        self.assertIn('\n    "userAdded": 1', merged["text"])
        self.assertNotIn("rigHooks", merged["text"])

    def test_edited_json_merged_config_with_modified_rig_key_stays_keep(self):
        before = '{\n    "user": true\n}\n'
        after = '{"user": true, "rig": {"run": false}}\n'
        current = '{"user": true, "rig": {"run": true}}\n'
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".claude/settings.json": {
                    "before": file_state(before),
                    "after": file_state(after),
                }
            },
        }
        tree = {"paths": {".claude/settings.json": file_state(current)}}
        result = uninstall_plan.plan(
            baseline,
            {},
            tree,
            {"merged_contents": {
                ".claude/settings.json": {
                    "before": before, "after": after, "current": current
                }
            }},
        )
        self.assert_row(result, ".claude/settings.json", "keep", "user-edited-config")
        self.assertFalse(
            uninstall_plan.surgical_unmerge(
                ".claude/settings.json", before, after, current
            )["ok"]
        )

    def test_surgical_json_does_not_treat_boolean_and_number_as_equal(self):
        # #1143: Python `==` considers True == 1, so an edited Rig-added value
        # must not be dropped as though it still matched the installer's 1.
        outcome = uninstall_plan.surgical_unmerge(
            ".claude/settings.json", "{}", '{"hooks": 1}', '{"hooks": true}'
        )
        self.assertFalse(outcome["ok"] and outcome["changed"], outcome)
        self.assertEqual(outcome.get("reason"), "merged-key-modified")

        listed = uninstall_plan.surgical_unmerge(
            ".claude/settings.json", "{}", '{"values": ["rig", 1]}',
            '{"values": ["rig", true]}'
        )
        self.assertTrue(listed["ok"], listed)
        if listed.get("changed"):
            self.assertIn("true", listed["text"])
        else:
            self.assertEqual(listed["text"], '{"values": ["rig", true]}')

    def test_edited_toml_merged_config_is_surgically_unmerged_preserving_user_key(self):
        before = "# user note\n[user]\nkey = 1\n"
        after = (
            'project_doc_fallback_filenames = ["CLAUDE.md"]\n\n'
            "# user note\n[user]\nkey = 1\n"
        )
        current = (
            'user_added = true\n'
            'project_doc_fallback_filenames = ["CLAUDE.md"]\n\n'
            "# user note\n[user]\nkey = 1\nother = 2\n"
        )
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".codex/config.toml": {
                    "before": file_state(before),
                    "after": file_state(after),
                }
            },
        }
        tree = {"paths": {".codex/config.toml": file_state(current)}}
        result = uninstall_plan.plan(
            baseline,
            {},
            tree,
            {"merged_contents": {
                ".codex/config.toml": {
                    "before": before, "after": after, "current": current
                }
            }},
        )
        self.assert_row(
            result, ".codex/config.toml", "restore", "merged-config-unmerge"
        )
        merged = uninstall_plan.surgical_unmerge(
            ".codex/config.toml", before, after, current
        )
        self.assertTrue(merged["ok"] and merged["changed"], merged)
        self.assertNotIn("project_doc_fallback_filenames", merged["text"])
        self.assertIn("user_added = true", merged["text"])
        self.assertIn("key = 1", merged["text"])
        self.assertIn("other = 2", merged["text"])
        self.assertIn("# user note", merged["text"])

    def test_edited_toml_added_table_is_removed_keeping_user_table(self):
        before = "[user]\nkey = 1\n"
        after = "[user]\nkey = 1\n\n[rig]\nrun = true\n"
        current = "[user]\nkey = 1\nadded = 2\n\n[rig]\nrun = true\n"
        merged = uninstall_plan.surgical_unmerge(
            ".codex/config.toml", before, after, current
        )
        self.assertTrue(merged["ok"] and merged["changed"], merged)
        self.assertNotIn("[rig]", merged["text"])
        self.assertIn("[user]\nkey = 1\nadded = 2", merged["text"])

    def test_toml_unmerge_keeps_user_comment_in_removed_rig_table(self):
        # Reviewer repro on #1143: removing the Rig-added key must not drop a
        # user comment that lived inside the Rig-added table.
        before = "[user]\nkey = 1\n"
        after = "[user]\nkey = 1\n\n[rig]\nrun = true\n"
        current = (
            "[user]\nkey = 1\n\n[rig]\n# my important note\nrun = true\n"
        )
        merged = uninstall_plan.surgical_unmerge(
            ".codex/config.toml", before, after, current
        )
        self.assertTrue(merged["ok"] and merged["changed"], merged)
        self.assertNotIn("run = true", merged["text"])
        self.assertIn("# my important note", merged["text"])
        self.assertIn("[user]\nkey = 1", merged["text"])
        self.assertEqual(
            merged["text"],
            "[user]\nkey = 1\n\n[rig]\n# my important note\n",
        )

    def test_toml_unmerge_keeps_comment_adjacent_to_root_level_rig_key(self):
        before = "[user]\nkey = 1\n"
        after = 'project_doc_fallback_filenames = ["CLAUDE.md"]\n\n[user]\nkey = 1\n'
        current = (
            '# my root note\nproject_doc_fallback_filenames = ["CLAUDE.md"]\n\n'
            "[user]\nkey = 1\n"
        )
        merged = uninstall_plan.surgical_unmerge(
            ".codex/config.toml", before, after, current
        )
        self.assertTrue(merged["ok"] and merged["changed"], merged)
        self.assertNotIn("project_doc_fallback_filenames", merged["text"])
        self.assertIn("# my root note", merged["text"])
        self.assertIn("[user]\nkey = 1", merged["text"])

    def test_merged_config_without_after_is_unrestorable(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".claude/settings.json": {"before": file_state("{}")},
            },
        }
        tree = {"paths": {".claude/settings.json": file_state("{}")}}
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, ".claude/settings.json", "keep", "unrestorable-config")

    def test_merged_config_without_before_is_unrestorable(self):
        # A manifest after-hash plus a baseline entry with no pre-merge
        # descriptor still cannot prove the path was absent before install.
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {".claude/settings.json": {}},
        }
        manifest = {
            "entries": {},
            "merged_configs": {
                ".claude/settings.json": {"sha256": sha("rig config")},
            },
        }
        tree = {"paths": {".claude/settings.json": file_state("rig config")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, ".claude/settings.json", "keep", "unrestorable-config")
        self.assertFalse(any(row["action"] == "delete" for row in result["rows"]), result)

    def test_unbaselined_merged_config_is_kept_not_blocked(self):
        # A manifest-side merged-config hash is not a baseline. Without a
        # baseline entry the planner cannot prove what was there first, so the
        # config is kept and reported rather than refusing the whole plan.
        baseline = {"schema_version": 1, "paths": {}}
        manifest = {
            "entries": {},
            "merged_configs": {
                ".claude/settings.json": {"sha256": sha("rig config")},
            },
        }
        tree = {"paths": {".claude/settings.json": file_state("rig config")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, ".claude/settings.json", "keep", "unbaselined")
        self.assertEqual(result["status"], "ok")
        self.assertFalse(any(row["action"] == "delete" for row in result["rows"]), result)

    def test_merged_config_owned_by_user_is_never_restored_or_deleted(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".claude/settings.json": {
                    "owner": "user",
                    "before": file_state('{"user": true}'),
                    "after": file_state('{"user": true, "rig": true}'),
                }
            },
        }
        tree = {"paths": {".claude/settings.json": file_state('{"user": true, "rig": true}')}}
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, ".claude/settings.json", "keep", "owner-user")
        self.assertFalse(
            any(row["action"] in ("delete", "restore") for row in result["rows"]), result
        )

    def test_manifest_merged_config_owned_by_user_is_never_deleted(self):
        baseline = {"schema_version": 1, "paths": {}}
        manifest = {
            "entries": {},
            "merged_configs": {
                ".claude/settings.json": {"owner": "user", "sha256": sha("rig config")},
            },
        }
        tree = {"paths": {".claude/settings.json": file_state("rig config")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, ".claude/settings.json", "keep", "owner-user")

    def test_sidecar_owner_user_wins_even_when_the_baseline_entry_is_anonymous(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "merged_configs": {
                ".claude/settings.json": {
                    "before": file_state('{"user": true}'),
                    "after": file_state('{"user": true, "rig": true}'),
                }
            },
        }
        manifest = {
            "entries": {},
            "merged_configs": {
                ".claude/settings.json": {"owner": "user", "sha256": sha('{"user": true, "rig": true}')},
            },
        }
        tree = {"paths": {".claude/settings.json": file_state('{"user": true, "rig": true}')}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, ".claude/settings.json", "keep", "owner-user")
        self.assertFalse(
            any(row["action"] in ("delete", "restore") for row in result["rows"]), result
        )

    # -- AGENTS.md managed block --------------------------------------------

    def _agents_fixture(
        self,
        body,
        before=None,
        after_text="whole file",
        current_text=None,
        balanced=True,
    ):
        current_text = after_text if current_text is None else current_text
        baseline = {
            "schema_version": 1,
            "paths": {},
            "agents_block": {
                "path": "AGENTS.md",
                "body_sha256": sha("managed body"),
                "after": file_state(after_text),
            },
        }
        if before is not None:
            baseline["paths"]["AGENTS.md"] = {"before": before}
        tree = {
            "paths": {
                "AGENTS.md": {
                    "state": "file",
                    "sha256": sha(current_text),
                    "agents_block": {
                        "present": True,
                        "balanced": balanced,
                        "body_sha256": sha(body),
                    },
                }
            }
        }
        return baseline, tree

    def test_balanced_unedited_agents_block_is_removed(self):
        baseline, tree = self._agents_fixture("managed body")
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "AGENTS.md", "delete", "agents-block-remove")

    def test_balanced_unedited_agents_block_restores_pre_install_file(self):
        baseline, tree = self._agents_fixture(
            "managed body", before=file_state("user instructions")
        )
        result = uninstall_plan.plan(baseline, {}, tree)
        row = self.assert_row(result, "AGENTS.md", "restore", "agents-block-restore")
        self.assertEqual(row["before"]["sha256"], sha("user instructions"))

    def test_edited_agents_block_is_kept(self):
        baseline, tree = self._agents_fixture("user edited body")
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "AGENTS.md", "keep", "agents-block-conflict")

    def test_agents_outside_block_edit_is_kept_when_before_absent(self):
        # The managed body is untouched, but the user appended prose outside
        # the markers. The install did not create that text, so removing the
        # block must not delete the file.
        baseline, tree = self._agents_fixture(
            "managed body",
            after_text="install-time file",
            current_text="install-time file\nuser prose outside the block",
        )
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "AGENTS.md", "keep", "agents-block-conflict")
        self.assertFalse(
            any(row["action"] in ("delete", "restore") for row in result["rows"]), result
        )

    def test_agents_outside_block_edit_is_kept_when_before_present(self):
        baseline, tree = self._agents_fixture(
            "managed body",
            before=file_state("user instructions"),
            after_text="install-time file",
            current_text="install-time file\nuser prose outside the block",
        )
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "AGENTS.md", "keep", "agents-block-conflict")
        self.assertFalse(
            any(row["action"] in ("delete", "restore") for row in result["rows"]), result
        )

    def test_unbalanced_agents_block_is_refused(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "agents_block": {"path": "AGENTS.md", "body_sha256": sha("managed body")},
        }
        tree = {
            "paths": {
                "AGENTS.md": {
                    "state": "file",
                    "agents_block": {"present": True, "balanced": False},
                }
            }
        }
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "AGENTS.md", "refuse", "agents-block-conflict")

    # -- path safety ---------------------------------------------------------

    def test_parent_escape_and_absolute_paths_are_refused(self):
        tree = {
            "paths": {
                "../outside.txt": file_state("x"),
                "/etc/passwd": file_state("x"),
            }
        }
        result = uninstall_plan.plan({"schema_version": 1, "paths": {}}, {}, tree)
        self.assert_row(result, "../outside.txt", "refuse", "unsafe-path")
        self.assert_row(result, "/etc/passwd", "refuse", "unsafe-path")

    def test_nul_path_is_refused(self):
        tree = {"paths": {"safe/\x00evil": file_state("x")}}
        result = uninstall_plan.plan({"schema_version": 1, "paths": {}}, {}, tree)
        self.assert_row(result, "safe/\x00evil", "refuse", "unsafe-path")

    def test_unsafe_user_owned_path_is_refused_not_kept(self):
        manifest = {"entries": {"../evil": {"owner": "user", "sha256": sha("x")}}}
        result = uninstall_plan.plan(
            {"schema_version": 1, "paths": {}},
            manifest,
            {"paths": {"../evil": file_state("x")}},
        )
        self.assert_row(result, "../evil", "refuse", "unsafe-path")

    def test_case_colliding_paths_are_refused(self):
        baseline = {
            "schema_version": 1,
            "paths": {
                "Bin/rig": {"before": {"state": "absent"}, "after": file_state("v1")},
                "bin/rig": {"before": {"state": "absent"}, "after": file_state("v1")},
            },
        }
        tree = {
            "paths": {
                "Bin/rig": file_state("v1"),
                "bin/rig": file_state("v1"),
            }
        }
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "Bin/rig", "refuse", "case-collision")
        self.assert_row(result, "bin/rig", "refuse", "case-collision")
        self.assertFalse(any(row["action"] == "delete" for row in result["rows"]), result)

    def test_symlinked_ancestor_and_destination_are_refused(self):
        tree = {
            "paths": {
                "linked/file": file_state("x"),
                "linked-destination": {
                    "state": "symlink",
                    "target": "/etc/passwd",
                },
            }
        }
        options = {"symlinks": ["linked"]}
        result = uninstall_plan.plan(
            {"schema_version": 1, "paths": {}}, {}, tree, options
        )
        self.assert_row(result, "linked/file", "refuse", "symlink")
        self.assert_row(result, "linked-destination", "refuse", "symlink")

    def test_realpath_outside_anchor_is_refused(self):
        tree = {
            "paths": {
                "hook.sh": dict(file_state("x"), realpath="/etc/passwd"),
            }
        }
        options = {"anchor_roots": ["/tmp/project"]}
        result = uninstall_plan.plan(
            {"schema_version": 1, "paths": {}}, {}, tree, options
        )
        self.assert_row(result, "hook.sh", "refuse", "path-escape")

    def test_realpath_inside_anchor_is_allowed(self):
        tree = {
            "paths": {
                "hook.sh": dict(file_state("x"), realpath="/tmp/project/hook.sh"),
            }
        }
        options = {"anchor_roots": ["/tmp/project"]}
        manifest = {"entries": {"hook.sh": {"owner": "rig", "sha256": sha("x")}}}
        baseline = {
            "schema_version": 1,
            "paths": {
                "hook.sh": {"before": {"state": "absent"}, "after": file_state("x")}
            },
        }
        result = uninstall_plan.plan(baseline, manifest, tree, options)
        self.assert_row(result, "hook.sh", "delete", "rig-owned-unchanged")

    # -- directories, runtime retention, ignore lines -----------------------

    def test_empty_rig_created_directory_is_deleted(self):
        baseline = {
            "schema_version": 1,
            "paths": {"bin": {"before": {"state": "absent"}, "after": {"state": "dir"}}},
        }
        tree = {"paths": {"bin": {"state": "dir", "empty": True}}}
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "bin", "delete", "rig-created-dir")

    def test_non_empty_directory_is_kept(self):
        baseline = {
            "schema_version": 1,
            "paths": {"bin": {"before": {"state": "absent"}, "after": {"state": "dir"}}},
        }
        tree = {"paths": {"bin": {"state": "dir", "empty": False}}}
        result = uninstall_plan.plan(baseline, {}, tree)
        self.assert_row(result, "bin", "keep", "shared-directory")

    def test_rig_created_directory_emptied_by_deletes_is_removed_bottom_up(self):
        baseline = {
            "schema_version": 1,
            "paths": {
                "rigdir": {
                    "before": {"state": "absent"},
                    "after": {"state": "dir", "mode": "755", "empty": False},
                },
                "rigdir/a.txt": {
                    "before": {"state": "absent"},
                    "after": file_state("a"),
                },
                "rigdir/nested/b.txt": {
                    "before": {"state": "absent"},
                    "after": file_state("b"),
                },
            },
        }
        manifest = {"entries": {
            "rigdir/a.txt": {"owner": "rig", "sha256": sha("a")},
            "rigdir/nested/b.txt": {"owner": "rig", "sha256": sha("b")},
        }}
        tree = {
            "paths": {
                "rigdir": {
                    "state": "dir", "empty": False,
                    "entries": ["a.txt", "nested"],
                },
                "rigdir/a.txt": file_state("a"),
                "rigdir/nested/b.txt": file_state("b"),
            },
            "dirs": {
                "rigdir/nested": {
                    "state": "dir", "empty": False, "entries": ["b.txt"]
                }
            },
        }
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "rigdir/a.txt", "delete", "rig-owned-unchanged")
        self.assert_row(result, "rigdir/nested/b.txt", "delete", "rig-owned-unchanged")
        self.assert_row(result, "rigdir", "delete", "rig-created-dir")
        self.assert_row(result, "rigdir/nested", "delete", "rig-created-dir")

    def test_rig_created_directory_with_user_file_is_kept(self):
        baseline = {
            "schema_version": 1,
            "paths": {
                "rigdir": {
                    "before": {"state": "absent"},
                    "after": {"state": "dir", "mode": "755", "empty": False},
                },
                "rigdir/a.txt": {
                    "before": {"state": "absent"},
                    "after": file_state("a"),
                },
            },
        }
        manifest = {"entries": {
            "rigdir/a.txt": {"owner": "rig", "sha256": sha("a")},
            "rigdir/keep.txt": {"owner": "user", "sha256": sha("mine")},
        }}
        tree = {
            "paths": {
                "rigdir": {
                    "state": "dir", "empty": False,
                    "entries": ["a.txt", "keep.txt"],
                },
                "rigdir/a.txt": file_state("a"),
                "rigdir/keep.txt": file_state("mine"),
            }
        }
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "rigdir/a.txt", "delete", "rig-owned-unchanged")
        self.assert_row(result, "rigdir/keep.txt", "keep", "owner-user")
        self.assert_row(result, "rigdir", "keep", "shared-directory")

    def test_non_rig_directory_is_never_removed_by_directory_cleanup(self):
        baseline = {
            "schema_version": 1,
            "paths": {
                "userdir/existing.txt": {
                    "before": {"state": "absent"},
                    "after": file_state("x"),
                }
            },
        }
        manifest = {"entries": {
            "userdir/existing.txt": {"owner": "rig", "sha256": sha("x")},
        }}
        tree = {
            "paths": {
                "userdir/existing.txt": file_state("x"),
            },
            "dirs": {
                "userdir": {
                    "state": "dir", "empty": False, "entries": ["existing.txt"]
                }
            },
        }
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "userdir/existing.txt", "delete", "rig-owned-unchanged")
        self.assertNotIn("userdir", self.rows(result))

    def test_keep_data_preserves_runtime_state(self):
        runtime = ".rig/memory/sessions/2026-12-10.md"
        baseline = {
            "schema_version": 1,
            "paths": {runtime: {"before": {"state": "absent"}, "after": file_state("log")}},
        }
        manifest = {"entries": {runtime: {"owner": "rig", "sha256": sha("log")}}}
        tree = {"paths": {runtime: file_state("log")}}
        kept = uninstall_plan.plan(baseline, manifest, tree, {"keep_data": True})
        self.assert_row(kept, runtime, "keep", "keep-data")
        removed = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(removed, runtime, "delete", "rig-owned-unchanged")

    def test_keep_data_covers_the_real_report_backup_and_snapshot_dirs(self):
        # The installer writes these at the rig root, not under memory/
        # (install.sh upgrade_report_dir/upgrade_conflict_root/BACKUP_DIR/
        # preflight_snapshot_project). A prefix list that only guards
        # memory/upgrade-reports would plan a real report for deletion.
        runtime = (
            ".rig/upgrade-reports/run-1.json",
            ".rig/upgrade-conflicts/run-1/report.json",
            ".rig/backups/2026-12-13T00-00-00/preflight.json",
            ".rig/backups/doctor-fix/skills/rig-x/SKILL.md",
            ".rig/preflight-snapshots/2026-12-13_1/manifest.json",
            ".rig/.rig-backup/2026-12-13_1/bin/rig",
            ".rig-backup/2026-12-13_1/bin/rig",
        )
        baseline = {
            "schema_version": 1,
            "paths": {
                path: {"before": {"state": "absent"}, "after": file_state("state")}
                for path in runtime
            },
        }
        manifest = {
            "entries": {
                path: {"owner": "rig", "sha256": sha("state")} for path in runtime
            }
        }
        tree = {"paths": {path: file_state("state") for path in runtime}}
        kept = uninstall_plan.plan(baseline, manifest, tree, {"keep_data": True})
        for path in runtime:
            self.assert_row(kept, path, "keep", "keep-data")
        self.assertEqual(kept["status"], "ok")
        removed = uninstall_plan.plan(baseline, manifest, tree)
        for path in runtime:
            self.assert_row(removed, path, "delete", "rig-owned-unchanged")

    def test_keep_data_preserves_the_watcher_registry(self):
        # /rig-watch-ci registers its persistent poller at
        # $RIG_DIR/memory/.rig-watch/<pid>.json (templates/project/bin/rig
        # :4772). Without the prefix, --keep-data still plans a baselined
        # registry entry for deletion.
        runtime = ".rig/memory/.rig-watch/123.json"
        baseline = {
            "schema_version": 1,
            "paths": {
                runtime: {"before": {"state": "absent"}, "after": file_state("watch")}
            },
        }
        manifest = {"entries": {runtime: {"owner": "rig", "sha256": sha("watch")}}}
        tree = {"paths": {runtime: file_state("watch")}}
        kept = uninstall_plan.plan(baseline, manifest, tree, {"keep_data": True})
        self.assert_row(kept, runtime, "keep", "keep-data")
        removed = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(removed, runtime, "delete", "rig-owned-unchanged")

    def test_keep_data_preserves_captures_and_snapshot_transients(self):
        # rig-capture writes durable command-output logs under memory/captures
        # (bin/rig-capture:118); rig-snapshot.py owns the snapshot locks,
        # sentinels, drafts, and atomic temp files under memory/ (see
        # rig-snapshot.py:123,320,379,483,491,617,625).
        runtime = (
            ".rig/memory/captures/2026-12-13_1-test.log",
            ".rig/memory/.snapshot-draft-abc123.md",
            ".rig/memory/.snapshot-shared-draft-abc123.md",
            ".rig/memory/.snapshot-xyz.tmp",
            ".rig/memory/.snapshot-write.lock",
            ".rig/memory/.snapshot-write-in-progress",
            ".rig/memory/.memory-workflow-gate.lock",
            ".rig/memory/.memory-workflow-in-progress",
        )
        baseline = {
            "schema_version": 1,
            "paths": {
                path: {"before": {"state": "absent"}, "after": file_state("state")}
                for path in runtime
            },
        }
        manifest = {
            "entries": {
                path: {"owner": "rig", "sha256": sha("state")} for path in runtime
            }
        }
        tree = {"paths": {path: file_state("state") for path in runtime}}
        kept = uninstall_plan.plan(baseline, manifest, tree, {"keep_data": True})
        for path in runtime:
            self.assert_row(kept, path, "keep", "keep-data")
        removed = uninstall_plan.plan(baseline, manifest, tree)
        for path in runtime:
            self.assert_row(removed, path, "delete", "rig-owned-unchanged")

    def test_keep_data_covers_other_cli_runtime_state(self):
        # Each path has a shipped writer: rig session decisions, snapshot
        # backups and lock archives, OpenCode observer/lifecycle logs, and
        # verification evidence. All are gitignored runtime state.
        runtime = (
            ".rig/memory/session-decisions/00000000-0000-0000-0000-000000000001.json",
            ".rig/memory/snapshot-backups/2026-12-13/CONTEXT_SNAPSHOT.md",
            ".rig/memory/workflow-lock-archive/lock-1.json",
            ".rig/memory/artifacts-trash/2026-12-13/scratch.txt",
            ".rig/memory/opencode-observations.jsonl",
            ".rig/memory/opencode-lifecycle.jsonl",
            ".rig/memory/opencode-lifecycle.jsonl.1",
            ".rig/memory/verification-evidence.json",
            ".rig/memory/verification-evidence.md",
        )
        baseline = {
            "schema_version": 1,
            "paths": {
                path: {"before": {"state": "absent"}, "after": file_state("state")}
                for path in runtime
            },
        }
        manifest = {
            "entries": {
                path: {"owner": "rig", "sha256": sha("state")} for path in runtime
            }
        }
        tree = {"paths": {path: file_state("state") for path in runtime}}
        kept = uninstall_plan.plan(baseline, manifest, tree, {"keep_data": True})
        for path in runtime:
            self.assert_row(kept, path, "keep", "keep-data")
        removed = uninstall_plan.plan(baseline, manifest, tree)
        for path in runtime:
            self.assert_row(removed, path, "delete", "rig-owned-unchanged")

    def test_the_report_prefix_matches_the_real_directory_not_a_lookalike(self):
        # Guard against the original defect returning: `--keep-data` must match
        # the rig-root report directory the installer writes, not a fabricated
        # memory/upgrade-reports/ look-alike (nothing writes that path).
        real = ".rig/upgrade-reports/run-1.json"
        fake = ".rig/memory/upgrade-reports/run-1.json"
        baseline = {
            "schema_version": 1,
            "paths": {
                real: {"before": {"state": "absent"}, "after": file_state("r")},
                fake: {"before": {"state": "absent"}, "after": file_state("r")},
            },
        }
        manifest = {
            "entries": {
                real: {"owner": "rig", "sha256": sha("r")},
                fake: {"owner": "rig", "sha256": sha("r")},
            }
        }
        tree = {"paths": {real: file_state("r"), fake: file_state("r")}}
        result = uninstall_plan.plan(baseline, manifest, tree, {"keep_data": True})
        self.assert_row(result, real, "keep", "keep-data")
        self.assert_row(result, fake, "delete", "rig-owned-unchanged")

    def _external_fixture(self):
        """A layer whose Rig tree lives outside the project anchor.

        The manifest still names the tree `.rig/<rel>`, but the baseline keeps
        those descriptors in `rig_paths`, relative to the rig directory.
        """
        baseline = {
            "schema_version": 1,
            "paths": {
                ".claude/commands/rig-execute.md": {
                    "before": {"state": "absent"},
                    "after": file_state("command"),
                },
                ".rigpath": {"before": {"state": "absent"}, "after": file_state("/x")},
            },
            "rig_paths": {
                "processes/SHIP_WORKFLOW.md": {
                    "before": {"state": "absent"},
                    "after": file_state("process"),
                },
                "memory/PROGRESS.md": {
                    "before": {"state": "absent"},
                    "after": file_state("progress"),
                },
                "VERSION": {"before": {"state": "absent"}, "after": file_state("1.0.0")},
            },
        }
        manifest = {
            "entries": {
                ".claude/commands/rig-execute.md": {"owner": "rig", "sha256": sha("command")},
                ".rig/processes/SHIP_WORKFLOW.md": {
                    "owner": "rig",
                    "sha256": sha("process"),
                },
                ".rig/memory/PROGRESS.md": {"owner": "user", "sha256": sha("progress")},
                ".rig/VERSION": {"owner": "rig", "sha256": sha("1.0.0")},
            }
        }
        tree = {
            "paths": {
                ".claude/commands/rig-execute.md": file_state("command"),
                ".rig/processes/SHIP_WORKFLOW.md": file_state("process"),
                ".rig/memory/PROGRESS.md": file_state("progress"),
                ".rig/VERSION": file_state("1.0.0"),
            }
        }
        return baseline, manifest, tree

    def test_rig_relative_rows_use_the_declared_rig_root(self):
        baseline, manifest, tree = self._external_fixture()
        result = uninstall_plan.plan(baseline, manifest, tree, {"rig_root": "/external"})
        self.assert_row(result, ".rig/processes/SHIP_WORKFLOW.md", "delete",
                        "rig-owned-unchanged")
        self.assert_row(result, ".rig/VERSION", "delete", "rig-owned-unchanged")
        # User prose survives even though the row lives in the rig tree.
        self.assert_row(result, ".rig/memory/PROGRESS.md", "keep", "owner-user")
        self.assert_row(result, ".claude/commands/rig-execute.md", "delete",
                        "rig-owned-unchanged")
        self.assertEqual(result["status"], "ok")

    def test_rig_vibe_with_baseline_and_manifest_evidence_is_removed_or_restored(self):
        # `.rig/VIBE.md` is copied from templates/global after the project
        # templates walk; once the baseline records `rig_paths["VIBE.md"]` the
        # manifest-owned bytes are planned from evidence instead of unbaselined.
        absent_baseline = {
            "schema_version": 1,
            "paths": {},
            "rig_paths": {
                "VIBE.md": {
                    "before": {"state": "absent"},
                    "after": file_state("voice"),
                }
            },
        }
        manifest = {
            "entries": {
                ".rig/VIBE.md": {"owner": "rig", "sha256": sha("voice")}
            }
        }
        tree = {"paths": {".rig/VIBE.md": file_state("voice")}}
        removed = uninstall_plan.plan(
            absent_baseline, manifest, tree, {"rig_root": "/external"}
        )
        self.assert_row(removed, ".rig/VIBE.md", "delete", "rig-owned-unchanged")

        existing_baseline = {
            "schema_version": 1,
            "paths": {},
            "rig_paths": {
                "VIBE.md": {
                    "before": file_state("user voice"),
                    "after": file_state("voice"),
                }
            },
        }
        restored = uninstall_plan.plan(
            existing_baseline, manifest, tree, {"rig_root": "/external"}
        )
        row = self.assert_row(restored, ".rig/VIBE.md", "restore", "restore-baseline")
        self.assertEqual(row["before"]["sha256"], sha("user voice"))

    def test_manifest_owned_rigpath_is_removed_or_restored_from_baseline(self):
        # The installer records a `.rigpath` manifest entry with owner rig, so
        # the pointer is provable instead of keep/unrestorable.
        absent_baseline = {
            "schema_version": 1,
            "paths": {
                ".rigpath": {
                    "before": {"state": "absent"},
                    "after": file_state("/external\n"),
                }
            },
        }
        manifest = {
            "entries": {
                ".rigpath": {"owner": "rig", "sha256": sha("/external\n")}
            }
        }
        tree = {"paths": {".rigpath": file_state("/external\n")}}
        removed = uninstall_plan.plan(absent_baseline, manifest, tree)
        self.assert_row(removed, ".rigpath", "delete", "rig-owned-unchanged")

        existing_baseline = {
            "schema_version": 1,
            "paths": {
                ".rigpath": {
                    "before": file_state("/old-rig\n"),
                    "after": file_state("/external\n"),
                }
            },
        }
        restored = uninstall_plan.plan(existing_baseline, manifest, tree)
        row = self.assert_row(restored, ".rigpath", "restore", "restore-baseline")
        self.assertEqual(row["before"]["sha256"], sha("/old-rig\n"))

        # Without manifest provenance a baseline-only pointer is still kept.
        unproven = uninstall_plan.plan(absent_baseline, {}, tree)
        self.assert_row(unproven, ".rigpath", "keep", "unrestorable")

    def test_rig_paths_are_not_planned_without_a_declared_root(self):
        baseline, manifest, tree = self._external_fixture()
        result = uninstall_plan.plan(baseline, manifest, tree)
        # The manifest names the path, but the baseline bucket it would need is
        # not resolvable without a root, so every Rig-tree row is kept and
        # reported as unbaselined instead of being planned for destruction.
        self.assert_row(result, ".rig/processes/SHIP_WORKFLOW.md", "keep",
                        "unbaselined")
        self.assert_row(result, ".rig/VERSION", "keep", "unbaselined")
        self.assertFalse(
            any(row["action"] in ("delete", "restore")
                for row in result["rows"] if row["path"].startswith(".rig/")),
            result,
        )

    def test_rig_relative_row_outside_both_anchors_is_refused(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "rig_paths": {
                "VERSION": {"before": {"state": "absent"}, "after": file_state("1.0.0")}
            },
        }
        manifest = {"entries": {".rig/VERSION": {"owner": "rig", "sha256": sha("1.0.0")}}}
        tree = {
            "paths": {
                ".rig/VERSION": {
                    "state": "file",
                    "sha256": sha("1.0.0"),
                    "realpath": "/somewhere/else/VERSION",
                }
            }
        }
        options = {"rig_root": "/external", "anchor_roots": ["/project", "/external"]}
        result = uninstall_plan.plan(baseline, manifest, tree, options)
        self.assert_row(result, ".rig/VERSION", "refuse", "path-escape")

    def test_added_ignore_line_is_removed_only_when_still_exact(self):
        ignore = [{"file": ".git/info/exclude", "line": "/.rigpath", "pre_count": 0}]
        baseline = {
            "schema_version": 1,
            "paths": {".git/info/exclude": {"before": {"state": "absent"}}},
            "ignore_lines": ignore,
        }
        exact = {
            "paths": {
                ".git/info/exclude": {
                    "state": "file",
                    "lines": ["/.rigpath", "/user-line"],
                }
            }
        }
        result = uninstall_plan.plan(baseline, {}, exact)
        self.assert_row(result, ".git/info/exclude", "restore", "ignore-line-remove")

        edited = {
            "paths": {
                ".git/info/exclude": {
                    "state": "file",
                    "lines": ["/.rigpath", "/.rigpath", "/user-line"],
                }
            }
        }
        result = uninstall_plan.plan(baseline, {}, edited)
        self.assert_row(result, ".git/info/exclude", "keep", "ignore-line-edited")

    # -- determinism ---------------------------------------------------------

    def _determinism_fixture(self):
        baseline = {
            "schema_version": 1,
            "paths": {
                "bin/rig": {"before": {"state": "absent"}, "after": file_state("v1")},
                "CLAUDE.md": {
                    "before": file_state("prose"),
                    "after": file_state("rig prose"),
                },
            },
        }
        manifest = {
            "entries": {
                "bin/rig": {"owner": "rig", "sha256": sha("v1")},
                "CLAUDE.md": {"owner": "user", "sha256": sha("rig prose")},
            }
        }
        tree = {
            "paths": {
                "bin/rig": file_state("v1"),
                "CLAUDE.md": file_state("rig prose"),
            }
        }
        return baseline, manifest, tree

    def test_rows_are_sorted_and_the_second_plan_is_byte_identical(self):
        baseline, manifest, tree = self._determinism_fixture()
        first = uninstall_plan.plan(baseline, manifest, tree)
        second = uninstall_plan.plan(baseline, manifest, tree)
        first_bytes = json.dumps(first, sort_keys=True, separators=(",", ":"))
        second_bytes = json.dumps(second, sort_keys=True, separators=(",", ":"))
        self.assertEqual(first_bytes, second_bytes)
        self.assertEqual(first["plan_sha256"], second["plan_sha256"])
        paths = [row["path"] for row in first["rows"]]
        self.assertEqual(paths, sorted(paths))
        self.assertNotIn("captured_at", first_bytes)
        self.assertNotIn("timestamp", first_bytes)

    def test_plan_hash_ignores_input_mapping_order(self):
        baseline, manifest, tree = self._determinism_fixture()
        reordered_baseline = {
            "paths": dict(reversed(list(baseline["paths"].items()))),
            "schema_version": 1,
        }
        reordered_manifest = {
            "entries": dict(reversed(list(manifest["entries"].items())))
        }
        first = uninstall_plan.plan(baseline, manifest, tree)
        second = uninstall_plan.plan(reordered_baseline, reordered_manifest, tree)
        self.assertEqual(first["plan_sha256"], second["plan_sha256"])

    def test_plan_does_not_mutate_the_callers_tree(self):
        baseline = {
            "schema_version": 1,
            "paths": {},
            "ignore_lines": [
                {"file": "exclude", "line": "RIG_LINE", "pre_count": 0}
            ],
        }
        nested = {"paths": {}}
        nested_before = copy.deepcopy(nested)
        uninstall_plan.plan(baseline, {}, nested)
        self.assertEqual(nested, nested_before)

        flat = {}
        uninstall_plan.plan(baseline, {}, flat)
        self.assertEqual(flat, {})

    def test_outcome_vocabulary_is_documented(self):
        import ast

        tree = ast.parse(PLANNER.read_text(encoding="utf-8"))
        outcomes = set()
        for node in ast.walk(tree):
            if (
                isinstance(node, ast.Call)
                and isinstance(node.func, ast.Name)
                and node.func.id == "_row"
                and len(node.args) >= 3
            ):
                action, reason = node.args[1], node.args[2]
                if isinstance(action, ast.Constant) and isinstance(reason, ast.Constant):
                    outcomes.add((action.value, reason.value))
        # Reasons passed through the `safety` and baseline `reason` locals.
        for reason in (
            "unsafe-path",
            "symlink",
            "path-escape",
            "no-baseline",
            "incomplete-baseline",
        ):
            outcomes.add(("refuse", reason))
        expected = {
            ("delete", "agents-block-remove"),
            ("delete", "merged-config-created"),
            ("delete", "rig-created-dir"),
            ("delete", "rig-owned-unchanged"),
            ("ignore", "already-removed"),
            ("ignore", "not-rig"),
            ("keep", "agents-block-conflict"),
            ("keep", "agents-block-unverified"),
            ("keep", "already-at-baseline"),
            ("keep", "already-removed"),
            ("keep", "both-modified"),
            ("keep", "ignore-line-edited"),
            ("keep", "keep-data"),
            ("keep", "legacy-no-owner"),
            ("keep", "modified"),
            ("keep", "owner-user"),
            ("keep", "shared-directory"),
            ("keep", "type-conflict"),
            ("keep", "unbaselined"),
            ("keep", "unbaselined-unowned"),
            ("keep", "unrestorable"),
            ("keep", "unrestorable-block"),
            ("keep", "unrestorable-config"),
            ("keep", "user-edited-config"),
            ("keep", "user-modified"),
            ("refuse", "agents-block-conflict"),
            ("refuse", "case-collision"),
            ("refuse", "incomplete-baseline"),
            ("refuse", "no-baseline"),
            ("refuse", "path-escape"),
            ("refuse", "symlink"),
            ("refuse", "unsafe-path"),
            ("restore", "agents-block-restore"),
            ("restore", "ignore-line-remove"),
            ("restore", "merged-config-restore"),
            ("restore", "merged-config-unmerge"),
            ("restore", "restore-baseline"),
            ("restore", "restore-symlink"),
        }
        self.assertEqual(outcomes, expected)
        self.assertEqual(len(outcomes), 38)
        docstring = uninstall_plan.__doc__ or ""
        for _, reason in outcomes:
            self.assertIn(reason, docstring)

    # -- CLI: read-only and repeatable --------------------------------------

    def _snapshot(self, root):
        snapshot = {}
        for path in sorted(root.rglob("*")):
            relative = path.relative_to(root).as_posix()
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                snapshot[relative] = ("symlink", os.readlink(path))
            elif stat.S_ISDIR(info.st_mode):
                snapshot[relative] = ("dir", stat.S_IMODE(info.st_mode))
            else:
                snapshot[relative] = (
                    "file",
                    hashlib.sha256(path.read_bytes()).hexdigest(),
                    stat.S_IMODE(info.st_mode),
                )
        return snapshot

    def test_cli_makes_no_writes_and_a_second_dry_run_is_byte_identical(self):
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            root = base / "project"
            (root / "bin").mkdir(parents=True)
            (root / "bin" / "rig").write_text("v1", encoding="utf-8")
            (root / "user.txt").write_text("keep me", encoding="utf-8")

            baseline = {
                "schema_version": 1,
                "paths": {
                    "bin/rig": {
                        "before": {"state": "absent"},
                        "after": file_state("v1"),
                    }
                },
            }
            manifest = {"entries": {"bin/rig": {"owner": "rig", "sha256": sha("v1")}}}
            for name, document in (
                ("baseline.json", baseline),
                ("manifest.json", manifest),
            ):
                (base / name).write_text(json.dumps(document), encoding="utf-8")

            before = self._snapshot(root)
            command = [
                sys.executable,
                str(PLANNER),
                "--baseline",
                str(base / "baseline.json"),
                "--manifest",
                str(base / "manifest.json"),
                "--root",
                str(root),
                "--dry-run",
                "--json",
            ]
            first = subprocess.run(command, capture_output=True, text=True)
            second = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual(second.returncode, 0, second.stderr)
            self.assertEqual(first.stdout, second.stdout)
            plan = json.loads(first.stdout)
            rows = {row["path"]: row for row in plan["rows"]}
            self.assertEqual(rows["bin/rig"]["action"], "delete")
            self.assertEqual(self._snapshot(root), before)

    def test_cli_resolves_the_external_rig_tree_from_the_baseline_anchor(self):
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            root = base / "project"
            external = base / "external-rig"
            (root / "bin").mkdir(parents=True)
            (root / "bin" / "rig").write_text("v1", encoding="utf-8")
            (external / "processes").mkdir(parents=True)
            (external / "processes" / "SHIP.md").write_text("process", encoding="utf-8")
            baseline = {
                "schema_version": 1,
                "paths": {"bin/rig": {"before": {"state": "absent"},
                                      "after": file_state("v1")}},
                "rig_paths": {"processes/SHIP.md": {"before": {"state": "absent"},
                                                   "after": file_state("process")}},
                "anchor": {"root": str(root), "rig_dir": str(external)},
            }
            manifest = {"entries": {
                "bin/rig": {"owner": "rig", "sha256": sha("v1")},
                ".rig/processes/SHIP.md": {"owner": "rig", "sha256": sha("process")},
            }}
            (base / "baseline.json").write_text(json.dumps(baseline), encoding="utf-8")
            (base / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(PLANNER),
                    "--baseline",
                    str(base / "baseline.json"),
                    "--manifest",
                    str(base / "manifest.json"),
                    "--root",
                    str(root),
                    "--json",
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            rows = {row["path"]: row for row in json.loads(result.stdout)["rows"]}
            self.assertEqual(rows[".rig/processes/SHIP.md"]["action"], "delete")
            self.assertEqual(rows[".rig/processes/SHIP.md"]["reason"],
                             "rig-owned-unchanged")

    def test_cli_refuses_missing_baseline_with_exit_3(self):
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            root = base / "project"
            (root / "bin").mkdir(parents=True)
            (root / "bin" / "rig").write_text("v1", encoding="utf-8")
            manifest = {"entries": {"bin/rig": {"owner": "rig", "sha256": sha("v1")}}}
            (base / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(PLANNER),
                    "--manifest",
                    str(base / "manifest.json"),
                    "--root",
                    str(root),
                    "--json",
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 3, result.stderr)
            plan = json.loads(result.stdout)
            self.assertEqual(plan["baseline"], "missing")
            self.assertEqual(
                [(row["path"], row["action"]) for row in plan["rows"]],
                [("bin/rig", "refuse")],
            )

    def test_cli_refuses_a_symlinked_destination(self):
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            root = base / "project"
            root.mkdir()
            outside = base / "outside.txt"
            outside.write_text("target", encoding="utf-8")
            (root / "hook.sh").symlink_to(outside)
            baseline = {
                "schema_version": 1,
                "paths": {
                    "hook.sh": {
                        "before": {"state": "absent"},
                        "after": file_state("installed"),
                    }
                },
            }
            manifest = {"entries": {"hook.sh": {"owner": "rig", "sha256": sha("installed")}}}
            (base / "baseline.json").write_text(json.dumps(baseline), encoding="utf-8")
            (base / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(PLANNER),
                    "--baseline",
                    str(base / "baseline.json"),
                    "--manifest",
                    str(base / "manifest.json"),
                    "--root",
                    str(root),
                    "--json",
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 3, result.stderr)
            plan = json.loads(result.stdout)
            self.assertEqual(plan["rows"][0]["action"], "refuse")
            self.assertEqual(plan["rows"][0]["reason"], "symlink")

    def test_cli_resolves_agents_block_against_its_recorded_root(self):
        # #1114: the Codex global layer roots the manifest at $HOME while the
        # pointer AGENTS.md lives under ~/.codex.
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            home = base / "home"
            codex = home / ".codex"
            codex.mkdir(parents=True)
            text = (
                "user instructions\n"
                "<!-- rig:global-brain:start -->\n"
                "managed body\n"
                "<!-- rig:global-brain:end -->\n"
            )
            (codex / "AGENTS.md").write_text(text, encoding="utf-8")
            baseline = {
                "schema_version": 1,
                "anchor": {
                    "root": str(home),
                    "agents_root": str(codex),
                },
                "paths": {},
                "agents_block": {
                    "path": "AGENTS.md",
                    "root": str(codex),
                    "before": {"state": "absent"},
                    "after": file_state(text),
                    "body_sha256": sha("managed body"),
                },
            }
            manifest = {"entries": {}}
            (base / "baseline.json").write_text(json.dumps(baseline), encoding="utf-8")
            (base / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(PLANNER),
                    "--baseline",
                    str(base / "baseline.json"),
                    "--manifest",
                    str(base / "manifest.json"),
                    "--root",
                    str(home),
                    "--json",
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            rows = {row["path"]: row for row in json.loads(result.stdout)["rows"]}
            self.assertEqual(
                (rows["AGENTS.md"]["action"], rows["AGENTS.md"]["reason"]),
                ("delete", "agents-block-remove"),
                rows["AGENTS.md"],
            )

    def test_cli_root_mode_sets_anchor_roots(self):
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            root = base / "project"
            (root / "bin").mkdir(parents=True)
            (root / "bin" / "rig").write_text("v1", encoding="utf-8")
            rig = root / ".rig"
            rig.mkdir()
            baseline = {"schema_version": 1, "paths": {}}
            manifest = {"entries": {}}
            (base / "baseline.json").write_text(json.dumps(baseline), encoding="utf-8")
            (base / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")

            captured = {}
            original = uninstall_plan.plan

            def capture(baseline_doc, manifest_doc, tree, options=None):
                captured["options"] = options
                return {
                    "schema_version": 1,
                    "kind": "uninstall-plan",
                    "status": "ok",
                    "baseline": "present",
                    "rows": [],
                    "plan_sha256": "x",
                }

            uninstall_plan.plan = capture
            try:
                with redirect_stdout(io.StringIO()):
                    status = uninstall_plan.main(
                        [
                            "--baseline",
                            str(base / "baseline.json"),
                            "--manifest",
                            str(base / "manifest.json"),
                            "--root",
                            str(root),
                            "--json",
                        ]
                    )
            finally:
                uninstall_plan.plan = original

            self.assertEqual(status, 0)
            self.assertEqual(
                captured["options"]["anchor_roots"],
                sorted({os.path.realpath(root), os.path.realpath(rig)}),
            )

    def test_cli_root_mode_uses_the_baseline_rig_dir_anchor(self):
        with tempfile.TemporaryDirectory() as directory:
            base = pathlib.Path(directory)
            root = base / "project"
            root.mkdir()
            external = base / "external-rig"
            external.mkdir()
            baseline = {
                "schema_version": 1,
                "paths": {},
                "anchor": {"rig_dir": str(external)},
            }
            (base / "baseline.json").write_text(json.dumps(baseline), encoding="utf-8")

            captured = {}
            original = uninstall_plan.plan

            def capture(baseline_doc, manifest_doc, tree, options=None):
                captured["options"] = options
                return {
                    "schema_version": 1,
                    "kind": "uninstall-plan",
                    "status": "ok",
                    "baseline": "present",
                    "rows": [],
                    "plan_sha256": "x",
                }

            uninstall_plan.plan = capture
            try:
                with redirect_stdout(io.StringIO()):
                    status = uninstall_plan.main(
                        [
                            "--baseline",
                            str(base / "baseline.json"),
                            "--root",
                            str(root),
                            "--json",
                        ]
                    )
            finally:
                uninstall_plan.plan = original

            self.assertEqual(status, 0)
            self.assertIn(
                os.path.realpath(external), captured["options"]["anchor_roots"]
            )


def _load_baseline_module():
    spec = importlib.util.spec_from_file_location("install_baseline", BASELINE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


install_baseline = _load_baseline_module()


def run_baseline(*args):
    return subprocess.run(
        [sys.executable, str(BASELINE), *map(str, args)],
        capture_output=True,
        text=True,
    )


def read_json(path):
    return json.loads(pathlib.Path(path).read_text(encoding="utf-8"))


class BaselineCaptureTest(unittest.TestCase):
    """Capture semantics for installer/install-baseline.py (#1075, slice S1)."""

    CAPTURED_AT = "2026-01-02T03:04:05Z"
    COMPLETED_AT = "2026-01-02T04:05:06Z"

    def begin(self, root, file, *extra, layer="project", host="project", **kwargs):
        args = [
            "begin",
            "--file", file,
            "--layer", layer,
            "--host", host,
            "--root", root,
            "--installer-version", kwargs.pop("version", "9.9.9"),
            "--captured-at", kwargs.pop("captured_at", self.CAPTURED_AT),
        ]
        for key, flag in (
            ("rel_paths", "--rel-path"),
            ("rig_paths", "--rig-path"),
            ("merged", "--merged-config"),
            ("ignore", "--ignore-file"),
        ):
            for value in kwargs.pop(key, []) or []:
                args.extend((flag, value))
        for key, flag in (
            ("rig_dir", "--rig-dir"),
            ("templates", "--templates"),
            ("providers", "--providers"),
            ("tracking", "--tracking"),
            ("agents_file", "--agents-file"),
        ):
            value = kwargs.pop(key, None)
            if value:
                args.extend((flag, value))
        self.assertFalse(kwargs, f"unused begin kwargs: {kwargs}")
        return run_baseline(*args, *extra)

    def finish(self, file, *extra, **kwargs):
        args = ["finish", "--file", file, "--completed-at", self.COMPLETED_AT]
        for value in kwargs.get("require", []) or []:
            args.extend(("--require", value))
        for value in kwargs.get("require_rig", []) or []:
            args.extend(("--require-rig", value))
        return run_baseline(*args, *extra)

    def assert_ok(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    # -- schema and touch set ------------------------------------------------

    def test_coarse_touch_set_is_byte_equal_to_the_installer_preflight_list(self):
        text = (ROOT / "install.sh").read_text(encoding="utf-8")
        start = text.index("preflight_snapshot_project() {")
        segment = text[start:text.index("\n}", start) + 2]
        block = segment.split("rel_paths=(", 1)[1]
        block = block[:block.index(")")]
        listed = tuple(re.findall(r'"([^"]+)"', block))
        self.assertEqual(listed, install_baseline.PROJECT_COARSE_PATHS)

    def test_project_touch_set_covers_every_template_file_and_generated_path(self):
        templates = ROOT / "templates" / "project"
        paths, rig_paths, merged = install_baseline.derive_project_touch_set(
            str(templates), ["codex", "opencode"], "external"
        )
        for rel in install_baseline._walk_files(str(templates)):
            if rel in install_baseline.MERGED_CONFIGS["project"]:
                self.assertIn(rel, merged, rel)
            elif rel.startswith(".rig/"):
                self.assertIn(rel[len(".rig/"):], rig_paths, rel)
            else:
                self.assertIn(rel, paths, rel)
        self.assertIn(".agents/skills/rig-debug/SKILL.md", paths)
        self.assertIn(".agents/skills/rig-debug/references/command.md", paths)
        self.assertIn(".opencode/skills/rig-debug/SKILL.md", paths)
        self.assertIn(".opencode/commands/rig-debug.md", paths)
        self.assertNotIn(".claude/settings.json", paths)
        self.assertIn(".claude/settings.json", merged)
        # The voice contract comes from templates/global, not the project
        # templates walk, and lives at the Rig root (#1075).
        self.assertIn("VIBE.md", rig_paths)

    def test_repo_tracking_folds_the_rig_tree_under_the_project_anchor(self):
        templates = ROOT / "templates" / "project"
        paths, rig_paths, _ = install_baseline.derive_project_touch_set(
            str(templates), ["claude"], "repo", ".rig"
        )
        self.assertIn(".rig", paths)
        self.assertIn(".rig/VERSION", paths)
        self.assertIn(".rig/processes/SHIP_WORKFLOW.md", paths)
        self.assertIn(".rig/VIBE.md", paths)
        self.assertEqual(rig_paths, [])

    def test_global_touch_sets_are_provider_specific(self):
        templates = ROOT / "templates" / "global"
        claude_paths, claude_merged = install_baseline.derive_global_touch_set(
            "claude", str(templates)
        )
        self.assertIn("CLAUDE.md", claude_paths)
        self.assertIn("skills/rig-debug-basics.md", claude_paths)
        self.assertIn("settings.json", claude_merged)

        codex_paths, codex_merged = install_baseline.derive_global_touch_set(
            "codex", str(templates), ".agents/"
        )
        self.assertIn(".agents/rig/global.md", codex_paths)
        self.assertIn(".agents/rig-rules/workflow.md", codex_paths)
        self.assertIn(".agents/skills/rig-debug-basics/SKILL.md", codex_paths)
        self.assertIn(".agents/bin/rig-vibe", codex_paths)
        self.assertNotIn("CLAUDE.md", codex_paths)
        self.assertIn("config.toml", codex_merged)

    # -- two-phase capture ---------------------------------------------------

    def test_begin_writes_only_a_staging_record_with_before_state(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            (root / ".claude").mkdir(parents=True)
            root.joinpath("CLAUDE.md").write_text("user prose\n")
            root.joinpath(".claude/settings.json").write_text('{"user": true}\n')
            record = root / ".rig" / "memory" / "install-baseline.json"

            result = self.begin(
                root,
                record,
                rel_paths=["CLAUDE.md", "bin/rig"],
                merged=[".claude/settings.json"],
            )
            self.assert_ok(result)

            self.assertFalse(record.exists(), "begin must not publish the final record")
            staging = pathlib.Path(str(record) + ".staging")
            self.assertTrue(staging.is_file())
            self.assertEqual(stat.S_IMODE(os.lstat(staging).st_mode), 0o600)
            document = read_json(staging)
            self.assertFalse(document["complete"])
            self.assertEqual(document["baseline"], "incomplete")
            self.assertEqual(document["captured_at"], self.CAPTURED_AT)
            self.assertEqual(document["paths"]["CLAUDE.md"]["before"]["sha256"], sha("user prose\n"))
            self.assertEqual(document["paths"]["bin/rig"]["before"], {"state": "absent"})
            self.assertNotIn("after", document["paths"]["CLAUDE.md"])

            merged = document["merged_configs"][".claude/settings.json"]
            self.assertEqual(merged["before"]["sha256"], sha('{"user": true}\n'))
            blob_dir = pathlib.Path(str(record).replace(".json", ".blobs"))
            blob = blob_dir / merged["before_blob"]
            self.assertEqual(blob.read_bytes(), b'{"user": true}\n')
            self.assertEqual(stat.S_IMODE(os.lstat(blob).st_mode), 0o600)

    def test_finish_records_after_and_publishes_exactly_once(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            root.joinpath("CLAUDE.md").write_text("user prose\n")
            record = root / ".rig" / "memory" / "install-baseline.json"
            self.assert_ok(self.begin(root, record, rel_paths=["CLAUDE.md", "bin/rig"]))

            root.joinpath("CLAUDE.md").write_text("rig prose\n")
            root.joinpath("bin").mkdir()
            root.joinpath("bin/rig").write_text("#!/bin/sh\n")
            self.assert_ok(self.finish(record))

            self.assertTrue(record.is_file())
            self.assertFalse(pathlib.Path(str(record) + ".staging").exists())
            self.assertEqual(stat.S_IMODE(os.lstat(record).st_mode), 0o600)
            document = read_json(record)
            self.assertTrue(document["complete"])
            self.assertEqual(document["baseline"], "complete")
            self.assertEqual(document["completed_at"], self.COMPLETED_AT)
            self.assertEqual(document["paths"]["CLAUDE.md"]["before"]["sha256"], sha("user prose\n"))
            self.assertEqual(document["paths"]["CLAUDE.md"]["after"]["sha256"], sha("rig prose\n"))
            self.assertEqual(document["paths"]["bin/rig"]["after"]["state"], "file")

            published = record.read_bytes()
            # A repeat begin and finish are no-ops; the published bytes never change.
            self.assert_ok(self.begin(root, record, version="10.0.0"))
            self.assert_ok(self.finish(record))
            self.assertEqual(record.read_bytes(), published)

    def test_a_second_begin_preserves_before_and_adds_a_late_path(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            root.joinpath("a.txt").write_text("first\n")
            record = root / "install-baseline.json"
            self.assert_ok(self.begin(root, record, rel_paths=["a.txt"]))
            first = read_json(pathlib.Path(str(record) + ".staging"))

            root.joinpath("a.txt").write_text("changed after begin\n")
            root.joinpath("b.txt").write_text("late\n")
            self.assert_ok(self.begin(root, record, rel_paths=["a.txt", "b.txt"]))
            second = read_json(pathlib.Path(str(record) + ".staging"))

            self.assertEqual(second["captured_at"], first["captured_at"])
            self.assertEqual(second["paths"]["a.txt"]["before"], first["paths"]["a.txt"]["before"])
            self.assertEqual(second["paths"]["b.txt"]["before"]["sha256"], sha("late\n"))

    def test_rebegin_refuses_a_changed_tracking_or_rig_anchor(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            rig_a = pathlib.Path(area) / "rig-a"
            rig_b = pathlib.Path(area) / "rig-b"
            rig_a.mkdir()
            rig_b.mkdir()

            tracking_record = root / "tracking-baseline.json"
            self.assert_ok(
                self.begin(
                    root,
                    tracking_record,
                    rel_paths=["a.txt"],
                    rig_dir=rig_a,
                    tracking="external",
                )
            )
            changed_tracking = self.begin(
                root,
                tracking_record,
                rel_paths=["a.txt"],
                rig_dir=rig_a,
                tracking="repo",
            )
            self.assertEqual(changed_tracking.returncode, 3, changed_tracking.stderr)
            self.assertIn("staging-mismatch", changed_tracking.stderr)
            self.assertIn("tracking", changed_tracking.stderr)

            anchor_record = root / "anchor-baseline.json"
            self.assert_ok(
                self.begin(
                    root,
                    anchor_record,
                    rel_paths=["a.txt"],
                    rig_dir=rig_a,
                    tracking="external",
                )
            )
            changed_anchor = self.begin(
                root,
                anchor_record,
                rel_paths=["a.txt"],
                rig_dir=rig_b,
                tracking="external",
            )
            self.assertEqual(changed_anchor.returncode, 3, changed_anchor.stderr)
            self.assertIn("staging-mismatch", changed_anchor.stderr)
            self.assertIn("rig_dir", changed_anchor.stderr)

    def test_a_refused_begin_publishes_no_blob_bytes(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            (root / ".claude").mkdir(parents=True)
            root.joinpath(".claude/settings.json").write_text(
                '{"env": {"TOKEN": "sk-secret-should-not-leak"}}\n'
            )
            outside = pathlib.Path(area) / "outside"
            outside.mkdir()
            root.joinpath("ignore-bad").write_bytes(b"\xff\xfe")
            record = root / ".rig" / "memory" / "install-baseline.json"

            result = self.begin(
                root,
                record,
                merged=[".claude/settings.json"],
                ignore=["ignore-bad"],
            )
            self.assertEqual(result.returncode, 5, result.stderr)
            self.assertIn("unreadable-path", result.stderr)
            self.assertFalse(record.exists())
            self.assertFalse(pathlib.Path(str(record) + ".staging").exists())
            blob_dir = pathlib.Path(str(record).replace(".json", ".blobs"))
            self.assertFalse(blob_dir.exists(), "a refused begin published blobs")
            self.assertNotIn(
                "sk-secret-should-not-leak",
                "\n".join(
                    path.read_text(errors="ignore")
                    for path in record.parent.glob("**/*")
                    if path.is_file()
                )
                if record.parent.exists()
                else "",
            )

    def test_finish_refuses_a_required_path_that_was_never_baselined(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            record = root / "install-baseline.json"
            self.assert_ok(self.begin(root, record, rel_paths=["a.txt"]))

            result = self.finish(record, require=["bin/rig"])
            self.assertEqual(result.returncode, 4, result.stderr)
            self.assertIn("unbaselined-path", result.stderr)
            self.assertFalse(record.exists())
            self.assertTrue(pathlib.Path(str(record) + ".staging").exists())

    def test_begin_refuses_paths_that_escape_the_anchor(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            record = root / "install-baseline.json"
            for rel in ("../outside", "/etc/passwd"):
                result = self.begin(root, record, rel_paths=[rel])
                self.assertEqual(result.returncode, 5, rel)
                self.assertIn("unsafe-path", result.stderr)
                self.assertFalse(record.exists())
                staging = pathlib.Path(str(record) + ".staging")
                self.assertFalse(staging.exists(), "a refused begin writes nothing")
            with self.assertRaises(install_baseline.BaselineError) as refused:
                install_baseline._validate_rel("safe/\x00evil")
            self.assertEqual(refused.exception.code, "unsafe-path")

    def test_symlinked_destination_is_recorded_not_followed(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            outside = pathlib.Path(area) / "outside.conf"
            outside.write_text("secret\n")
            root.joinpath("linked.conf").symlink_to(outside)
            record = root / "install-baseline.json"

            self.assert_ok(self.begin(root, record, rel_paths=["linked.conf"]))
            document = read_json(pathlib.Path(str(record) + ".staging"))
            descriptor = document["paths"]["linked.conf"]["before"]
            self.assertEqual(descriptor["state"], "symlink")
            self.assertEqual(descriptor["target"], str(outside))
            self.assertNotIn("sha256", descriptor)

    def test_symlinked_ancestor_is_refused(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            outside = pathlib.Path(area) / "elsewhere"
            outside.mkdir()
            outside.joinpath("file").write_text("x\n")
            root.joinpath("linked").symlink_to(outside)
            record = root / "install-baseline.json"

            result = self.begin(root, record, rel_paths=["linked/file"])
            self.assertEqual(result.returncode, 5, result.stderr)
            self.assertIn("symlink-ancestor", result.stderr)
            self.assertFalse(pathlib.Path(str(record) + ".staging").exists())

    # -- merged configs, ignore lines, agents block --------------------------

    def test_merged_config_blobs_hold_the_exact_pre_and_post_bytes(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            (root / ".codex").mkdir(parents=True)
            root.joinpath(".codex/config.toml").write_text("[user]\nkey = 1\n")
            record = root / "install-baseline.json"
            self.assert_ok(self.begin(root, record, merged=[".codex/config.toml"]))

            root.joinpath(".codex/config.toml").write_text('[user]\nkey = 1\n\n[rig]\nrun = true\n')
            self.assert_ok(self.finish(record))
            document = read_json(record)
            entry = document["merged_configs"][".codex/config.toml"]
            blob_dir = pathlib.Path(str(record).replace(".json", ".blobs"))
            self.assertEqual(
                (blob_dir / entry["before_blob"]).read_bytes(), b"[user]\nkey = 1\n"
            )
            self.assertEqual(
                (blob_dir / entry["after_blob"]).read_bytes(),
                b'[user]\nkey = 1\n\n[rig]\nrun = true\n',
            )

    def test_ignore_lines_are_derived_only_for_the_exact_single_addition(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            root.joinpath(".gitignore").write_text("user-line\n")
            record = root / "install-baseline.json"
            self.assert_ok(self.begin(root, record, ignore=[".gitignore"]))

            root.joinpath(".gitignore").write_text("user-line\n/.rigpath\n")
            self.assert_ok(self.finish(record))
            document = read_json(record)
            self.assertEqual(
                document["ignore_lines"],
                [{"file": ".gitignore", "line": "/.rigpath", "pre_count": 0}],
            )
            self.assertIn(".gitignore", document["paths"])

    def test_duplicated_ignore_line_is_not_recorded_as_removable(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            root.joinpath(".gitignore").write_text("user-line\n")
            record = root / "install-baseline.json"
            self.assert_ok(self.begin(root, record, ignore=[".gitignore"]))
            root.joinpath(".gitignore").write_text("user-line\n/.rigpath\n/.rigpath\n")
            self.assert_ok(self.finish(record))
            self.assertEqual(read_json(record)["ignore_lines"], [])

    def test_unbalanced_agents_block_refuses_the_final_record(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "codex"
            root.mkdir()
            record = pathlib.Path(area) / "baselines" / "global-codex.json"
            self.assert_ok(
                self.begin(
                    root,
                    record,
                    layer="global",
                    host="codex",
                    agents_file=root / "AGENTS.md",
                )
            )
            root.joinpath("AGENTS.md").write_text(
                "<!-- rig:global-brain:start -->\nbody\n"
            )
            result = self.finish(record)
            self.assertEqual(result.returncode, 3, result.stderr)
            self.assertIn("agents-block-conflict", result.stderr)
            self.assertFalse(record.exists())
            self.assertTrue(pathlib.Path(str(record) + ".staging").exists())

    def test_balanced_agents_block_records_the_managed_body(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "codex"
            root.mkdir()
            root.joinpath("AGENTS.md").write_text("user instructions\n")
            record = pathlib.Path(area) / "baselines" / "global-codex.json"
            self.assert_ok(
                self.begin(
                    root,
                    record,
                    layer="global",
                    host="codex",
                    agents_file=root / "AGENTS.md",
                )
            )
            text = (
                "user instructions\n"
                "<!-- rig:global-brain:start -->\n"
                "managed body\n"
                "<!-- rig:global-brain:end -->\n"
            )
            root.joinpath("AGENTS.md").write_text(text)
            self.assert_ok(self.finish(record))
            document = read_json(record)
            block = document["agents_block"]
            self.assertEqual(block["path"], "AGENTS.md")
            self.assertEqual(block["body_sha256"], sha("managed body"))
            self.assertEqual(block["before"]["sha256"], sha("user instructions\n"))
            self.assertEqual(block["after"]["sha256"], sha(text))

    def test_check_reports_baselined_and_unbaselined_paths(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            root.mkdir()
            record = root / "install-baseline.json"
            self.assert_ok(self.begin(root, record, rel_paths=["a.txt"]))
            ok = run_baseline("check", "--file", record, "--rel", "a.txt")
            self.assertEqual(ok.returncode, 0, ok.stderr)
            missing = run_baseline("check", "--file", record, "--rel", "unknown.txt")
            self.assertEqual(missing.returncode, 4, missing.stderr)
            self.assertIn("unbaselined-path", missing.stderr)

    def test_atomic_record_and_blob_modes(self):
        with tempfile.TemporaryDirectory() as area:
            root = pathlib.Path(area) / "project"
            (root / ".claude").mkdir(parents=True)
            root.joinpath(".claude/settings.json").write_text("{}\n")
            record = root / ".rig" / "memory" / "install-baseline.json"
            self.assert_ok(
                self.begin(root, record, merged=[".claude/settings.json"])
            )
            staging = pathlib.Path(str(record) + ".staging")
            self.assertEqual(stat.S_IMODE(os.lstat(staging).st_mode), 0o600)
            directory_mode = stat.S_IMODE(os.lstat(record.parent).st_mode)
            self.assertEqual(directory_mode, 0o700)
            self.assert_ok(self.finish(record))
            document = read_json(record)
            self.assertEqual(stat.S_IMODE(os.lstat(record).st_mode), 0o600)
            blob_dir = pathlib.Path(str(record).replace(".json", ".blobs"))
            blob = blob_dir / document["merged_configs"][".claude/settings.json"]["before_blob"]
            self.assertEqual(stat.S_IMODE(os.lstat(blob).st_mode), 0o600)


if __name__ == "__main__":
    unittest.main(verbosity=2)
