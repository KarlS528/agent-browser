#!/usr/bin/env bash
# Copy K-stack skills into this checkout during a Cloud Agent Build.
#
# KSTACK_READ_TOKEN is sent only as an HTTP Authorization header. The clone
# URL has no credentials. The clone is deleted after the skills are copied
# and the commit is logged, so the token is not left in a git config on disk.
#
# A missing token, a failed clone, or a failed skill sync prints a warning
# and exits 0. The environment build should still succeed.

set -euo pipefail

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

  short_sha="$(git -C "${clone_dir}" rev-parse --short HEAD)"
  echo "K-stack ${short_sha} loaded"
  rm -rf "${clone_dir}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  load_kstack
fi
