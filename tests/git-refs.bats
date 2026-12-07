#!/usr/bin/env bats

setup() {
  load helpers/stub
  stub_buildkite_agent
  export BUILDKITE="true"
  export BUILDKITE_PULL_REQUEST="42"
  export BUILDKITE_PLUGIN_MERGIFY_CI_ACTION="git-refs"
  unset BUILDKITE_SHELL
  export TMPDIR="${BATS_TEST_TMPDIR}/tmp"
  mkdir -p "$TMPDIR"
}

@test "git-refs: runs the step's command with the queue base, meta-data untouched" {
  # A merge queue batch built on other batches: queue0base is the base branch
  # commit below all of them, abc123 the top of them.
  stub_mergify_git_refs "queue0base" "def456" "abc123"
  export BUILDKITE_COMMAND='printf "%s %s %s\n" "$MERGIFY_GIT_REFS_BASE" "$MERGIFY_GIT_REFS_HEAD" "$MERGIFY_GIT_REFS_SOURCE" > "${BATS_TEST_TMPDIR}/refs"'

  run bash hooks/command

  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/refs")" = "queue0base def456 merge_queue" ]
  [ "$(cat "${BATS_TEST_TMPDIR}/mergify.log")" = "git-refs --format json" ]
  # The CLI writes the refs to meta-data, the build's and not the step's: a
  # scopes-git-refs step's base there stays the one scope recipes read.
  [ -z "$(ls "${BATS_TEST_TMPDIR}/metadata")" ]
  # Its directory goes with the step.
  [ -z "$(ls "$TMPDIR")" ]
}

@test "git-refs: keeps the base a scopes-git-refs step put in meta-data" {
  stub_mergify_git_refs "queue0base" "def456" "abc123"
  export BUILDKITE_PLUGIN_MERGIFY_CI_ACTION="scopes-git-refs"
  bash hooks/command
  export BUILDKITE_PLUGIN_MERGIFY_CI_ACTION="git-refs"
  export BUILDKITE_COMMAND='printf "%s\n" "$MERGIFY_GIT_REFS_BASE" > "${BATS_TEST_TMPDIR}/refs"'

  run bash hooks/command

  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/refs")" = "queue0base" ]
  [ "$(cat "${BATS_TEST_TMPDIR}/metadata/mergify-ci.base")" = "abc123" ]
}

@test "git-refs: the step's command still reaches the agent" {
  stub_mergify_git_refs "queue0base" "def456" "abc123"
  export BUILDKITE_COMMAND='buildkite-agent meta-data set "mergify-ci.base" "$MERGIFY_GIT_REFS_BASE"'

  run bash hooks/command

  [ "$status" -eq 0 ]
  [ "$(cat "${BATS_TEST_TMPDIR}/metadata/mergify-ci.base")" = "queue0base" ]
}

@test "git-refs: fails the step on its command's first failing line" {
  stub_mergify_git_refs "queue0base" "def456" "abc123"
  export BUILDKITE_COMMAND=$'exit 3\ntouch "${BATS_TEST_TMPDIR}/ran"'

  run bash hooks/command

  [ "$status" -eq 3 ]
  [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
}

@test "git-refs: runs the command with BUILDKITE_SHELL" {
  stub_mergify_git_refs "queue0base" "def456" "abc123"
  export BUILDKITE_SHELL="/bin/sh -c"
  export BUILDKITE_COMMAND=$'false\ntouch "${BATS_TEST_TMPDIR}/ran"'

  run bash hooks/command

  [ "$status" -eq 0 ]
  [ -e "${BATS_TEST_TMPDIR}/ran" ]
}

@test "git-refs: refuses a mergify-cli before 2026.11.20" {
  # Such a CLI gives a batch built on other batches the top of them.
  stub_mergify_git_refs "abc123" "def456"
  export BUILDKITE_COMMAND='touch "${BATS_TEST_TMPDIR}/ran"'

  run bash hooks/command

  [ "$status" -eq 1 ]
  [[ "$output" == *"'git-refs' needs mergify-cli 2026.11.20 or later"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
  [ ! -e "${BATS_TEST_TMPDIR}/mergify.log" ]
}

@test "git-refs: fails a step without a command" {
  stub_mergify_git_refs "queue0base" "def456" "abc123"
  export BUILDKITE_COMMAND=$' \n'

  run bash hooks/command

  [ "$status" -eq 1 ]
  [[ "$output" == *"this step has no command"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/mergify.log" ]
}

@test "git-refs: fails the step when the CLI fails, without running its command" {
  _stub_mergify "" "$(cat <<'HANDLERS'
  git-refs)
    echo "cannot read the merge queue note" >&2
    exit 1
    ;;
HANDLERS
)"
  # The help is the stub's, which has --for-scopes with this set.
  export MERGIFY_CLI_FOR_SCOPES=true
  export BUILDKITE_COMMAND='touch "${BATS_TEST_TMPDIR}/ran"'

  run bash hooks/command

  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot read the merge queue note"* ]]
  [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
}
