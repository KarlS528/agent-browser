#!/usr/bin/env bash
# Copy K-stack skills into this checkout during a Cloud Agent Build.
#
# KSTACK_READ_TOKEN is sent only as an HTTP Authorization header. The clone
# URL has no credentials. The clone is deleted after the skills are copied
# and the commit is logged, so the token is not left in a git config on disk.
#
# A missing token, a failed clone, a failed skill sync, a failed flag strip,
# or a roster mismatch prints a warning and exits 0. The environment build
# should still succeed.

set -euo pipefail

# Space-separated skill names that keep disable-model-invocation.
# Add a name only when that skill merges, deploys, pushes, sends messages,
# or deletes. Empty means every copied skill may be model-invoked.
KEEP_INVOCATION_FLAG=""

read -r -d '' INVOCATION_FLAG_AWK << 'AWK' || true
function is_invocation_flag(raw,    t, q) {
  t = tolower(raw)
  sub(/\r$/, "", t)
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
  if (sub(/^disable-model-invocation:[[:space:]]*/, "", t) != 1) {
    return 0
  }
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
  q = substr(t, 1, 1)
  if ((q == "\"" || q == "'") && length(t) >= 2 && substr(t, length(t), 1) == q) {
    t = substr(t, 2, length(t) - 2)
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", t)
  }
  return (t == "true")
}
AWK

exclude_line() {
  local exclude_file="$1"
  local line="$2"

  if ! grep -qxF "${line}" "${exclude_file}" 2>/dev/null; then
    echo "${line}" >> "${exclude_file}"
  fi
}

