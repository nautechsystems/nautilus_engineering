# Adopt Nautilus Engineering Files

Vendor shared standards, configuration, pre-commit definitions, or repository checks into a Nautilus
repository. Vendoring copies committed files into the consumer and records their source and hashes in
`.nautilus-engineering.lock`.

## Before you start

- Use Git, Bash, and Python 3.12 or later. On Windows, run the Bash commands from Git Bash or MSYS2.
- Work from the `nautilus_engineering` repository root at the exact commit you intend to adopt. The sync
  command uses committed source content and ignores uncommitted source changes. It never fetches, commits, or
  pushes either repository.
- Make sure that the repository URL in `sync/manifest.toml` contains that commit. Other contributors and CI
  must be able to reproduce the lock without access to your local checkout.
- Run the command against the root of a Git consumer repository.
- Start with a clean consumer worktree. Vendoring replaces managed targets, and successful transactions remove
  their temporary backups.
- Before you replace a target, review existing files and local policy.

Consumers that render shared pre-commit definitions need `.pre-commit-config.yaml` with one
top-level `repos:` key. Keep repository-specific hooks, exclusions, and top-level settings outside
the managed regions.

Before the first sync, add its transient state to the consumer's `.gitignore`:

```gitignore
.nautilus-engineering.syncing
.nautilus-engineering.sync-lock
.nautilus-engineering.tmp.*
```

The ignore rules prevent accidental staging of recovery data. The checker still fails while a sync
marker or process lock exists.

## Choose a selection

Profiles select related artifacts. When you select multiple profiles, the command includes every artifact
from those profiles and copies each overlapping artifact once.

- For a new repository, use profiles.
- For a mature repository, select artifacts explicitly and adopt them in reviewable groups.

Pair a functional profile, or individually selected definition artifacts, with `sync` so the consumer
receives the lock checker and the managed pre-commit checks. The `pre-commit` profile already includes `sync`.

| Profile          | Shared files selected                                                              | Consumer contract                                                     |
| ---------------- | ---------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| `pre-commit`     | Hook definitions, lint configs, Markdown table check, renderer, and sync check     | Existing config with one `repos:` key                                 |
| `sync`           | Lock checker, sync hook definition, and renderer                                   | Pre-commit config or equivalent unconditional local and CI wiring     |
| `markdown`       | Written standard, markdownlint config, table check, and hooks                      | Markdown paths and repository-specific exclusions                     |
| `shell`          | Written standard, shfmt, and ShellCheck definitions                                | Bash-compatible scripts, local integration, and documented exceptions |
| `yaml`           | yamllint config and definition                                                     | YAML paths and any generated-file exclusions                          |
| `toml`           | Tombi config, formatter hook, and lint hook                                        | A root `tombi.toml` with any repository policy overrides              |
| `cargo`          | rustfmt config, shared tools, version readers, cooldown check, and updates         | Local compiler pin, tracked lockfiles, Cargo policy, and script tests |
| `rust-format`    | Rust control-flow spacing and module-order check                                   | rustfmt, Bash, awk, and a local hook that passes Rust files           |
| `python`         | Python formatter, shared tool catalog, version readers, and no-build-package check | Local Python projects, uv lockfiles, and any unique tool pins         |
| `security`       | Shared tool catalog, typed audit runner, version readers, and scanner installers   | Local audit policy, scanner configs, dependency files, and CI wiring  |
| `tool-versions`  | Shared catalog and readers for Cargo, Rust, repository tools, and uv               | Local compiler pin and any unique tool pins                           |
| `ci`             | GitHub Action pin and release cooldown checker and zizmor hook                     | Workflow paths, curl, jq, and GitHub tag/release network access       |
| `spelling`       | Typos and Codespell hook definitions                                               | Local dictionaries, path filters, and generated-file exclusions       |
| `secrets`        | Gitleaks hook definition                                                           | Local scanner configuration and staged Git changes                    |
| `commit-message` | Gitlint hook definition                                                            | Local commit-message rules and installation of the commit-msg hook    |
| `docker`         | Hadolint hook definition through the Python distribution                           | Dockerfile paths and local lint exceptions                            |
| `mermaid`        | Mermaid lint hook definition                                                       | Markdown diagrams and a Node-capable hook environment                 |
| `javascript`     | Prettier and npm-check-updates configuration baselines                             | Native npm manifests, lockfiles, and local commands                   |
| `all`            | Each artifact in the manifest                                                      | Each contract above                                                   |

