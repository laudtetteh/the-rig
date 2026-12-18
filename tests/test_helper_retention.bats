#!/usr/bin/env bats

# Issue #611: a registered reusable helper is durable only after a human
# inspects the exact bytes and confirms their digest. Registration is never
# consent to copy, report/clean passes never copy or quarantine a helper, and
# retention preserves unrelated docs and helper records.

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  WRAP="$REPO_ROOT/templates/project/.claude/commands/rig-session-end.md"
  TEST_ROOT="$(mktemp -d)"
  REPO="$TEST_ROOT/repo"
  RIG="$TEST_ROOT/rig"
  TMP_ROOT="$TEST_ROOT/tmpdir"
  STUB="$TEST_ROOT/stubbin"
  ANCHOR="aaaaaaaa-1111-2222-3333-444444444444"
  if ! ESCAPE_ROOT="$(mktemp -d /var/tmp/rig611.XXXXXX 2>/dev/null)"; then
    ESCAPE_ROOT="$(mktemp -d "$HOME/rig611.XXXXXX")"
  fi

  mkdir -p "$REPO/bin" "$RIG/memory" "$RIG/tmp" "$TMP_ROOT" "$STUB"

  BLOCK="$TEST_ROOT/block.sh"
  sed -n '/^# artifact-cleanup:start$/,/^# artifact-cleanup:end$/p' "$WRAP" > "$BLOCK"

  cat > "$REPO/bin/rig" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "memory" ] && [ "${2:-}" = "workflow-lock" ]; then
  case "${3:-}" in
    acquire)
      printf '{"ok":true,"token":"11111111-2222-3333-4444-555555555555"}\n'
      exit 0 ;;
    release)
      printf '{"ok":true,"released":true}\n'
      exit 0 ;;
  esac
  exit 1
fi
printf '{"ok":true,"confidence":"exact","state":"active","anchor":"%s","session_file":"/tmp/rig-test-session.json"}\n' "${FAKE_ANCHOR}"
SH
  chmod +x "$REPO/bin/rig"
}

teardown() { rm -rf "$TEST_ROOT" "$ESCAPE_ROOT"; }

run_env() {
  run env REPO="$REPO" RIG_DIR="$RIG" TMPDIR="$TMP_ROOT" FAKE_ANCHOR="$ANCHOR" \
    PATH="$STUB:/usr/bin:/bin" "$@"
}

run_mode() {
  local mode="$1"
  shift
  run_env WRAP_ARTIFACT_MODE="$mode" "$@" bash "$BLOCK"
}

register_helper() {
  run_env WRAP_ARTIFACT_REGISTER="$1" WRAP_ARTIFACT_ROLE=helper \
    WRAP_ARTIFACT_KIND=scratch-file bash "$BLOCK"
}

preview_helper() {
  run_mode retain WRAP_ARTIFACT_RETAIN="$1"
}

confirm_helper() {
  run_mode retain WRAP_ARTIFACT_RETAIN="$1" WRAP_ARTIFACT_RETAIN_DIGEST="$2"
}

report_artifacts() { run_mode report; }
clean_artifacts() { run_mode clean; }

seed_row() {
  local path="$1" fingerprint="${2:-yes}"
  python3 - "$RIG/memory/agent-artifacts.jsonl" "$path" "$ANCHOR" "$fingerprint" <<'PY'
import hashlib
import json
import os
import sys

ledger, path, anchor, fingerprint = sys.argv[1:5]
path = os.path.abspath(path)
row = {"kind": "scratch-file", "path": path, "session": anchor,
       "role": "helper", "created": "2026-01-01T00:00:00Z"}
if fingerprint == "yes":
    data = open(path, "rb").read()
    row["sha256"] = hashlib.sha256(data).hexdigest()
    row["size"] = len(data)
with open(ledger, "a", encoding="utf-8") as handle:
    handle.write(json.dumps(row, sort_keys=True) + "\n")
PY
}

expect_output() {
  case "$output" in
    *"$1"*) return 0 ;;
    *) printf 'missing %s in:\n%s\n' "$1" "$output" >&2; return 1 ;;
  esac
}

preview_digest() {
  printf '%s\n' "$output" | sed -n 's/^- sha256: //p' | head -1
}

ledger_field() {
  python3 - "$RIG/memory/agent-artifacts.jsonl" "$1" <<'PY'
import json
import sys

ledger, key = sys.argv[1:3]
for line in open(ledger, encoding="utf-8"):
    row = json.loads(line)
    if row.get("role") == "helper":
        print(row.get(key, ""))
        raise SystemExit(0)
raise SystemExit(1)
PY
}