# A skill name is one path segment. Reject blanks, dot names, and slashes so
# a manifest entry cannot escape .cursor/skills.
valid_skill_name() {
  local name="$1"
  case "${name}" in
    ""|.*|*/*) return 1 ;;
  esac
  return 0
}

skill_keeps_invocation_flag() {
  local name="$1"
  local kept
  local -a kept_names=()

  if [ -z "${KEEP_INVOCATION_FLAG}" ]; then
    return 1
  fi
  # Intentional word split: the deny-list is space-separated names.
  # shellcheck disable=SC2206
  kept_names=(${KEEP_INVOCATION_FLAG})
  for kept in "${kept_names[@]}"; do
    if [ "${kept}" = "${name}" ]; then
      return 0
    fi
  done
  return 1
}

# sync_skills updates K-stack skills without deleting unrelated local skills.
# .cursor/skills/.kstack-manifest lists the directory names installed last
# time. This run removes those names and every directory in the new source,
# copies the source skills, and writes the new manifest.
sync_skills() {
  local repo="$1"
  local source_skills="$2"
  local skills_dir="${repo}/.cursor/skills"
  local manifest="${skills_dir}/.kstack-manifest"
  local exclude_file="${repo}/.git/info/exclude"
  local incoming
  local name
  local -a old_names=()
  local -a new_names=()
  local -A remove_set=()

  mkdir -p "${skills_dir}"
  mkdir -p "${repo}/.git/info"

  if [ -f "${manifest}" ]; then
    while IFS= read -r name || [ -n "${name}" ]; do
      if valid_skill_name "${name}"; then
        old_names+=("${name}")
      fi
    done < "${manifest}"
  fi

  if [ -d "${source_skills}" ]; then
    shopt -s nullglob
    for incoming in "${source_skills}"/*; do
      if [ ! -d "${incoming}" ]; then
        continue
      fi
      name="$(basename "${incoming}")"
      if valid_skill_name "${name}"; then
        new_names+=("${name}")
      fi
    done
    shopt -u nullglob
  fi

  if [ "${#old_names[@]}" -gt 0 ]; then
    for name in "${old_names[@]}"; do
      remove_set["${name}"]=1
    done
  fi
  if [ "${#new_names[@]}" -gt 0 ]; then
    for name in "${new_names[@]}"; do
      remove_set["${name}"]=1
    done
  fi
  for name in "${!remove_set[@]}"; do
    rm -rf "${skills_dir:?}/${name}"
  done

  if [ "${#new_names[@]}" -gt 0 ]; then
    for name in "${new_names[@]}"; do
      cp -a "${source_skills}/${name}" "${skills_dir}/"
    done
    printf '%s\n' "${new_names[@]}" | LC_ALL=C sort > "${manifest}"
    for name in "${new_names[@]}"; do
      exclude_line "${exclude_file}" ".cursor/skills/${name}/"
    done
  else
    : > "${manifest}"
  fi
  exclude_line "${exclude_file}" ".cursor/skills/.kstack-manifest"
}

# Cloud agents omit skills that set disable-model-invocation, so those
# slash-only skills never join the session list. Drop that frontmatter
# line from each copied SKILL.md. The K-stack checkout is not edited.
strip_invocation_flag() {
  local file="$1"
  local tmp

  tmp="$(mktemp)" || return 1
  if ! awk "${INVOCATION_FLAG_AWK}"'
    {
      line = $0
      sub(/\r$/, "", line)
      if (NR == 1 && line == "---") { in_fm = 1; print; next }
      if (in_fm && line == "---") { in_fm = 0; print; next }
      if (in_fm && is_invocation_flag(line)) next
      print
    }
  ' "${file}" > "${tmp}"; then
    rm -f "${tmp}"
    return 1
  fi
  # Redirect onto the existing file so the mode stays unchanged.
  if ! cat "${tmp}" > "${file}"; then
    rm -f "${tmp}"
    return 1
  fi
  rm -f "${tmp}"
}

frontmatter_has_invocation_flag() {
  local file="$1"

  awk "${INVOCATION_FLAG_AWK}"'
    {
      line = $0
      sub(/\r$/, "", line)
      if (NR == 1 && line == "---") { in_fm = 1; next }
      if (in_fm && line == "---") { in_fm = 0; next }
      if (in_fm && is_invocation_flag(line)) found = 1
    }
    END { exit (found ? 0 : 1) }
  ' "${file}"
}

strip_copied_invocation_flags() {
  local repo="$1"
  local skills_dir="${repo}/.cursor/skills"
  local manifest="${skills_dir}/.kstack-manifest"
  local name
  local file

  if [ ! -f "${manifest}" ]; then
    echo "warning: missing ${manifest}" >&2
    return 1
  fi

  while IFS= read -r name || [ -n "${name}" ]; do
    if ! valid_skill_name "${name}"; then
      continue
    fi
    if skill_keeps_invocation_flag "${name}"; then
      continue
    fi
    file="${skills_dir}/${name}/SKILL.md"
    if [ -f "${file}" ]; then
      strip_invocation_flag "${file}" || return 1
    fi
  done < "${manifest}"
}

# Count manifest entries that have <name>/SKILL.md. Other SKILL.md files
# under .cursor/skills are local and do not count.
count_manifest_skills() {
  local skills_dir="$1"
  local manifest="${skills_dir}/.kstack-manifest"
  local name
  local file
  local count=0

  if [ ! -f "${manifest}" ]; then
    printf '%s\n' 0
    return 0
  fi

  while IFS= read -r name || [ -n "${name}" ]; do
    if ! valid_skill_name "${name}"; then
      continue
    fi
    file="${skills_dir}/${name}/SKILL.md"
    if [ -f "${file}" ]; then
      count=$((count + 1))
    fi
  done < "${manifest}"
  printf '%s\n' "${count}"
}

# Count source skill directories that contain SKILL.md.
count_source_skills() {
  local source_skills="$1"
  local incoming
  local name
  local count=0

  if [ ! -d "${source_skills}" ]; then
    printf '%s\n' 0
    return 0
  fi

  shopt -s nullglob
  for incoming in "${source_skills}"/*; do
    if [ ! -d "${incoming}" ]; then
      continue
    fi
    name="$(basename "${incoming}")"
    if ! valid_skill_name "${name}"; then
      continue
    fi
    if [ -f "${incoming}/SKILL.md" ]; then
      count=$((count + 1))
    fi
  done
  shopt -u nullglob
  printf '%s\n' "${count}"
}

warn_roster() {
  local copied="$1"
  local expected="$2"
  local strip_failed="$3"
  shift 3

  echo "warning: K-stack skill roster check failed" >&2
  if [ "${strip_failed}" -eq 1 ]; then
    echo "warning: failed to remove disable-model-invocation from copied skills" >&2
  fi
  echo "warning: copied ${copied} skills, expected ${expected}" >&2
  if [ "$#" -eq 0 ]; then
    echo "warning: still-flagged skills: none" >&2
  else
    echo "warning: still-flagged skills: $*" >&2
  fi
}

# Strip flags, then compare the copied roster with the source roster.
# Return 1 after a stderr warning when the strip fails, the counts differ,
# or a skill outside the deny-list still has the flag. Return 0 when the
# copy matches. Callers warn and exit 0 on return 1.
prepare_copied_skills() {
  local repo="$1"
  local source_skills="$2"
  local skills_dir="${repo}/.cursor/skills"
  local manifest="${skills_dir}/.kstack-manifest"
  local strip_failed=0
  local copied
  local expected
  local name
  local file
  local -a flagged=()

  if ! strip_copied_invocation_flags "${repo}"; then
    strip_failed=1
  fi

  copied="$(count_manifest_skills "${skills_dir}")"
  expected="$(count_source_skills "${source_skills}")"

  if [ -f "${manifest}" ]; then
    while IFS= read -r name || [ -n "${name}" ]; do
      if ! valid_skill_name "${name}"; then
        continue
      fi
      if skill_keeps_invocation_flag "${name}"; then
        continue
      fi
      file="${skills_dir}/${name}/SKILL.md"
      if [ -f "${file}" ] && frontmatter_has_invocation_flag "${file}"; then
        flagged+=("${name}")
      fi
    done < "${manifest}"
  fi

  if [ "${strip_failed}" -ne 0 ] || [ "${copied}" != "${expected}" ] || [ "${#flagged[@]}" -gt 0 ]; then
    warn_roster "${copied}" "${expected}" "${strip_failed}" "${flagged[@]}"
    return 1
  fi
}

load_kstack() {
  local repo
  local clone_dir
  local short_sha
  local sync_status

  if [ -z "${KSTACK_READ_TOKEN:-}" ]; then
    echo "warning: KSTACK_READ_TOKEN is unset; skipping K-stack skill load"
    exit 0
  fi

  # A rejected token should fail the clone instead of waiting for a prompt.
  export GIT_TERMINAL_PROMPT=0

  repo="$(git rev-parse --show-toplevel)"
  clone_dir="${HOME}/.kstack"
  rm -rf "${clone_dir}"

  # credential.helper is empty so this token is neither read from nor
  # written to a credential store. The header exists only for this command.
  if ! git \
    -c credential.helper= \
    -c "http.extraheader=Authorization: Basic $(printf 'x-access-token:%s' "$KSTACK_READ_TOKEN" | base64 -w0)" \
    clone -q --depth 1 --branch main "https://github.com/KarlS528/K-stack.git" "${clone_dir}"
  then
    echo "warning: K-stack clone failed; skipping K-stack skill load"
    rm -rf "${clone_dir}"
    exit 0
  fi

  # Run the copy in a subshell so a partial failure returns here instead
  # of exiting the build. set -e stays in force inside the subshell.
  set +e
  (
    set -euo pipefail
    sync_skills "${repo}" "${clone_dir}/skills"
  )
  sync_status=$?
  set -euo pipefail
  if [ "${sync_status}" -ne 0 ]; then
    echo "warning: K-stack skill sync failed; skipping K-stack skill load"
    rm -rf "${clone_dir}"
    exit 0
  fi

  if ! prepare_copied_skills "${repo}" "${clone_dir}/skills"; then
    rm -rf "${clone_dir}"
    exit 0
  fi

  short_sha="$(git -C "${clone_dir}" rev-parse --short HEAD)"
  echo "K-stack ${short_sha} loaded"
  rm -rf "${clone_dir}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  load_kstack
fi
