# Mergify CI Buildkite Plugin

A Buildkite plugin for [Mergify](https://mergify.com): upload JUnit test reports to [Mergify Test Engine](https://docs.mergify.com/test-engine/), give a step the git refs to diff, detect pull request scopes, and upload scopes to Mergify Merge Queue.

## Authentication

Put the Mergify token in `MERGIFY_TOKEN` in the agent environment. None of the
examples below pass it through the plugin's `token` config, on purpose.

`buildkite-agent pipeline upload` interpolates variables at upload time, so
`token: "${MERGIFY_TOKEN}"` writes the plaintext secret into the stored
pipeline, where the Buildkite UI renders it and build history keeps it. The
agent warns about it on upload, and Buildkite Agent v4 rejects such uploads by
default: v3's opt-in `--reject-secrets` becomes an opt-out `--allow-secrets`.

Escaping does not help. `$$MERGIFY_TOKEN` survives upload as the literal string
`$MERGIFY_TOKEN`, and the plugin prefers its `token` config over the
environment, so that non-empty string shadows the `MERGIFY_TOKEN` that would
have worked and is sent as the token.

The plugin says both out loud at runtime. Its `environment` hook warns whenever
`token` is set, on every step carrying one whether or not that step goes on to
use it: by then the upload has happened, and a baked-in secret is
indistinguishable from a deliberate mock token. The warning never fails a step,
because a failed `environment` hook makes the agent skip the checkout and
command phases too.

Where the token is actually used, a value starting with `$` is rejected
outright. That is never a token, only an interpolation that did not happen, and
it is rejected whether it arrives through `token` or through `MERGIFY_TOKEN`.

Supply `MERGIFY_TOKEN` the way you supply any other
[Buildkite secret](https://buildkite.com/docs/pipelines/security/secrets/managing),
so it only ever exists in the job's environment:

- an agent [`environment` hook](https://buildkite.com/docs/agent/v3/hooks) that
  exports `MERGIFY_TOKEN`
- a secrets plugin that exports `MERGIFY_TOKEN` into the job from its own
  `environment` hook, which runs before this plugin resolves the token

A pipeline-level `env:` block is not one of these: it is stored with the
pipeline just like `token` is.

On a self-hosted Mergify, export `MERGIFY_API_URL` next to `MERGIFY_TOKEN` the
same way. The plugin uses it when `mergify_api_url` is not set, so the token
goes to your instance and not to `https://api.mergify.com`.

Unsetting `MERGIFY_TOKEN` does not necessarily stop a build from
authenticating, because `mergify-cli` falls back to `GITHUB_TOKEN` and then to
`gh auth token`. With none of those available, `scopes` still detects scopes and
writes the meta-data and skips only the API upload with a warning,
`scopes-upload` warns and skips, and `junit-process` fails the step.

## Plugin version

The examples pin `mergifyio/mergify-ci#v43`. Newer tags are on the
[releases page](https://github.com/Mergifyio/mergify-ci-buildkite-plugin/releases);
the pins here are bumped once a tag exists, so they can trail the newest release
by a day. A change of the plugin's default `mergify-cli` version releases itself
as the next tag once it lands on `main`.

Coming from `#v2` or older, drop `python_version` from the plugin config before
you move. v5 removed that property and the schema sets
`additionalProperties: false`, so a step still passing it fails validation. Pin
the CLI with `mergify_cli_version` instead. v5 also replaced the `uv` install
with a prebuilt binary, so the agent needs `tar` and `sha256sum`/`shasum` rather
than Python, see [Requirements](#requirements).

## Actions

### `junit-process`

Process JUnit XML test reports and upload them to Mergify Test Engine. Detects silent test failures automatically using the step's exit code.

```yaml
steps:
  - label: "Run tests"
    command: pytest --junitxml=reports/junit.xml
    plugins:
      - mergifyio/mergify-ci#v43:
          action: junit-process
          report_path: "reports/*.xml"
```

### `git-refs`

A check that reads the changes of a pull request rather than the whole tree,
such as a secret scan, a dependency audit or a linter on the changed files,
needs a base to diff from. `action: git-refs` runs the step's command with it
in `MERGIFY_GIT_REFS_BASE`, the commit to diff to in `MERGIFY_GIT_REFS_HEAD`,
and where they come from in `MERGIFY_GIT_REFS_SOURCE`:

```yaml
steps:
  - label: "Scan the changed files"
    command: git diff --name-only "$$MERGIFY_GIT_REFS_BASE" "$$MERGIFY_GIT_REFS_HEAD"
    plugins:
      - mergifyio/mergify-ci#v43:
          action: git-refs
```

On a merge queue batch built on other batches, the base is the commit of the
base branch below all of them. A batch that passes can merge the batches it
was built on along with its own pull requests, so the diff from that base
holds every pull request its checks clear. On any other build, the refs are
the ones `scopes-git-refs` gives.

The refs go to this step's command only: the action writes no meta-data, so
the `mergify-ci.base` a `scopes-git-refs` step sets keeps the base scope
detection compares from. On Buildkite, `mergify ci git-refs`, when run in a
step's own command, writes its refs to those keys, so read the variables above
rather than running it there.

The action needs mergify-cli 2026.11.20 or later, and fails the step with an
older one: if you set `mergify_cli_version`, set that version or a later one.
The step runs its command with `BUILDKITE_SHELL`, as the agent does, and fails
when it has none.

### `scopes`

Detect which code scopes are affected by a pull request and upload them to the Mergify API. A Buildkite annotation is created to display the detected scopes directly on the build page.

```yaml
steps:
  - label: "Detect scopes"
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes
```

#### Adding scopes to the detected ones

When something outside the configuration file filters knows more scopes (e.g.
your build tool), pass them to `action: scopes` with `scopes`. The step sends
one report with the scopes detected from the changed files plus these:

```yaml
steps:
  - label: "Detect scopes"
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes
          scopes: "lib-a,lib-b"
```

Mergify adds them only if your configuration declares `manual: null` beside
`files` in `scopes.source`:

```yaml
scopes:
  source:
    files:
      frontend:
        include:
          - apps/web/**/*
    manual: null
```

The merge queue then waits for the report of each pull request it queues, so
run the step on every pull request, even with nothing to add. With `files`
alone, Mergify ignores the scopes you send and uses the file filters only.

Send them this way rather than from a second step: each report replaces the
previous one for the same commit, so a `scopes` step followed by a
`scopes-upload` step keeps only the uploaded scopes. Plugin config is fixed
when the pipeline is uploaded, so when a command computes the scopes, have it
upload this step with
[`buildkite-agent pipeline upload`](https://buildkite.com/docs/pipelines/defining-steps#dynamic-pipelines).

The `mergify-ci.scopes` meta-data keeps the detected scopes only.

#### Declaring that a pull request impacts all scopes

Some pull requests impact everything, typically a build-system or CI
configuration change where listing every impacted scope is brittle. Set
`all_scopes: true` to say so. The merge queue then treats the pull request as a
barrier: it conflicts with every scope, so it is never batched or merged in
parallel with other pull requests. The concrete scopes are still sent with the
flag. `all_scopes` works with both `scopes` and `scopes-upload`, and
`scopes-upload` needs no concrete scope when it is set. With `action: scopes`,
it counts only if `scopes.source` declares `manual: null` beside `files`, as
for [extra scopes](#adding-scopes-to-the-detected-ones); with `files` alone,
list the files that impact every scope in `scopes.barrier_files` instead.

```yaml
steps:
  - label: "Detect scopes"
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes
          all_scopes: true
```

### `scopes-git-refs`

Return the merge-queue-aware base and head SHAs. Results are stored as Buildkite meta-data (`mergify-ci.base`, `mergify-ci.head`) for use by subsequent steps.

The base is the one scope detection compares from, for a build tool that computes the scopes itself (`nx affected`, Bazel, Pants, Turborepo). On a merge queue batch built on other batches, that is the top of those batches, so a diff from it holds the batch's own pull requests. For a check that diffs every pull request the batch merges, use [`git-refs`](#git-refs).

```yaml
steps:
  - label: "Get git refs"
    key: git-refs
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes-git-refs
```

### `scopes-upload`

Upload scopes to the Mergify API. Requires a prior `scopes-git-refs` step for base/head refs. Scopes can be provided as a comma-separated list in plugin config, or read automatically from the `mergify-ci.scopes` meta-data set by a prior `scopes` step (both JSON and CSV formats are supported).

```yaml
# Option 1: explicit scopes via plugin config
steps:
  - label: "Get git refs"
    key: git-refs
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes-git-refs

  - label: "Upload scopes"
    depends_on: git-refs
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes-upload
          scopes: "backend,frontend"
```

```yaml
# Option 2: scopes from meta-data (set by a prior step)
steps:
  - label: "Get git refs"
    key: git-refs
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes-git-refs

  - label: "Generate scopes"
    key: generate-scopes
    command: |
      buildkite-agent meta-data set "mergify-ci.scopes" "backend,frontend"

  - label: "Upload scopes"
    depends_on:
      - git-refs
      - generate-scopes
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes-upload
```

### Using scopes to conditionally run steps

Detect scopes first, then use the meta-data to skip steps unaffected by the change:

```yaml
steps:
  - label: "Detect scopes"
    key: scopes
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes

  - label: "Backend tests"
    depends_on: scopes
    command: pytest tests/backend/
    if: build.env("BUILDKITE_TRIGGERED_FROM_BUILD_PIPELINE_SLUG") != null || build.pull_request.id != null
    plugins:
      - mergifyio/mergify-ci#v43:
          action: junit-process
          report_path: "reports/*.xml"
    # Use a dynamic pipeline or script to check scopes:
    # SCOPES=$(buildkite-agent meta-data get "mergify-ci.scopes")
    # echo "$SCOPES" | jq -e '.backend == "true"'

  - label: "Frontend tests"
    depends_on: scopes
    command: npm test
    plugins:
      - mergifyio/mergify-ci#v43:
          action: junit-process
          report_path: "reports/*.xml"
    # SCOPES=$(buildkite-agent meta-data get "mergify-ci.scopes")
    # echo "$SCOPES" | jq -e '.frontend == "true"'
```

For full conditional control, use a [dynamic pipeline](https://buildkite.com/docs/pipelines/defining-steps#dynamic-pipelines) that reads the scopes meta-data and only uploads the relevant steps:

```bash
#!/bin/bash
# .buildkite/dynamic-pipeline.sh
SCOPES=$(buildkite-agent meta-data get "mergify-ci.scopes")

if echo "$SCOPES" | jq -e '.backend == "true"' > /dev/null 2>&1; then
  cat <<'YAML'
  - label: "Backend tests"
    command: pytest tests/backend/
    plugins:
      - mergifyio/mergify-ci#v43:
          action: junit-process
          report_path: "reports/*.xml"
YAML
fi

if echo "$SCOPES" | jq -e '.frontend == "true"' > /dev/null 2>&1; then
  cat <<'YAML'
  - label: "Frontend tests"
    command: npm test
    plugins:
      - mergifyio/mergify-ci#v43:
          action: junit-process
          report_path: "reports/*.xml"
YAML
fi
```

```yaml
# pipeline.yml
steps:
  - label: "Detect scopes"
    key: scopes
    plugins:
      - mergifyio/mergify-ci#v43:
          action: scopes

  - label: "Upload pipeline"
    depends_on: scopes
    command: .buildkite/dynamic-pipeline.sh | buildkite-agent pipeline upload
```

## Configuration

Authentication is not one of these properties: the token comes from
`MERGIFY_TOKEN` in the agent environment, see [Authentication](#authentication).

A string property starting with `$` fails the step that reads it. That is
`$$NAME` in `pipeline.yml`: Buildkite turns it into the literal `$NAME` at
upload and expands nothing in plugin config when the job runs. Write the value
itself, or `${NAME}` to interpolate it at upload.

| Property | Required | Default | Description |
|----------|----------|---------|-------------|
| `action` | yes | — | `git-refs`, `junit-process`, `scopes`, `scopes-git-refs`, or `scopes-upload` |
| `token` | no | — | Mergify token taken from plugin config. Plugin config is stored with the pipeline, so only set this to a value that is not a secret, such as a mock token. Setting it warns on every build, and a value starting with `$` is rejected. See [Authentication](#authentication) |
| `report_path` | for junit-process | — | Glob path to JUnit XML files |
| `scopes` | no | — | Comma-separated list of scopes. With `scopes`, they are added to the scopes detected from the changed files and sent in the same report. Mergify adds them only if `scopes.source` declares `manual: null` beside `files`, and the merge queue then waits for the report of each pull request it queues. With `files` alone, Mergify ignores them and uses the file filters only. With `scopes-upload`, they are the scopes sent; if not set, `scopes-upload` reads from `mergify-ci.scopes` meta-data |
| `all_scopes` | no | `false` | With `scopes` or `scopes-upload`, declare that the pull request impacts all scopes. With `action: scopes`, it counts only if `scopes.source` declares `manual: null` beside `files`, as for the `scopes` option; with `files` alone, list the files that impact every scope in `barrier_files` instead. See [Declaring that a pull request impacts all scopes](#declaring-that-a-pull-request-impacts-all-scopes) |
| `mergify_api_url` | no | `MERGIFY_API_URL` from the environment, else `https://api.mergify.com` | Mergify API endpoint |
| `job_name` | no | Step label | Override job name (useful for matrix builds) |
| `mergify_config_path` | no | — | Path to `.mergify.yml` configuration file |
| `mergify_cli_version` | no | pinned default | Version of `mergify-cli` to install. Leave unset to use the plugin's pinned default (kept current by Renovate, see `hooks/environment`), pin an exact release (e.g. `2026.6.16.1`, must be `>= 2026.6.15.1`), or use `latest` to always install the newest released version. |

## Meta-data

The plugin stores the following values via `buildkite-agent meta-data`:

| Key | Set by | Description |
|-----|--------|-------------|
| `mergify-ci.base` | `scopes-git-refs` | Merge-queue-aware base SHA |
| `mergify-ci.head` | `scopes-git-refs` | Merge-queue-aware head SHA |
| `mergify-ci.source` | `scopes-git-refs` | Reference source (e.g. `buildkite_pull_request`, `merge_queue`) |
| `mergify-ci.scopes` | `scopes` | JSON mapping of scope names to "true"/"false" |

## Annotations

The `mergify-cli` writes Buildkite annotations (context: `mergify-ci-scopes`) showing the detected scopes as a table. Annotations are written at both build scope (visible on the build page) and job scope (visible on the job card).

## Requirements

`mergify-cli` is installed as a prebuilt binary (no Python required), downloaded
and verified by the [`install.sh`](https://github.com/Mergifyio/mergify-cli/releases/latest/download/install.sh)
that the release it installs ships among its assets. A release older than that
asset installs with the script at its tag.
Supported platforms: Linux (x86_64, aarch64) and macOS (x86_64, aarch64).

- `bash` 3.2 or later, so the system bash of macOS agents works
- `curl` (to download the installer and the binary)
- `tar` (to extract the binary)
- `sha256sum` or `shasum` (to verify the binary checksum)
- `openssl` (to verify the release's signature on its checksums)
- `jq` (for JSON processing in `git-refs` and `scopes-upload`)

## Development

### Running tests

The suite drives the plugin for real, so it needs the same `jq` listed under
[Requirements](#requirements). Without it the `scopes-upload` tests fail with
exit 127.

```bash
bats tests/
```

`tests/queue-base.bats` downloads the plugin's default `mergify-cli` and runs
it on a local repository, so it needs the network and `git`. Set
`SKIP_REAL_CLI=1` to skip it.

To run the hooks on bash 3.2, the macOS system bash, the way CI does:

```bash
docker run --rm -v "$PWD:/plugin:ro" -w /plugin bash:3.2 sh -c \
  'apk add --no-cache bats jq && PATH="/bin:$PATH" PLUGIN_BASH=/usr/local/bin/bash SKIP_REAL_CLI=1 bats tests/'
```

CI runs them in GitHub Actions (`.github/workflows/ci.yaml`), which reports the
`ci-gate` check that merges are gated on.

## License

Apache 2.0 — see [LICENSE](LICENSE).
