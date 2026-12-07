#!/usr/bin/env bash
# Fixture checks for .cursor/install-kstack.sh. No network and no token.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../.cursor/install-kstack.sh
source "${ROOT}/.cursor/install-kstack.sh"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

write_skill() {
  local file="$1"
  local flag_line="$2"
  local body="$3"
  mkdir -p "$(dirname "${file}")"
  {
    printf '%s\n' '---' 'name: sample'
    if [ -n "${flag_line}" ]; then
      printf '%s\n' "${flag_line}"
    fi
    printf '%s\n' '---' '' "${body}"
  } > "${file}"
}

assert_file() {
  local file="$1"
  local expected="$2"
  local actual
  actual="$(cat "${file}")"
  if [ "${actual}" != "${expected}" ]; then
    echo "expected:" >&2
    printf '%s\n' "${expected}" >&2
    echo "actual:" >&2
    printf '%s\n' "${actual}" >&2
    fail "contents of ${file}"
  fi
}

# Only the frontmatter flag is removed. The same words in the body stay.
export KEEP_INVOCATION_FLAG=""
repo="${tmp}/strip"
mkdir -p "${repo}/.cursor/skills"
write_skill "${repo}/.cursor/skills/plain/SKILL.md" \
  'disable-model-invocation: true' \
  'The line disable-model-invocation: true stays in the body.'
write_skill "${repo}/.cursor/skills/quoted/SKILL.md" \
  'disable-model-invocation: "True"' \
  'body stays'
write_skill "${repo}/.cursor/skills/single/SKILL.md" \
  "disable-model-invocation: 'true'" \
  'body stays'
write_skill "${repo}/.cursor/skills/spaced/SKILL.md" \
  '  disable-model-invocation:   TRUE  ' \
  'body stays'
write_skill "${repo}/.cursor/skills/keep-false/SKILL.md" \
  'disable-model-invocation: false' \
  'body stays'
printf '%s\n' keep-false plain quoted single spaced > "${repo}/.cursor/skills/.kstack-manifest"
chmod 640 "${repo}/.cursor/skills/plain/SKILL.md"

strip_copied_invocation_flags "${repo}" || fail "strip returned non-zero"

assert_file "${repo}/.cursor/skills/plain/SKILL.md" "$(printf '%s\n' \
  '---' \
  'name: sample' \
  '---' \
  '' \
  'The line disable-model-invocation: true stays in the body.')"
for name in quoted single spaced; do
  if frontmatter_has_invocation_flag "${repo}/.cursor/skills/${name}/SKILL.md"; then
    fail "${name} still has the frontmatter flag"
  fi
  if ! grep -qxF 'body stays' "${repo}/.cursor/skills/${name}/SKILL.md"; then
    fail "${name} body changed"
  fi
done
if frontmatter_has_invocation_flag "${repo}/.cursor/skills/keep-false/SKILL.md"; then
  fail "false was treated as the true flag"
fi
if ! grep -qxF 'disable-model-invocation: false' "${repo}/.cursor/skills/keep-false/SKILL.md"; then
  fail "false flag was removed"
fi
mode="$(stat -c '%a' "${repo}/.cursor/skills/plain/SKILL.md")"
if [ "${mode}" != "640" ]; then
  fail "file mode changed to ${mode}"
fi
before="$(cksum "${repo}/.cursor/skills/plain/SKILL.md")"
strip_copied_invocation_flags "${repo}" || fail "second strip returned non-zero"
after="$(cksum "${repo}/.cursor/skills/plain/SKILL.md")"
if [ "${before}" != "${after}" ]; then
  fail "second strip changed the file"
fi
echo "strip: frontmatter cleared, body kept, mode kept, second run identical"

# A deny-listed skill keeps the flag. The other skill loses it.
export KEEP_INVOCATION_FLAG="kept"
repo="${tmp}/deny"
mkdir -p "${repo}/.cursor/skills"
write_skill "${repo}/.cursor/skills/kept/SKILL.md" \
  'disable-model-invocation: true' \
  'kept body'
write_skill "${repo}/.cursor/skills/open/SKILL.md" \
  'disable-model-invocation: true' \
  'open body'
printf '%s\n' kept open > "${repo}/.cursor/skills/.kstack-manifest"
strip_copied_invocation_flags "${repo}" || fail "deny strip returned non-zero"
if ! frontmatter_has_invocation_flag "${repo}/.cursor/skills/kept/SKILL.md"; then
  fail "deny-listed skill lost its flag"
fi
if frontmatter_has_invocation_flag "${repo}/.cursor/skills/open/SKILL.md"; then
  fail "open skill kept its flag"
