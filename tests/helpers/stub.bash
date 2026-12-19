#!/bin/bash

_STUB_HELPERS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# PLUGIN_BASH runs the hooks under test, which every test starts with
# `bash hooks/...`, on another bash than bats itself. CI points it at bash 3.2,
# the macOS system bash, while bats stays on bash 5: before bash 4.1 errexit
# ignores a failing `[[ ]]`, so on 3.2 every `[[ ]]` assertion but a test's
# last would pass whatever the output.
if [[ -n "${PLUGIN_BASH:-}" ]]; then
  mkdir -p "${BATS_TEST_TMPDIR}/stubs"
  ln -sf "$PLUGIN_BASH" "${BATS_TEST_TMPDIR}/stubs/bash"
  export PATH="${BATS_TEST_TMPDIR}/stubs:${PATH}"
fi

# Create a stub command that records its invocations and returns a canned response.
# Usage: stub_command <name> <exit_code> [stdout_output]
stub_command() {
  local name="$1"
  local exit_code="$2"
  local output="${3:-}"
  local stub_dir="${BATS_TEST_TMPDIR}/stubs"
  local stub_log="${BATS_TEST_TMPDIR}/${name}.log"

  mkdir -p "$stub_dir"
  cat > "${stub_dir}/${name}" <<STUB
#!/bin/bash
echo "\$@" >> "${stub_log}"
if [[ -n "${output}" ]]; then
  echo "${output}"
fi
exit ${exit_code}
STUB
  chmod +x "${stub_dir}/${name}"
  export PATH="${stub_dir}:${PATH}"
}

