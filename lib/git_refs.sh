#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/shared.sh
source "${DIR}/shared.sh"

# Run the step's command with the refs its own diffs compare, as
# MERGIFY_GIT_REFS_BASE, MERGIFY_GIT_REFS_HEAD and MERGIFY_GIT_REFS_SOURCE in
# its environment.
#
# On a merge queue batch built on other batches, the base is the base branch
# commit below all of them, so a diff from it holds every pull request the
# batch can merge when it passes, theirs included. scopes-git-refs keeps the top of those batches in
# meta-data instead, for scope detection, and meta-data is shared by the
# whole build: the CLI writing this base there would hand it to every scope
# recipe that reads the key after this step. So the refs go to this step's
# command alone, and the meta-data is left as it was.
run_git_refs() {
  local step_command="${BUILDKITE_COMMAND:-}"
  if [[ -z "${step_command//[[:space:]]/}" ]]; then
    log_error "'git-refs' runs the step's command with the git refs in its environment, and this step has no command."
    log_detail "Add a 'command' to the step. For refs in meta-data, read by a later step, use 'scopes-git-refs'."
    exit 1
  fi

  # Before 2026.11.20, git-refs gave such a batch the top of the batches it is
  # built on, and a diff from it misses their pull requests. That release also
  # added --for-scopes.
  if ! git_refs_has_for_scopes; then
    log_error "'git-refs' needs mergify-cli 2026.11.20 or later: an older one gives a merge queue batch built on other batches a base that misses their pull requests."
    log_detail "Remove 'mergify_cli_version' to install the plugin's default, or set it to 2026.11.20 or later."
    exit 1
  fi

  log_info "Detecting git refs..."

  # A buildkite-agent of the CLI's own, which drops the meta-data it writes on
  # a Buildkite build and hands any other call to the agent.
  local work_dir
  make_work_dir work_dir
  local agent
  agent="$(command -v buildkite-agent || true)"
  {
    cat <<'AGENT'
#!/bin/bash
case "$1 $2 $3" in
  "meta-data set mergify-ci.base" | "meta-data set mergify-ci.head" | "meta-data set mergify-ci.source")
    exit 0
    ;;
esac
AGENT
    if [[ -n "$agent" ]]; then
      printf 'exec %q "$@"\n' "$agent"
    else
      printf 'echo "buildkite-agent: command not found" >&2\nexit 127\n'
    fi
  } > "${work_dir}/buildkite-agent"
  chmod +x "${work_dir}/buildkite-agent"

  local refs
  refs="$(PATH="${work_dir}:${PATH}" mergify ci git-refs --format json)"

  export MERGIFY_GIT_REFS_BASE MERGIFY_GIT_REFS_HEAD MERGIFY_GIT_REFS_SOURCE
  MERGIFY_GIT_REFS_BASE="$(jq -r '.base // ""' <<<"$refs")"
  MERGIFY_GIT_REFS_HEAD="$(jq -r '.head // ""' <<<"$refs")"
  MERGIFY_GIT_REFS_SOURCE="$(jq -r '.source // ""' <<<"$refs")"
  printf 'MERGIFY_GIT_REFS_BASE=%s\nMERGIFY_GIT_REFS_HEAD=%s\nMERGIFY_GIT_REFS_SOURCE=%s\n' \
    "$MERGIFY_GIT_REFS_BASE" "$MERGIFY_GIT_REFS_HEAD" "$MERGIFY_GIT_REFS_SOURCE"

  # The shell the agent runs a step's command with when no hook replaces it:
  # `-e` fails a multi-line command on its first failing line.
  local -a step_shell
  read -r -a step_shell <<<"${BUILDKITE_SHELL:-/bin/bash -e -c}"
  "${step_shell[@]}" "$step_command"
}