Run the catalog command to see each artifact's default target, whether that target is fixed, and its profile
membership:

```bash
sync/sync.bash list
```

If a repository stores an artifact elsewhere, use `--target ARTIFACT=PATH`. Artifacts with a fixed target
(`target_fixed = true` in the manifest) reject overrides because the managed files refer to their manifest
paths or resolve the repository root from their own location.

## Choose a pre-commit layout

Without managed markers, the renderer creates one section immediately after `repos:`. Existing consumers can
keep that layout.

To run sync checks first and place other shared definitions after consumer-owned checks, add both split
marker pairs before you render the configuration:

```yaml
repos:
  # nautilus-engineering: sync begin
  # nautilus-engineering: sync end

  # Keep consumer-owned entries here.

  # nautilus-engineering: hooks begin
  # nautilus-engineering: hooks end
```

The renderer keeps the sync region directly after `repos:` and leaves the hooks region at its marked position.

The split layout requires the `pre-commit-sync` artifact. Use either the single section or both split regions.
Partial or mixed marker layouts fail validation.

To migrate an existing consumer:

1. Delete the legacy region from its `begin` marker through its `end` marker.
1. Add both split marker pairs at their intended positions.
1. Run the renderer.

## Adopt into a new repository

For a new repository that wants the common pre-commit, Markdown, and shell baselines, run:

```bash
sync/sync.bash vendor \
  --consumer ../consumer_repository \
  --profile pre-commit \
  --profile markdown \
  --profile shell
```

The command writes the selected files and `.nautilus-engineering.lock`. It does not stage or commit
them.

From the consumer root, render the managed pre-commit entries:

```bash
python3 scripts/manage-nautilus-engineering-pre-commit.py render
```

The renderer handles unmanaged copies of selected definitions as follows:

- **Identical copies**: It removes byte-identical copies.
- **Local variants**: It stops before writing the configuration if a definition has the same repository or
  hook identity but different content. This prevents rendering from overwriting repository-specific changes.
  To keep the local variant, leave that fragment unselected. Alternatively, reconcile the difference as an
  explicit part of the adoption.