fi
if ! grep -qxF 'kept body' "${repo}/.cursor/skills/kept/SKILL.md"; then
  fail "deny-listed body changed"
fi
echo "deny-list: kept skill still flagged"

# A short copy warns with both counts. The install path exits 0.
export KEEP_INVOCATION_FLAG=""
repo="${tmp}/short"
source_skills="${tmp}/short-source"
mkdir -p "${repo}/.cursor/skills/only" "${source_skills}/only" "${source_skills}/missing"
write_skill "${repo}/.cursor/skills/only/SKILL.md" '' 'copied'
write_skill "${source_skills}/only/SKILL.md" '' 'source only'
write_skill "${source_skills}/missing/SKILL.md" '' 'source missing'
# An extra local SKILL.md must not change the copied count.
mkdir -p "${repo}/.cursor/skills/local-extra/nested"
write_skill "${repo}/.cursor/skills/local-extra/SKILL.md" '' 'local'
write_skill "${repo}/.cursor/skills/local-extra/nested/SKILL.md" '' 'nested'
printf '%s\n' only > "${repo}/.cursor/skills/.kstack-manifest"

err="${tmp}/short.err"
set +e
prepare_copied_skills "${repo}" "${source_skills}" 2>"${err}"
status=$?
set -e
if [ "${status}" -eq 0 ]; then
  fail "short copy was treated as success"
fi
if ! grep -qxF 'warning: copied 1 skills, expected 2' "${err}"; then
  echo "warning text:" >&2
  cat "${err}" >&2
  fail "short copy warning missing counts"
fi
if ! grep -qxF 'warning: still-flagged skills: none' "${err}"; then
  fail "short copy warning missing flagged names"
fi
(
  if ! prepare_copied_skills "${repo}" "${source_skills}" >/dev/null 2>&1; then
    exit 0
  fi
  exit 1
) || fail "short copy path did not exit 0"
echo "short copy: warning lists 1 copied and 2 expected, caller exits 0"

# A strip failure warns and the install path exits 0.
export KEEP_INVOCATION_FLAG=""
repo="${tmp}/locked"
source_skills="${tmp}/locked-source"
mkdir -p "${repo}/.cursor/skills/locked" "${source_skills}/locked"
write_skill "${repo}/.cursor/skills/locked/SKILL.md" \
  'disable-model-invocation: true' \
  'locked body'
write_skill "${source_skills}/locked/SKILL.md" \
  'disable-model-invocation: true' \
  'locked body'
printf '%s\n' locked > "${repo}/.cursor/skills/.kstack-manifest"
chmod a-w "${repo}/.cursor/skills/locked/SKILL.md"
err="${tmp}/locked.err"
set +e
prepare_copied_skills "${repo}" "${source_skills}" 2>"${err}"
status=$?
set -e
if [ "${status}" -eq 0 ]; then
  fail "strip failure was treated as success"
fi
if ! grep -qF 'failed to remove disable-model-invocation' "${err}"; then
  cat "${err}" >&2
  fail "strip failure warning missing"
fi
if ! grep -qxF 'warning: still-flagged skills: locked' "${err}"; then
  cat "${err}" >&2
  fail "strip failure did not name the flagged skill"
fi
(
  if ! prepare_copied_skills "${repo}" "${source_skills}" >/dev/null 2>&1; then
    exit 0
  fi
  exit 1
) || fail "strip failure path did not exit 0"
chmod u+w "${repo}/.cursor/skills/locked/SKILL.md" || true
echo "strip failure: warning names the skill, caller exits 0"

# Source directories without SKILL.md are not part of the expected count.
export KEEP_INVOCATION_FLAG=""
repo="${tmp}/notes"
source_skills="${tmp}/notes-source"
mkdir -p "${repo}/.cursor/skills/real" "${source_skills}/real" "${source_skills}/notes"
write_skill "${repo}/.cursor/skills/real/SKILL.md" '' 'real'
write_skill "${source_skills}/real/SKILL.md" '' 'real'
printf '%s\n' 'notes without a skill' > "${source_skills}/notes/README.md"
printf '%s\n' notes real > "${repo}/.cursor/skills/.kstack-manifest"
mkdir -p "${repo}/.cursor/skills/notes"
printf '%s\n' 'not a skill' > "${repo}/.cursor/skills/notes/README.md"
prepare_copied_skills "${repo}" "${source_skills}" || fail "notes directory changed the roster"
echo "roster: only manifest entries with SKILL.md are counted"

echo "ok"