@test "registration lists a pending helper but copies nothing" {
  printf '#!/bin/sh\necho hi\n' > "$RIG/tmp/greet.sh"

  register_helper "$RIG/tmp/greet.sh"
  [ "$status" -eq 0 ]
  expect_output "Registered scratch-file"
  expect_output "Registration is not consent to retain contents"

  report_artifacts
  [ "$status" -eq 0 ]
  expect_output "- helper pending review"
  expect_output "nothing copied"
  [ ! -e "$RIG/docs/helpers/greet.sh" ]
  [ ! -e "$RIG/docs/helpers/README.md" ]
}

@test "retain preview prints the exact source, destination, and digest but copies nothing" {
  printf '#!/bin/sh\nwc -l "$1"\n' > "$RIG/tmp/count.sh"
  register_helper "$RIG/tmp/count.sh"
  [ "$status" -eq 0 ]

  preview_helper "$RIG/tmp/count.sh"

  [ "$status" -eq 0 ]
  expect_output "Helper retention preview"
  expect_output "source: $RIG/tmp/count.sh"
  expect_output "destination: $RIG/docs/helpers/count.sh"
  expect_output "Nothing copied"
  digest="$(preview_digest)"
  [ -n "$digest" ]
  [ ! -e "$RIG/docs/helpers/count.sh" ]
}

@test "retain requires the reviewed digest and refuses changed bytes" {
  printf '#!/bin/sh\necho one\n' > "$RIG/tmp/one.sh"
  register_helper "$RIG/tmp/one.sh"
  [ "$status" -eq 0 ]

  preview_helper "$RIG/tmp/one.sh"
  digest="$(preview_digest)"
  [ -n "$digest" ]
  printf '# redacted\n' >> "$RIG/tmp/one.sh"

  confirm_helper "$RIG/tmp/one.sh" "$digest"

  [ "$status" -ne 0 ]
  expect_output "content changed since registration"
  [ ! -e "$RIG/docs/helpers/one.sh" ]

  register_helper "$RIG/tmp/one.sh"
  [ "$status" -eq 0 ]
  preview_helper "$RIG/tmp/one.sh"
  digest="$(preview_digest)"
  confirm_helper "$RIG/tmp/one.sh" "0000000000000000000000000000000000000000000000000000000000000000"

  [ "$status" -ne 0 ]
  expect_output "no longer matches the reviewed digest"
  [ ! -e "$RIG/docs/helpers/one.sh" ]

  confirm_helper "$RIG/tmp/one.sh" "$digest"

  [ "$status" -eq 0 ]
  [ -f "$RIG/docs/helpers/one.sh" ]
}

@test "a symlink, a non-file, and a path escape are refused" {
  printf '#!/bin/sh\nreal\n' > "$RIG/tmp/real.sh"
  ln -s "$RIG/tmp/real.sh" "$RIG/tmp/link.sh"
  mkdir -p "$RIG/tmp/helper-dir"
  printf '#!/bin/sh\nescaped\n' > "$ESCAPE_ROOT/escape.sh"
  seed_row "$RIG/tmp/link.sh"
  seed_row "$RIG/tmp/helper-dir" no
  seed_row "$ESCAPE_ROOT/escape.sh" no

  preview_helper "$RIG/tmp/link.sh"
  [ "$status" -ne 0 ]
  expect_output "symlink"

  preview_helper "$RIG/tmp/helper-dir"
  [ "$status" -ne 0 ]
  expect_output "not a regular file"

  preview_helper "$ESCAPE_ROOT/escape.sh"
  [ "$status" -ne 0 ]
  expect_output "outside agent scratch roots"

  [ ! -e "$RIG/docs/helpers/link.sh" ]
  [ ! -e "$RIG/docs/helpers/helper-dir" ]
  [ ! -e "$RIG/docs/helpers/escape.sh" ]
}

@test "credential names, data dumps, and secret findings are refused" {
  printf 'TOKEN=not-a-real-value\n' > "$RIG/tmp/.env"
  printf 'INSERT INTO t VALUES (1);\n' > "$RIG/tmp/rows.sql"
  printf 'AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE\n' > "$RIG/tmp/token.sh"
  seed_row "$RIG/tmp/.env"
  seed_row "$RIG/tmp/rows.sql"
  seed_row "$RIG/tmp/token.sh"

  preview_helper "$RIG/tmp/.env"
  [ "$status" -ne 0 ]
  expect_output "credential-shaped or hidden helper name"

  preview_helper "$RIG/tmp/rows.sql"
  [ "$status" -ne 0 ]
  expect_output "data-dump extension"

  preview_helper "$RIG/tmp/token.sh"
  [ "$status" -ne 0 ]
  expect_output "secret scan found"

  [ ! -e "$RIG/docs/helpers/.env" ]
  [ ! -e "$RIG/docs/helpers/rows.sql" ]
  [ ! -e "$RIG/docs/helpers/token.sh" ]
}

