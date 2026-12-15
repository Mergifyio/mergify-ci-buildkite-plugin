#!/usr/bin/env bats

setup() {
  load helpers/stub
  # Install into a throwaway dir so the hook never touches the real ~/.local/bin.
  export MERGIFY_INSTALL_DIR="${BATS_TEST_TMPDIR}/bin"
  # Stub curl so the hook downloads a fake install.sh instead of hitting GitHub.
  stub_curl_install
}

@test "environment: installs the pinned default with its release's install.sh when version is unset" {
  run bash hooks/environment

  [ "$status" -eq 0 ]
  # Read the default straight from the hook so this stays green when Renovate
  # bumps DEFAULT_MERGIFY_CLI_VERSION.
  default="$(grep -oE 'DEFAULT_MERGIFY_CLI_VERSION="[^"]+"' hooks/environment | cut -d'"' -f2)"
  grep -q -- " https://github.com/Mergifyio/mergify-cli/releases/download/${default}/install.sh$" "${BATS_TEST_TMPDIR}/curl.log"
  [[ "$output" == *"installed MERGIFY_VERSION=${default}"* ]]
}

@test "environment: installs latest with the install.sh of the release it resolves to" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="latest"
  export CURL_STUB_LATEST="2027.1.1"

  run bash hooks/environment

  [ "$status" -eq 0 ]
  grep -q -- " https://github.com/Mergifyio/mergify-cli/releases/latest/download/install.sh$" "${BATS_TEST_TMPDIR}/curl.log"
  grep -q -- " https://github.com/Mergifyio/mergify-cli/releases/download/2027.1.1/install.sh$" "${BATS_TEST_TMPDIR}/curl.log"
  [ "$(grep -c raw.githubusercontent.com "${BATS_TEST_TMPDIR}/curl.log")" -eq 0 ]
  # Pinned to the resolved release, so install.sh does not look latest up again.
  [[ "$output" == *"installed MERGIFY_VERSION=2027.1.1"* ]]
}

@test "environment: fails when latest does not resolve to a release" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="latest"
  export CURL_STUB_LATEST="not/a-tag"

  run bash hooks/environment

  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not resolve the latest mergify-cli release from https://github.com/Mergifyio/mergify-cli/releases/latest/download/install.sh"* ]]
  [ ! -e "${MERGIFY_INSTALL_DIR}/mergify" ]
}

@test "environment: installs a pinned release with that release's install.sh" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="2026.6.15.1"

  run bash hooks/environment

  [ "$status" -eq 0 ]
  grep -q -- " https://github.com/Mergifyio/mergify-cli/releases/download/2026.6.15.1/install.sh$" "${BATS_TEST_TMPDIR}/curl.log"
  [ "$(grep -c raw.githubusercontent.com "${BATS_TEST_TMPDIR}/curl.log")" -eq 0 ]
  [[ "$output" == *"installed MERGIFY_VERSION=2026.6.15.1"* ]]
}

@test "environment: installs a release without an install.sh asset with the script at its tag" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="2026.6.15.1"
  export CURL_STUB_FAIL_URL="https://github.com/*"

  run bash hooks/environment

  [ "$status" -eq 0 ]
  grep -q -- " https://raw.githubusercontent.com/Mergifyio/mergify-cli/refs/tags/2026.6.15.1/install.sh$" "${BATS_TEST_TMPDIR}/curl.log"
  [[ "$output" == *"mergify-cli 2026.6.15.1 has no install.sh among its release assets"* ]]
  [[ "$output" == *"installed MERGIFY_VERSION=2026.6.15.1"* ]]
}

@test "environment: installs latest with the script at its tag when the newest release has no install.sh asset" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="latest"
  export CURL_STUB_FAIL_URL="https://github.com/*"
  export CURL_STUB_LATEST="2026.12.14"

  run bash hooks/environment

  [ "$status" -eq 0 ]
  grep -q -- " https://raw.githubusercontent.com/Mergifyio/mergify-cli/refs/tags/2026.12.14/install.sh$" "${BATS_TEST_TMPDIR}/curl.log"
  [[ "$output" == *"installed MERGIFY_VERSION=2026.12.14"* ]]
}

