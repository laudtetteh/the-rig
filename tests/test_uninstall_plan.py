#!/usr/bin/env python3
"""Focused tests for the read-only uninstall planner (issue #1075, slice S2).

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
import stat
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

ROOT = pathlib.Path(__file__).resolve().parent.parent
PLANNER = ROOT / "installer" / "uninstall-plan.py"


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

    def test_manifest_path_missing_from_baseline_is_refused(self):
        baseline = {"schema_version": 1, "paths": {}}
        manifest = {"entries": {"bin/rig": {"owner": "rig", "sha256": sha("v1")}}}
        tree = {"paths": {"bin/rig": file_state("v1")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, "bin/rig", "refuse", "unbaselined")
        self.assertEqual(result["status"], "refused")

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

    def test_unbaselined_merged_config_is_refused(self):
        # A manifest-side merged-config hash is not a baseline. Without a
        # baseline entry the planner cannot prove what was there first.
        baseline = {"schema_version": 1, "paths": {}}
        manifest = {
            "entries": {},
            "merged_configs": {
                ".claude/settings.json": {"sha256": sha("rig config")},
            },
        }
        tree = {"paths": {".claude/settings.json": file_state("rig config")}}
        result = uninstall_plan.plan(baseline, manifest, tree)
        self.assert_row(result, ".claude/settings.json", "refuse", "unbaselined")
        self.assertEqual(result["status"], "refused")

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
            ("refuse", "unbaselined"),
            ("refuse", "unsafe-path"),
            ("restore", "agents-block-restore"),
            ("restore", "ignore-line-remove"),
            ("restore", "merged-config-restore"),
            ("restore", "restore-baseline"),
            ("restore", "restore-symlink"),
        }
        self.assertEqual(outcomes, expected)
        self.assertEqual(len(outcomes), 37)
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


if __name__ == "__main__":
    unittest.main(verbosity=2)