Then [verify the adoption](#verify-an-adoption).

## Adopt into an established repository

An established repository has local hooks, exclusions, script tests, and target paths that must remain
intact. Use this procedure only when the repository has no `.nautilus-engineering.lock`. If a lock exists,
use [`update --add`](#change-the-managed-selection) instead because `vendor` replaces the managed selection.

Start with the sync machinery and the three baseline configurations below instead of selecting a broad
profile:

```bash
sync/sync.bash vendor \
  --consumer ../consumer_repository \
  --profile sync \
  --artifact markdownlint-config \
  --artifact yamllint-config \
  --artifact tombi-config
```

Before you run the command, compare those targets with the source revision. If any differ, include the
behavior change and its validation in the adoption review.

- **Markdown or YAML policy differs**: Vendor the shared baseline to another path with `--target`. Then
  extend that file from the root configuration.
- **TOML policy differs**: Vendor `tombi-config` to another path named `tombi.toml`. Add that path to
  `extends` in the root Tombi configuration and keep the repository-specific settings there.
  Apply the [TOML formatting exclusions](#toml-formatting).

[Verify the adoption](#verify-an-adoption). If the consumer uses pre-commit, render the sync hooks first and
keep the remaining pre-commit definitions local. Use the [split layout](#choose-a-pre-commit-layout) when sync
checks must run first while shared tool definitions follow the repository's general checks.

Reconcile a local variant before you move its definition into the managed hooks region. This preserves the
repository's exclusions and additional local hooks.

Add further artifacts in reviewable groups with [`update --add`](#change-the-managed-selection).

## Verify an adoption

Review the complete consumer diff, including the lock and checker. From the consumer root, verify the
worktree copies and rendered section:

```bash
bash scripts/check-nautilus-engineering-sync.bash
python3 scripts/manage-nautilus-engineering-pre-commit.py check
```

After you stage each adoption path, verify the exact staged files:

```bash
bash scripts/check-nautilus-engineering-sync.bash --staged
python3 scripts/manage-nautilus-engineering-pre-commit.py check --staged
```

Run the two `manage-nautilus-engineering-pre-commit.py` checks only when the consumer renders managed
pre-commit sections. They fail without `.pre-commit-config.yaml`.

Run the consumer's focused integration tests for each adopted check. Run its full pre-commit gate
when the adoption changes managed hook definitions.

## Update an existing adoption

The update command reads the lock and keeps its artifact set, recorded profiles, and target paths. It uses
committed content from the local source checkout's `HEAD`. It does not fetch or choose a revision.

Fetch the source repository, check out the reviewed revision, and update the consumer:

```bash
git fetch origin
git switch --detach <reviewed-revision>
sync/sync.bash update --consumer ../consumer_repository
```

Because the update command keeps the locked selection:

- New artifacts added to a recorded profile remain unadopted. Add them explicitly with one or more
  `--add` options.
- Update stops if the source manifest no longer contains a locked artifact.
- An existing target override stays at its recorded path, including when that path differs from the shared
  default. Update stops when the source manifest now fixes the target of that artifact. To move the artifact
  to its fixed path, [change the managed selection](#change-the-managed-selection).

Review each changed artifact together with the revision and hashes in `.nautilus-engineering.lock`. Then
repeat the [verification](#verify-an-adoption) used for the first adoption.

## Change the managed selection

Use `update --add` to grow an existing selection without restating it:

```bash
sync/sync.bash update \
  --consumer ../consumer_repository \
  --add github-action-pin-check \
  --target github-action-pin-check=scripts/ci/check-github-actions.sh
```

Changing a locked target or removing an artifact requires a separate migration. Run `vendor` with the complete
intended selection and each retained target override.

The command reports paths managed by the old lock that are absent from the new selection and leaves them
unchanged. Delete them only as an explicit, reviewed consumer change.

**Selection replacement**: Never rerun `vendor` with only the new artifact or profile when a consumer lock
exists. `vendor` replaces the managed selection in the lock. `update` keeps it.

To migrate a lock that contains `taplo-config`, replace that artifact with `tombi-config` in the complete
selection and run `vendor`. Migrate any local Taplo hooks or settings to Tombi. Review the formatting
changes before you remove the old Taplo configuration.

If the lock contains `pre-commit-toml` and the Taplo configuration is local, translate its settings into
a root `tombi.toml` before you update the lock. For either migration, apply the
[TOML formatting exclusions](#toml-formatting) before you render the managed hooks.

## Integrate a profile

These profiles need consumer-owned wiring or decisions beyond vendoring.

### Optional hook profiles

The `pre-commit` profile keeps the common baseline. Add the `spelling`, `secrets`, `commit-message`,
`docker`, or `mermaid` profile only when it applies to the consumer. Select individual artifacts when a
consumer keeps a local wrapper or exclusions.

- **Docker**: The Dockerfile baseline uses `hadolint-py`. Existing Docker-based hooks can remain local.
- **Commit messages**: Gitlint runs at `commit-msg`. Install that hook with
  `prek install --hook-type commit-msg` when adopting it. Commit-message rules remain consumer-owned.

### TOML formatting

- **Schemas**: The shared policy turns off automatic Tombi schemas, so formatting needs no remote schema and
  writes TOML 1.0. A `#:schema` or `#:tombi` directive in a file can still select TOML 1.1, which Python 3.14
  `tomllib` cannot parse.
- **Linting**: With the shared config, the lint hook rejects empty keys, out-of-order dotted keys, and
  out-of-order tables. Group tables by the first part of their names. Within each table, group dotted keys
  by their first part. To enforce these rules with a local config, extend the shared `tombi.toml` or copy
  its `[lint.rules]` section.
- **Paths**: Tombi treats paths containing `[`, `]`, `*`, or `?` as glob patterns. Avoid these characters in
  TOML paths because the hooks can skip the staged file or match other files.
- **Lockfiles**: Both shared hooks skip `*.lock`, `pylock.toml`, and `pylock.<name>.toml` because the
  package manager controls their format. For local Tombi hooks, copy the `exclude` pattern from
  [the shared hooks](../pre-commit/toml.yaml).

If you override the shared Tombi policy or use a local Tombi config, add patterns for the locked TOML
paths listed in `.nautilus-engineering.lock` to `files.exclude` in your root config. Tombi preserves
the exact contents of those files when it formats the rest.

### JavaScript

The `javascript` profile vendors Prettier settings to `.prettierrc.yaml` and npm-check-updates policy to
`.ncurc.json`. Install both tools through the consumer's npm manifest and lockfile.

- **Existing Prettier configuration**: Before adoption, reconcile any other Prettier config file or
  `package.json` setting so the intended configuration takes effect.
- **Managed content**: The baseline leaves `.nautilus-engineering/**`, `.markdownlint.jsonc`, and
  `.pre-commit-config.yaml` unchanged unless a file contains a Prettier format pragma. Exclude these paths
  and any other locked targets in `.prettierignore`, including custom targets and vendored standards.
  Formatting managed content breaks the lock hashes or rendered-section check. Update that content through
  sync and the renderer.
- **Update policy**: The npm-check-updates baseline sets a seven-day cooldown. Keep update targets, such as
  minor or latest, and the `--no-deprecated` option in consumer commands.

### Rust formatting conventions

Select the `rust-format` profile for a new adoption. For an existing lock, use
`sync/sync.bash update` with `--add check-rust-formatting`.

Add this consumer-owned hook after `cargo fmt`:

```yaml
- repo: local
  hooks:
    - id: check-rust-formatting
      name: Check Rust formatting conventions
      entry: bash scripts/check-rust-formatting.bash
      language: system
      types: [rust]
```

To check all Rust files selected by the hook in CI, run `prek run check-rust-formatting --all-files`.

The script reports violations with a path and line number. It skips lines inside macro bodies and files
under `generated` directories.

- **Control-flow spacing**: The script requires a blank line above control flow and task spawns, with
  exceptions for the start of a block and attached comments or attributes. The opening header line or first
  body line can waive the separator when it shares an identifier with the previous line.
- **Module order**: Order contiguous top-level `mod name;` declarations by section. Put `#[macro_use]`
  modules first, then unconditional public, restricted, and private modules, then the same three visibility
  groups for cfg-gated modules, then test-only modules. A `cfg(test)` attribute or a direct `test` term in
  `cfg(all(...))` selects the test-only section. Alphabetize each section and leave one blank line between
  sections.

### Python formatting

The `python` profile vendors `scripts/format-python.py`, its Bash runner, the shared tool catalog,
and version readers. Install uv and use Python 3.12 or later. The runner provisions the cataloged
Ruff release without installing project dependencies.

The formatter's statement pass separates control flow and each assignment, bare expression, or return whose
multiline value is a list, tuple, set, or dict literal or a constructor call, which is a call to a name that
starts with an uppercase letter after any leading underscores. It keeps related statements together and
preserves source tokens, comments, strings, encodings, and LF or CRLF endings.

Keep Ruff policy in the consumer. The formatter uses `python/pyproject.toml` when present, otherwise
root `pyproject.toml`. Enable definition-spacing checks in that file:

```toml
[tool.ruff.lint]
preview = true
explicit-preview-rules = true
extend-select = ["E301", "E302", "E303", "E304", "E305", "E306"]
```

Run Ruff formatting before statement spacing. Add this consumer-owned hook after its Ruff formatter:

```yaml
- repo: local
  hooks:
    - id: python-statement-spacing
      name: Python statement spacing
      entry: bash scripts/format-python.bash --fix
      language: system
      types: [python]
```

Run the statement pass over all Python sources, including examples and tutorials:

```bash
bash scripts/format-python.bash --fix .
bash scripts/format-python.bash --check .
```

Add the check command after Ruff's format check in CI. File selection follows the consumer's Ruff
exclusions and Git ignore rules. The statement pass also skips `generated` and `stubs` directories,
`.pyi` files, and symlinks. Keep generated-file policy in the consumer configuration.

For an existing consumer with local Python hooks, add only `python-formatter` if its existing wrapper
already supplies Ruff. Otherwise add `python-formatter-runner`, `tool-version`, and
`shared-tool-catalog` too. Reconcile any existing formatter at those paths before syncing.

### Python build packages

The `python` profile vendors `scripts/check-no-build-packages.sh`. The check keeps each `no-build-package`
list equal to the third-party packages in its `uv.lock`, so a new dependency fails the check instead of
falling back to a source build.

Run the check from a local hook and from CI:

```bash
bash scripts/check-no-build-packages.sh
```

- **Discovery**: Without arguments, the check pairs each tracked `uv.lock` with the `pyproject.toml` beside
  it when that manifest sets `no-build-package`. To name the files, pass `--pair LOCK:MANIFEST` for each pair.
- **List layout**: In `[tool.uv]`, start `no-build-package = [` and the closing `]` at the first column.
  Between them, write one double-quoted package per line, in sorted order, with no trailing comment. The
  check rejects any other layout.
- **Exit status**: 1 when a list has missing, stale, duplicate, or unsorted entries. 2 for a usage error, an
  unsafe or missing path, or an unsupported layout.

### Cargo tools

Select the `cargo` profile for a new adoption. For an existing lock, vendor together each profile artifact
that the lock does not already contain. `update` rejects an `--add` for an artifact that is already locked.
A lock that holds none of them needs all six:

```bash
sync/sync.bash update \
  --consumer ../consumer_repository \
  --add rustfmt-config \
  --add shared-tool-catalog \
  --add cargo-tool-version \
  --add cargo-cooldown-check \
  --add rust-toolchain-version \
  --add cargo-dependency-update
```

The shared Cargo scripts discover tracked lockfiles, update each corresponding workspace, validate paths,
and serialize update transactions. The Rust formatting baseline, `config/rustfmt.toml`, vendors to the
repository root by default.

- **Tool pins**: When adopting shared Cargo tool pins, remove the matching entries from local
  `[workspace.metadata.tools]` in the same change. The version reader rejects duplicate ownership.
- **Cargo Machete**: Wrappers keep their local scan scope and missing-tool policy, and read the pin through
  `bash scripts/cargo-tool-version.sh cargo-machete`.
- **Cargo Fuzz**: Campaign scripts read the shared CLI pin while keeping their nightly toolchain and campaign
  limits local.
- **Cargo Hack and Cargo Binstall**: Consumer installers and CI read both pins through the same version
  reader.

Run the consumer's tests for the cooldown checker and dependency update transaction. These tests must cover
its lockfile layout, Cargo metadata, and local command wiring. Commit the artifacts only when the tests pass.

Vendoring the cooldown script alone does not enforce the cooldown. Follow
[Gate Rust compilation on dependency cooldown](cargo-cooldown.md) to wire it into each entry point that can
compile Rust.

### GitHub Action pin check

The `ci` profile vendors `scripts/check-github-actions.sh`. The checker requires Bash, Git, curl, and jq.
For each external GitHub Action reference, it verifies:

- A source comment.
- A full commit SHA that matches the named release tag.
- A matching GitHub release whose `published_at` timestamp is at least 14 complete days old.

Missing or invalid publication metadata and failed lookups fail the check. Tag and commit dates do not
substitute for a release publication date.

**Coverage limits**:

- The checker matches lines whose first text is `uses:`, after optional indentation and an optional list dash.
  It does not parse YAML, so a reference written another way, such as `- { uses: owner/repo@v1 }`, passes
  unchecked.
- For an unquoted reference that starts with `./` (local), `$/` (self-repository), or `docker://`, the
  checker skips the source-comment and SHA-format checks.
- A reviewed exact-pin exception coded in the checker can pass before its release is 14 days old.

Set `GITHUB_TOKEN` to authenticate release lookups, and supply it in CI. Public lookups also work without a
token, subject to GitHub's unauthenticated rate limit.

Run the checker against all tracked workflows and composite actions before CI builds, early in local
pre-flight, and from an always-run pre-push hook. Use the same Make target for all three entry points.

### Adopt zizmor

The shared catalog pins zizmor, and `pre-commit-zizmor` owns its offline hook configuration.
The hook scans `.github/` with strict collection and an informational severity threshold.
It keeps all rules enabled. Repository-specific exceptions remain local.

For an existing consumer:

1. Add the hook with `update --add pre-commit-zizmor`.
1. If the old local zizmor hook has different settings from the shared fragment, remove it. The renderer
   rejects conflicting definitions.
1. Render the managed pre-commit section.

After adopting `shared-tool-catalog` and `tool-version`, CI reads the version with
`bash scripts/tool-version.sh zizmor`.
Keep token permissions, online audit execution, and SARIF publication in the consumer workflow.

### Shell standard beside a local guide

When a consumer already has a shell guide, keep its repository-specific shell paths, Make targets, and test
inventory there and vendor the shared standard beside it. For example, NautilusTrader keeps its local guide
in `docs/developer_guide/shell.md`:

```bash
sync/sync.bash update \
  --consumer ../nautilus_trader \
  --add shell-standard \
  --target shell-standard=docs/developer_guide/shell_style.md
```

Remove duplicated baseline rules from the local guide during the same adoption review. Keep the
local page focused on the repository's directories, commands, and documented exceptions, and link
it to the vendored standard.

## Consumer file contracts

Shared scripts separate central release pins from consumer-owned policy:

| Artifact family     | Values read from the consumer                                                                |
| ------------------- | -------------------------------------------------------------------------------------------- |
| Shared tools        | Exact versions in `.nautilus-engineering/tools.toml`                                         |
| Unique tools        | Tool sections in local `tools.toml` or Cargo workspace metadata                              |
| Supply-chain audits | Dependency surfaces and enforcement choices in `security-audit.toml`                         |
| Scanner policy      | Local deny, OSV Scanner, cargo-vet, and advisory exception files                             |
| Cargo cooldown      | `Cargo.toml` cooldown metadata, the publication-date database, and optional cargo-vet audits |
| Rust toolchain      | Exact channel in `rust-toolchain.toml`                                                       |
| Python builds       | `uv.lock` and matching `pyproject.toml` `no-build-package` lists                             |

Keep repository policy files local. Shared version readers fail if a shared tool is also pinned in
a local catalog. Use [`supply-chain-security.md`](supply-chain-security.md) to define audit policy
and wire the same runner into local pre-flight checks and CI.

## Sync and recovery behavior

Vendoring rejects absolute paths, parent traversal, symlink traversal, Windows path aliases, special-file
targets, duplicate targets, and overlapping managed paths.

It reads each artifact from the committed source revision, prepares replacement files in the consumer, and
replaces the lock last.

During replacement, prior files and the old lock remain under the temporary directory named in
`.nautilus-engineering.syncing`.

- **Ordinary error or handled interrupt**: The command restores the prior files and old lock.
- **Abrupt interruption**: The command leaves the marker, process lock, and readable backups for manual
  recovery. Before you remove either lock, inspect the marker and backup directory. The checker fails while
  the marker or process lock remains.

The transaction assumes no hostile concurrent filesystem changes. It does not provide database-style
durability across power loss or filesystem failure.

**Trust boundary**: The lock and checker detect accidental drift. They are not a security boundary:
a consumer change can modify a managed file, its lock, and the checker together. Review those changes as one unit.

Consumer repositories must retain LF line endings for vendored text. Executable-mode checks depend on the
checker mode:

- **Staged mode**: The checker reads Git blobs and enforces executable modes on each platform. Where Git
  ignores the filesystem executable bit, as with `core.fileMode=false` on Windows, `git add` stages a new
  script as non-executable. Set the mode with `git update-index --chmod=+x <path>`.
- **Worktree mode**: The checker skips executable-mode checks on Git Bash because Windows filesystems do not
  expose the Git executable bit reliably. Its success message reports that limitation.