# Stub `curl` for the environment hook. Records argv to curl.log and answers as
# `curl -L -o FILE -w '%{http_code}' URL` does: it writes a fake install.sh to
# FILE and prints 200. The script installs a `mergify` stub into
# MERGIFY_INSTALL_DIR and echoes the MERGIFY_VERSION the hook exported, so tests
# can assert both the install.sh URL and the version.
# Without -L, a release asset's URL answers as GitHub does, 302 and no script.
# A URL matching the glob in CURL_STUB_FAIL_URL answers CURL_STUB_FAIL_STATUS
# (404 by default) instead. CURL_STUB_EXIT makes curl exit with that code after
# printing 200, as it does on a cut-off body. releases/latest/download/ prints,
# as `-w '%{redirect_url}'` does, the download URL of the release
# CURL_STUB_LATEST names, or nothing with -L, which leaves no redirect to report.
stub_curl_install() {
  local stub_dir="${BATS_TEST_TMPDIR}/stubs"
  mkdir -p "$stub_dir"
  # Fully-quoted heredoc: nothing expands at stub-creation time. The inner
  # 'SCRIPT' heredoc keeps ${MERGIFY_*} literal in the written installer so
  # they expand only in the `sh` that runs it.
  cat > "${stub_dir}/curl" <<'STUB'
#!/bin/bash
echo "$@" >> "${BATS_TEST_TMPDIR}/curl.log"
url="${!#}"
out=/dev/null
follow_redirects=false
while (($# > 1)); do
  case "$1" in
    -o) out="$2" ;;
    -L) follow_redirects=true ;;
  esac
  shift
done
latest="https://github.com/Mergifyio/mergify-cli/releases/latest/download/"
if [[ "$url" == "$latest"* ]]; then
  if [[ "$follow_redirects" == false ]]; then
    printf 'https://github.com/Mergifyio/mergify-cli/releases/download/%s/%s' \
      "${CURL_STUB_LATEST:-2026.12.14}" "${url#"$latest"}"
  fi
  exit 0
fi
# shellcheck disable=SC2053 # the right side is a glob on purpose
if [[ -n "${CURL_STUB_FAIL_URL:-}" && "$url" == $CURL_STUB_FAIL_URL ]]; then
  printf 'Not Found' > "$out"
  printf '%s' "${CURL_STUB_FAIL_STATUS:-404}"
  exit 0
fi
if [[ "$url" == https://github.com/* && "$follow_redirects" == false ]]; then
  : > "$out"
  printf '302'
  exit 0
fi
cat > "$out" <<'SCRIPT'
#!/bin/sh
mkdir -p "${MERGIFY_INSTALL_DIR}"
printf '#!/bin/bash\necho "mergify-cli 0.0.0-stub"\n' > "${MERGIFY_INSTALL_DIR}/mergify"
chmod +x "${MERGIFY_INSTALL_DIR}/mergify"
echo "installed MERGIFY_VERSION=${MERGIFY_VERSION}"
SCRIPT
printf '200'
exit "${CURL_STUB_EXIT:-0}"
STUB
  chmod +x "${stub_dir}/curl"
  export PATH="${stub_dir}:${PATH}"
}

# Create a buildkite-agent stub that handles meta-data set/get.
# Meta-data is stored in files under BATS_TEST_TMPDIR/metadata/.
stub_buildkite_agent() {
  local stub_dir="${BATS_TEST_TMPDIR}/stubs"
  local metadata_dir="${BATS_TEST_TMPDIR}/metadata"
  local log="${BATS_TEST_TMPDIR}/buildkite-agent.log"

  mkdir -p "$stub_dir" "$metadata_dir"
  {
    printf '#!/bin/bash\n'
    printf 'METADATA_DIR=%q\nLOG=%q\n' "$metadata_dir" "$log"
    cat <<'STUB'
echo "$@" >> "$LOG"
if [[ "$1" == "meta-data" && "$2" == "set" ]]; then
  echo "$4" > "${METADATA_DIR}/$3"
elif [[ "$1" == "meta-data" && "$2" == "get" ]]; then
  # Like the agent: a missing key fails, unless --default says what to print.
  if [[ "$3" == "--default" ]]; then
    cat "${METADATA_DIR}/$5" 2>/dev/null || printf '%s' "$4"
  else
    cat "${METADATA_DIR}/$3" 2>/dev/null
  fi
elif [[ "$1" == "annotate" ]]; then
  echo "$2" > "${METADATA_DIR}/annotation"
fi
STUB
  } > "${stub_dir}/buildkite-agent"
  chmod +x "${stub_dir}/buildkite-agent"
  export PATH="${stub_dir}:${PATH}"
}

# Writes a `mergify` stub. Every `ci <subcommand>` call must satisfy the argv
# contract in mergify-cli.bash, or the stub exits 2 the way clap does: matching
# on the subcommand alone is how a deprecated `scopes-send --file` went
# unnoticed. An accepted call is logged to mergify.log as "<subcommand> <args>"
# and then handed to <handlers>, `case "$subcommand"` arms that read the parsed
# options from `$parsed` and must exit. <vars> is sourced first, so handlers
# can take scenario values without escaping them into the script.
_stub_mergify() {
  local vars="$1"
  local handlers="$2"
  local stub_dir="${BATS_TEST_TMPDIR}/stubs"

  mkdir -p "$stub_dir"
  {
    printf '#!/bin/bash\n'
    printf 'source %q\n' "${_STUB_HELPERS_DIR}/mergify-cli.bash"
    printf 'LOG=%q\n' "${BATS_TEST_TMPDIR}/mergify.log"
    printf '%s\n' "$vars"
    cat <<'STUB'
if [[ "${1:-}" == "--version" ]]; then
  echo "mergify-cli 0.0.0-stub"
  exit 0
fi
if [[ "${1:-}" != "ci" || $# -lt 2 ]]; then
  echo "Unexpected args: $*" >&2
  exit 1
fi
subcommand="$2"
shift 2
if [[ "$*" == "--help" ]]; then
  mergify_cli_help "$subcommand"
  exit
fi
parsed="$(mergify_cli_parse "$subcommand" "$@")" || exit 2
printf '%s\n' "${subcommand}${*:+ $*}" >> "$LOG"
case "$subcommand" in
STUB
    printf '%s\n' "$handlers"
    cat <<'STUB'
esac
echo "Unexpected subcommand: ${subcommand}" >&2
exit 1
STUB
  } > "${stub_dir}/mergify"
  chmod +x "${stub_dir}/mergify"
  export PATH="${stub_dir}:${PATH}"
}

# Create a mergify stub that mimics the real CLI: when BUILDKITE=true,
# the CLI writes base/head/source directly to buildkite meta-data, and it prints
# them as JSON with `--format json`.
# Usage: stub_mergify_git_refs <base> <head> [<scopes-base>]
# Without <scopes-base>, it is a CLI before 2026.11.20, which has no
# --for-scopes. With it, a later one, giving <base> as the base, as it does to
# a merge queue batch built on other batches (the queue base), and
# <scopes-base> with --for-scopes.
stub_mergify_git_refs() {
  local vars
  vars="$(printf 'STUB_BASE=%q\nSTUB_HEAD=%q\nSTUB_SOURCE=buildkite_pull_request\n' "$1" "$2")"
  if [[ $# -ge 3 ]]; then
    vars+="$(printf '\nMERGIFY_CLI_FOR_SCOPES=true\nSTUB_SCOPES_BASE=%q\nSTUB_SOURCE=merge_queue\n' "$3")"
  fi

  _stub_mergify "$vars" "$(cat <<'HANDLERS'
  git-refs)
    if mergify_cli_value "$parsed" for-scopes >/dev/null; then
      STUB_BASE="$STUB_SCOPES_BASE"
    fi
    if [[ "$(mergify_cli_value "$parsed" format || true)" == json ]]; then
      jq -cn --arg base "$STUB_BASE" --arg head "$STUB_HEAD" --arg source "$STUB_SOURCE" \
        '{base: $base, head: $head, source: $source}'
    else
      printf 'Base: %s\nHead: %s\n' "$STUB_BASE" "$STUB_HEAD"
    fi
    # Whatever the format, as the CLI does.
    if [[ "${BUILDKITE:-}" == "true" ]]; then
      buildkite-agent meta-data set "mergify-ci.base" "$STUB_BASE"
      buildkite-agent meta-data set "mergify-ci.head" "$STUB_HEAD"
      buildkite-agent meta-data set "mergify-ci.source" "$STUB_SOURCE"
    fi
    exit 0
    ;;
HANDLERS
)"
}

# Create a mergify stub for scopes action. Mimics the real CLI which,
# when BUILDKITE=true, writes the scopes meta-data and a Buildkite annotation
# directly, and leaves base/head/source to `git-refs`. `scopes-send` loads its
# --scopes-json file the way the CLI does and logs it as
# `scopes-json=<compact json>`, then logs
# the one report the CLI would send as `sent=<compact json>`: the
# --scopes-json scopes followed by the --scopes-file lines (trimmed, blanks
# skipped), with `all_scopes` set by --all or by the JSON file. So a test can
# assert what would have been uploaded, and it logs MERGIFY_API_URL so a test
# can assert where. With STUB_OTHER_JOB set, `scopes-send` first runs it with
# `bash -c`, without STUB_OTHER_JOB: another job on the same host, from start
# to end between the step writing its files and the CLI reading them.
stub_mergify_scopes() {
  local vars
  # $3 is the scopes meta-data, e.g. '{"backend": "true", "frontend": "false"}'
  vars="$(printf 'STUB_BASE=%q\nSTUB_HEAD=%q\nSTUB_SCOPES=%q\n' "$1" "$2" "$3")"

  _stub_mergify "$vars" "$(cat <<'HANDLERS'
  scopes)
    printf 'Base: %s\nHead: %s\n' "$STUB_BASE" "$STUB_HEAD"
    if [[ "${BUILDKITE:-}" == "true" ]]; then
      buildkite-agent meta-data set "mergify-ci.scopes" "$STUB_SCOPES"
      buildkite-agent annotate "stub-annotation" --style "info" --context "mergify-ci-scopes"
    fi
    if write_file="$(mergify_cli_value "$parsed" write)"; then
      echo '{"scopes": ["backend"]}' > "$write_file"
    fi
    exit 0
    ;;
  scopes-send)
    if [[ -n "${STUB_OTHER_JOB:-}" ]]; then
      env -u STUB_OTHER_JOB bash -c "$STUB_OTHER_JOB"
    fi
    sent_scopes='[]'
    sent_all=false
    if scopes_json="$(mergify_cli_value "$parsed" scopes-json)"; then
      mergify_cli_check_scopes_json "$scopes_json" || exit 1
      printf 'scopes-json=%s\n' "$(jq -c . "$scopes_json")" >> "$LOG"
      sent_scopes="$(jq -c '.scopes' "$scopes_json")"
      sent_all="$(jq -c '.all_scopes // false' "$scopes_json")"
    fi
    if scopes_file="$(mergify_cli_value "$parsed" scopes-file)"; then
      if [[ ! -r "$scopes_file" ]]; then
        printf 'cannot read %s\n' "$scopes_file" >&2
        exit 1
      fi
      sent_scopes="$(jq -c --argjson prev "$sent_scopes" -R -s \
        '$prev + (split("\n") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0)))' \
        "$scopes_file")"
    fi
    if mergify_cli_value "$parsed" all >/dev/null; then
      sent_all=true
    fi
    printf 'sent=%s\n' "$(jq -c -n --argjson s "$sent_scopes" --argjson a "$sent_all" '{scopes: $s, all_scopes: $a}')" >> "$LOG"
    echo "MERGIFY_API_URL=${MERGIFY_API_URL:-}" >> "$LOG"
    echo "Scopes sent successfully"
    exit 0
    ;;
HANDLERS
)"
}

# Create a mergify stub for junit-process action.
stub_mergify_junit() {
  local vars
  vars="$(printf 'STUB_EXIT_CODE=%q\n' "${1:-0}")"

  _stub_mergify "$vars" "$(cat <<'HANDLERS'
  junit-process)
    {
      echo "MERGIFY_TOKEN=${MERGIFY_TOKEN:-}"
      echo "MERGIFY_API_URL=${MERGIFY_API_URL:-}"
      echo "MERGIFY_TEST_JOB_NAME=${MERGIFY_TEST_JOB_NAME:-}"
      echo "MERGIFY_TEST_EXIT_CODE=${MERGIFY_TEST_EXIT_CODE:-}"
    } >> "$LOG"
    exit "$STUB_EXIT_CODE"
    ;;
HANDLERS
)"
}
