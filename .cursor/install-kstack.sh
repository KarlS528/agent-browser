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

# sync_skills replaces the checkout's K-stack skills from a local clone.
# When .cursor/skills is untracked, the whole directory is cleared first so
# skills removed upstream do not linger. When the repository tracks anything
# there, each skill directory from the source replaces the same name, and
# other tracked skills stay.
sync_skills() {
  local repo="$1"
  local source_skills="$2"
  local skills_dir="${repo}/.cursor/skills"
  local exclude_file="${repo}/.git/info/exclude"
  local incoming
  local name
  local -a copied_names=()

  mkdir -p "${skills_dir}"
  mkdir -p "${repo}/.git/info"

  if [ -n "$(git -C "${repo}" ls-files -- .cursor/skills)" ]; then
    shopt -s nullglob
    for incoming in "${source_skills}"/*; do
      if [ ! -d "${incoming}" ]; then
        continue
      fi
      name="$(basename "${incoming}")"
      rm -rf "${skills_dir}/${name}"
      cp -a "${incoming}" "${skills_dir}/"
      copied_names+=("${name}")
    done
    shopt -u nullglob

    if [ "${#copied_names[@]}" -gt 0 ]; then
      for name in "${copied_names[@]}"; do
        exclude_line "${exclude_file}" ".cursor/skills/${name}/"
      done
    fi
  else
    rm -rf "${skills_dir}"
    mkdir -p "${skills_dir}"
    # Copy every K-stack skill, including kstack-designproduction.
    cp -a "${source_skills}/." "${skills_dir}/"
    exclude_line "${exclude_file}" ".cursor/skills/"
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

  short_sha="$(git -C "${clone_dir}" rev-parse --short HEAD)"
  echo "K-stack ${short_sha} loaded"
  rm -rf "${clone_dir}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  load_kstack
fi