@test "environment: fails naming both URLs when neither serves install.sh" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="2026.99.1"
  export CURL_STUB_FAIL_URL="*"

  run bash hooks/environment

  [ "$status" -ne 0 ]
  [[ "$output" == *"Neither https://github.com/Mergifyio/mergify-cli/releases/download/2026.99.1/install.sh nor https://raw.githubusercontent.com/Mergifyio/mergify-cli/refs/tags/2026.99.1/install.sh exists"* ]]
  [ ! -e "${MERGIFY_INSTALL_DIR}/mergify" ]
}

@test "environment: does not fall back to the tag when the release download fails otherwise" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="2026.6.15.1"
  export CURL_STUB_FAIL_URL="*"
  export CURL_STUB_FAIL_STATUS="502"

  run bash hooks/environment

  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not download https://github.com/Mergifyio/mergify-cli/releases/download/2026.6.15.1/install.sh (HTTP 502)"* ]]
  [ "$(grep -c raw.githubusercontent.com "${BATS_TEST_TMPDIR}/curl.log")" -eq 0 ]
  [ ! -e "${MERGIFY_INSTALL_DIR}/mergify" ]
}

@test "environment: does not run an install.sh curl failed to download, whatever status it got" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION="2026.6.15.1"
  export CURL_STUB_EXIT="18"

  run bash hooks/environment

  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not download https://github.com/Mergifyio/mergify-cli/releases/download/2026.6.15.1/install.sh (curl exit 18)"* ]]
  [[ "$output" != *"installed MERGIFY_VERSION"* ]]
}

@test "environment: fails when the binary is not installed" {
  # curl that downloads an installer doing nothing — no mergify binary appears.
  cat > "${BATS_TEST_TMPDIR}/stubs/curl" <<'STUB'
#!/bin/bash
while (($# > 1)); do
  if [[ "$1" == -o ]]; then
    printf ':\n' > "$2"
  fi
  shift
done
printf '200'
STUB
  chmod +x "${BATS_TEST_TMPDIR}/stubs/curl"

  # Minimal PATH so a real mergify on the dev machine can't mask the failure.
  PATH="${BATS_TEST_TMPDIR}/stubs:/usr/bin:/bin" run bash hooks/environment

  [ "$status" -ne 0 ]
  [[ "$output" == *"mergify-cli installation failed"* ]]
}

@test "environment: warns that a token from plugin config is stored with the pipeline" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_TOKEN="mock-token"

  run bash hooks/environment

  [ "$status" -eq 0 ]
  [[ "$output" == *"Plugin config 'token' is set"* ]]
}

@test "environment: stays quiet when the token comes from the environment" {
  export MERGIFY_TOKEN="env-token"

  run bash hooks/environment

  [ "$status" -eq 0 ]
  [[ "$output" != *"Plugin config 'token'"* ]]
}

@test "environment: warns on an action that never resolves a token" {
  # scopes-git-refs uses no token, and a non-PR build skips the upload path
  # entirely, so resolve_token is never reached. The value is in the stored
  # pipeline all the same, so the warning belongs in this per-job hook.
  export BUILDKITE_PLUGIN_MERGIFY_CI_ACTION="scopes-git-refs"
  export BUILDKITE_PULL_REQUEST="false"
  export BUILDKITE_PLUGIN_MERGIFY_CI_TOKEN="mock-token"

  run bash hooks/environment

  [ "$status" -eq 0 ]
  [[ "$output" == *"Plugin config 'token' is set"* ]]
}

@test "environment: never fails the job over a token, which would skip checkout and the command" {
  # A failed environment hook makes the agent skip the checkout and command
  # phases, so rejecting a token here would take down the user's test suite
  # over how its token was delivered. Rejection happens where the token is
  # actually used instead.
  export BUILDKITE_PLUGIN_MERGIFY_CI_TOKEN='$MERGIFY_TOKEN'

  run bash hooks/environment

  [ "$status" -eq 0 ]
}

@test "environment: rejects a mergify_cli_version that is an unexpanded variable" {
  export BUILDKITE_PLUGIN_MERGIFY_CI_MERGIFY_CLI_VERSION='$CLI_VERSION'

  run bash hooks/environment

  [ "$status" -ne 0 ]
  [[ "$output" == *"Plugin config 'mergify_cli_version' is an unexpanded variable reference"* ]]
  [ ! -f "${BATS_TEST_TMPDIR}/curl.log" ]
}