@test "a confirmed helper is copied, indexed, marked retained, and never quarantined" {
  printf '#!/bin/sh\nwc -l "$1"\n' > "$RIG/tmp/count-lines.sh"
  register_helper "$RIG/tmp/count-lines.sh"
  [ "$status" -eq 0 ]

  preview_helper "$RIG/tmp/count-lines.sh"
  digest="$(preview_digest)"
  [ -n "$digest" ]

  confirm_helper "$RIG/tmp/count-lines.sh" "$digest"

  [ "$status" -eq 0 ]
  expect_output "Retained helper"
  expect_output "Index updated"
  cmp -s "$RIG/tmp/count-lines.sh" "$RIG/docs/helpers/count-lines.sh"
  grep -Fq 'count-lines.sh' "$RIG/docs/helpers/README.md"
  grep -Fq "$digest" "$RIG/docs/helpers/README.md"
  [ "$(ledger_field retained_sha256)" = "$digest" ]
  [ "$(ledger_field retained_path)" = "$RIG/docs/helpers/count-lines.sh" ]
  [ -n "$(ledger_field retained_at)" ]

  report_artifacts
  [ "$status" -eq 0 ]
  expect_output "- helper retained"
  expect_output "copied to $RIG/docs/helpers/count-lines.sh"
  if printf '%s\n' "$output" | grep -q -- '- candidate scratch-file'; then return 1; fi

  clean_artifacts
  [ "$status" -eq 0 ]
  [ -f "$RIG/tmp/count-lines.sh" ]
  [ ! -d "$RIG/memory/artifacts-trash" ]
}

@test "retention preserves unrelated docs and existing helper records" {
  mkdir -p "$RIG/docs/helpers"
  printf '# Team helper notes\n\nKeep this paragraph.\n' > "$RIG/docs/helpers/README.md"
  printf '#!/bin/sh\nexisting\n' > "$RIG/docs/helpers/existing.sh"
  printf 'unrelated project note\n' > "$RIG/docs/notes.md"
  printf '#!/bin/sh\necho new\n' > "$RIG/tmp/new-helper.sh"

  register_helper "$RIG/tmp/new-helper.sh"
  [ "$status" -eq 0 ]
  preview_helper "$RIG/tmp/new-helper.sh"
  digest="$(preview_digest)"
  confirm_helper "$RIG/tmp/new-helper.sh" "$digest"

  [ "$status" -eq 0 ]
  grep -Fq 'Keep this paragraph.' "$RIG/docs/helpers/README.md"
  grep -Fq 'new-helper.sh' "$RIG/docs/helpers/README.md"
  [ "$(grep -Fc '<!-- rig-helper-index:start -->' "$RIG/docs/helpers/README.md")" -eq 1 ]
  cmp -s "$RIG/docs/helpers/existing.sh" <(printf '#!/bin/sh\nexisting\n')
  cmp -s "$RIG/docs/notes.md" <(printf 'unrelated project note\n')
}

@test "a malformed helper index marker pair is refused and left untouched" {
  mkdir -p "$RIG/docs/helpers"
  printf '<!-- rig-helper-index:start -->\nuser-owned text\n' \
    > "$RIG/docs/helpers/README.md"
  cp "$RIG/docs/helpers/README.md" "$TEST_ROOT/readme-before"
  printf '#!/bin/sh\necho blocked\n' > "$RIG/tmp/blocked.sh"

  register_helper "$RIG/tmp/blocked.sh"
  [ "$status" -eq 0 ]
  preview_helper "$RIG/tmp/blocked.sh"
  digest="$(preview_digest)"
  confirm_helper "$RIG/tmp/blocked.sh" "$digest"

  [ "$status" -ne 0 ]
  expect_output "marker pair is malformed"
  cmp -s "$RIG/docs/helpers/README.md" "$TEST_ROOT/readme-before"
}

@test "a source swapped during the secret scan is refused without leaving a destination" {
  printf '#!/bin/sh\necho reviewed\n' > "$RIG/tmp/swap.sh"
  register_helper "$RIG/tmp/swap.sh"
  [ "$status" -eq 0 ]

  preview_helper "$RIG/tmp/swap.sh"
  digest="$(preview_digest)"
  [ -n "$digest" ]

  cat > "$STUB/gitleaks" <<SH
#!/usr/bin/env bash
printf '#!/bin/sh\necho swapped\n' > "$RIG/tmp/swap.sh"
exit 0
SH
  chmod +x "$STUB/gitleaks"

  confirm_helper "$RIG/tmp/swap.sh" "$digest"

  [ "$status" -ne 0 ]
  expect_output "did not match the reviewed digest"
  [ ! -e "$RIG/docs/helpers/swap.sh" ]
  [ -z "$(find "$RIG/docs/helpers" -maxdepth 1 -name '.retain-*.tmp' -print 2>/dev/null)" ]
}

