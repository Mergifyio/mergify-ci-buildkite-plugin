#!/usr/bin/env bats

# The real mergify-cli, as the plugin installs it by default, on a merge queue
# batch built on another batch: what the stubs elsewhere stand for, checked
# against the CLI itself. It downloads the CLI, so it needs the network.
#
# The CLI's Linux binary needs glibc: CI's bash 3.2 job, on Alpine, sets
# SKIP_REAL_CLI, and the bash 5 job runs it.

setup_file() {
  if [[ -n "${SKIP_REAL_CLI:-}" ]]; then
    skip "SKIP_REAL_CLI is set"
  fi
  local plugin_dir="${BATS_TEST_DIRNAME}/.."
  export MERGIFY_INSTALL_DIR="${BATS_FILE_TMPDIR}/bin"
  unset BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION BUILDKITE_PLUGIN_MERGIFY_CI_TOKEN
  bash "${plugin_dir}/hooks/environment" >&3 2>&1
  export PATH="${MERGIFY_INSTALL_DIR}:${PATH}"
}

setup() {
  if [[ -n "${SKIP_REAL_CLI:-}" ]]; then
    skip "SKIP_REAL_CLI is set"
  fi
  load helpers/stub
  stub_buildkite_agent
  PLUGIN_DIR="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"

  # The job runs in GitHub Actions in CI: the CLI must see a Buildkite build
  # only.
  unset GITHUB_ACTIONS GITHUB_OUTPUT GITHUB_EVENT_NAME GITHUB_EVENT_PATH
  unset BUILDKITE_SHELL
  export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
  export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

  # main at QUEUE_BASE, batch 1 on it with a.txt, batch 2 on batch 1 with
  # b.txt, and the merge queue's note for batch 2's branch on its head.
  local origin="${BATS_TEST_TMPDIR}/origin.git"
  WORK="${BATS_TEST_TMPDIR}/work"
  git init -q --bare "$origin"
  git init -q -b main "$WORK"
  cd "$WORK"
  git remote add origin "$origin"
  git commit -q --allow-empty -m "main"
  QUEUE_BASE="$(git rev-parse HEAD)"
  printf 'a\n' > a.txt
  git add a.txt
  git commit -q -m "batch 1"
  BATCH_1="$(git rev-parse HEAD)"
  printf 'b\n' > b.txt
  git add b.txt
  git commit -q -m "batch 2"
  BATCH_2="$(git rev-parse HEAD)"

  local branch="mergify/merge-queue/0123456789"
  git notes --ref "mergify/${branch}" add -m "$(
    printf '{"checking_base_sha": "%s", "queue_base_sha": "%s"}' "$BATCH_1" "$QUEUE_BASE"
  )" "$BATCH_2"
  git push -q origin "${BATCH_2}:refs/heads/${branch}" "refs/notes/mergify/${branch}"

  export BUILDKITE=true
  export BUILDKITE_BRANCH="$branch"
  export BUILDKITE_COMMIT="$BATCH_2"
  export BUILDKITE_PULL_REQUEST=false
}

@test "queue base: git-refs hands the step's command the queue base, scopes-git-refs keeps the batch's own" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_ACTION=scopes-git-refs
  run bash "${PLUGIN_DIR}/hooks/command"
  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/metadata/mergify-ci.base")" = "$BATCH_1" ]

  export BUILDKITE_PLUGIN_MERGIFY_CI_ACTION=git-refs
  export BUILDKITE_COMMAND='
    printf "%s %s %s\n" "$MERGIFY_GIT_REFS_BASE" "$MERGIFY_GIT_REFS_HEAD" "$MERGIFY_GIT_REFS_SOURCE" > "${BATS_TEST_TMPDIR}/refs"
    git diff --name-only "$MERGIFY_GIT_REFS_BASE" "$MERGIFY_GIT_REFS_HEAD" > "${BATS_TEST_TMPDIR}/diff"
  '
  run bash "${PLUGIN_DIR}/hooks/command"
  [ "$status" -eq 0 ]

  [ "$(cat "${BATS_TEST_TMPDIR}/refs")" = "${QUEUE_BASE} ${BATCH_2} merge_queue" ]
  # The step's diff holds batch 1's pull requests too.
  [ "$(cat "${BATS_TEST_TMPDIR}/diff")" = $'a.txt\nb.txt' ]
  # The scope recipes still read the batch's own base.
  [ "$(cat "${BATS_TEST_TMPDIR}/metadata/mergify-ci.base")" = "$BATCH_1" ]
  [ "$(cat "${BATS_TEST_TMPDIR}/metadata/mergify-ci.head")" = "$BATCH_2" ]
}

@test "queue base: git-refs writes no meta-data" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_ACTION=git-refs
  export BUILDKITE_COMMAND='printf "%s\n" "$MERGIFY_GIT_REFS_BASE" > "${BATS_TEST_TMPDIR}/refs"'

  run bash "${PLUGIN_DIR}/hooks/command"

  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/refs")" = "$QUEUE_BASE" ]
  [ -z "$(ls "${BATS_TEST_TMPDIR}/metadata")" ]
}