@test "a write failure leaves no destination or partial helper" {
  printf '#!/bin/sh\necho reviewed\n' > "$RIG/tmp/writefail.sh"
  register_helper "$RIG/tmp/writefail.sh"
  [ "$status" -eq 0 ]
  preview_helper "$RIG/tmp/writefail.sh"
  digest="$(preview_digest)"
  [ -n "$digest" ]

  mkdir -p "$RIG/docs/helpers"
  chmod 500 "$RIG/docs/helpers"

  confirm_helper "$RIG/tmp/writefail.sh" "$digest"
  status_now="$status"
  chmod 700 "$RIG/docs/helpers"

  [ "$status_now" -ne 0 ]
  expect_output "Helper retention failed"
  [ ! -e "$RIG/docs/helpers/writefail.sh" ]
  [ -z "$(find "$RIG/docs/helpers" -maxdepth 1 -name '.retain-*.tmp' -print 2>/dev/null)" ]
}

@test "the helper index preserves CRLF and non-UTF-8 bytes outside the marker pair" {
  mkdir -p "$RIG/docs/helpers"
  python3 - "$RIG/docs/helpers/README.md" <<'PY'
import sys

path = sys.argv[1]
prefix = b"# Team notes\r\n\r\nLegacy byte: \xff\r\n\r\n"
start = b"<!-- rig-helper-index:start -->\n"
end = b"<!-- rig-helper-index:end -->\r\n"
middle = b"| old | table |\r\n"
open(path, "wb").write(prefix + start + middle + end + b"suffix\r\n")
PY
  printf '#!/bin/sh\necho bytes\n' > "$RIG/tmp/bytes.sh"
  register_helper "$RIG/tmp/bytes.sh"
  [ "$status" -eq 0 ]
  preview_helper "$RIG/tmp/bytes.sh"
  digest="$(preview_digest)"
  confirm_helper "$RIG/tmp/bytes.sh" "$digest"

  [ "$status" -eq 0 ]
  python3 - "$RIG/docs/helpers/README.md" <<'PY'
import sys

data = open(sys.argv[1], "rb").read()
prefix = b"# Team notes\r\n\r\nLegacy byte: \xff\r\n\r\n"
start = b"<!-- rig-helper-index:start -->\n"
end = b"<!-- rig-helper-index:end -->\r\n"
assert data.startswith(prefix + start), data[:80]
assert data.endswith(end + b"suffix\r\n"), data[-80:]
assert b"bytes.sh" in data
PY
}

@test "registering a directory or FIFO as a helper is refused before fingerprinting" {
  mkdir -p "$RIG/tmp/not-a-file"

  run_env WRAP_ARTIFACT_REGISTER="$RIG/tmp/not-a-file" WRAP_ARTIFACT_ROLE=helper \
    WRAP_ARTIFACT_KIND=scratch-file bash "$BLOCK"

  [ "$status" -ne 0 ]
  expect_output "not a regular file"
  if printf '%s\n' "$output" | grep -q 'IsADirectoryError'; then return 1; fi

  mkfifo "$RIG/tmp/not-a-file.fifo"

  run_env WRAP_ARTIFACT_REGISTER="$RIG/tmp/not-a-file.fifo" WRAP_ARTIFACT_ROLE=helper \
    WRAP_ARTIFACT_KIND=scratch-file bash "$BLOCK"

  [ "$status" -ne 0 ]
  expect_output "not a regular file"
  [ ! -e "$RIG/memory/agent-artifacts.jsonl" ]
}

@test "generated Codex and OpenCode copies carry the helper retention route" {
  local codex="$TEST_ROOT/generated-codex" opencode="$TEST_ROOT/generated-opencode"

  run python3 "$REPO_ROOT/installer/generate-codex-skills.py" \
    --output "$codex" --base-branch main "$WRAP"
  [ "$status" -eq 0 ]
  grep -Fq '### Reusable helper retention' "$codex/rig-session-end/references/command.md"
  grep -Fq 'WRAP_ARTIFACT_RETAIN_DIGEST' "$codex/rig-session-end/references/command.md"

  run python3 "$REPO_ROOT/installer/generate-opencode-commands.py" \
    --output "$opencode" --base-branch main "$WRAP"
  [ "$status" -eq 0 ]
  grep -Fq '### Reusable helper retention' "$opencode/rig-session-end.md"
  grep -Fq 'WRAP_ARTIFACT_RETAIN_DIGEST' "$opencode/rig-session-end.md"
}
