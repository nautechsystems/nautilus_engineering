# Maintain Nautilus Engineering

Validate a shared change, report consumer adoption, and update cataloged tool pins from this repository's
root.

## Local validation

Run the complete local CI-readiness gate:

```bash
make pre-flight
```

`make pre-flight` checks all GitHub Action pins and release cooldowns before running `make pre-commit`.
`make pre-commit` runs each formatter, linter, and repository check, including private-key detection,
GitHub Action checks, and `make check`.

The Makefile runs the exact cataloged prek release through uv.
Install the pre-commit and pre-push hooks with `prek install`.

To run only syntax checks, tool-pin validation, and repository tests, use:

```bash
make check
```

### Select files

To select files, set the matching variable on the `make` command line:

- **Python syntax checks**: `PYTHON_FILES`.
- **Shell syntax checks**: `SHELL_FILES`.
- **Tests**: `TEST_FILES`, as in `make test TEST_FILES=tests/test-sync.bash`.
- **GitHub Action checks**: `ACTION_FILES` with `make check-github-action-pins`.

Selections are shell-word lists: quote filenames containing spaces inside the value. Empty or malformed
explicit lists fail. The runner parses values without a shell after Make expands its own variable references
and functions.

Without a selection, Make keeps spaces in discovered filenames and stops if Git discovery fails.

### Python formatting

`make format` runs the cataloged Ruff release, then `scripts/format-python.py` for statement spacing.
`make check-formatting` checks both passes without changing files. Pre-commit applies both passes,
and the Python CI lint job checks them.

The Ruff configuration enables E301 through E306 for definition spacing. See
[Python formatting](consumer-adoption.md#python-formatting) for the statement pass and its file selection.

### GitHub Action pins

CI and pre-push run the [GitHub Action pin check](consumer-adoption.md#github-action-pin-check) on all
workflows and composite actions. The commit hook checks changed workflow and composite Action files.

### Test coverage

Each maintained script has behavioral coverage. CI runs each tracked `tests/test-*.bash` and
`scripts/ci/test-*.bash` file through `make check`. CI-specific shell stays in `scripts/ci/` so the shell
formatters and linters check it alongside shared scripts.

This repository has no dependency graph to audit. Its tests use controlled fixtures for the shared
supply-chain runner, installer, exact version checks, policy validation, and secondary dependency paths.
Consumer pre-flight targets run their own unit tests and configured dependency audits.

## Adoption status

To compare each consumer's lock revision with the source `HEAD` and list changed and unadopted artifacts, run:

```bash
make adoption-status CONSUMERS="../consumer-a ../consumer-b"
```

The report requires explicit consumer paths. It reads only locks and local Git history. It never changes a
consumer or scans neighboring directories.

## Tool updates

The root `tools.toml` catalogs shared engineering tools and this repository's validation tools. CI reads its
pins through the shared version scripts, and `make check` verifies that matching pre-commit pins stay aligned.

To find cataloged tool pins whose upstream has a newer release, run:

```bash
make check-tool-updates
```

`make outdated` is an alias. Each `tools.toml` entry declares:

- `releases`: the release source. `make check` verifies that every entry has this field. Scoped npm packages
  use `npm:@scope/name`, as in the Mermaid lint entry.
- `kind`: `"python"` or `"tool"`, which selects the cooldown independently of the release source. Native
  tools such as prek, ruff, and uv are `tool` even when distributed through PyPI.

### Cooldowns

- Python packages use 7 days.
- uv uses 7 days because its pin updates also change consumer Docker images.
- Other tools use 3 days.

To override both cooldown defaults, set `COOLDOWN_DAYS`.

Rust toolchain versions are exempt from release-age cooldowns. Consumers keep exact compiler pins in
`rust-toolchain.toml` and may adopt stable releases immediately. Cargo-installed tools remain subject to
the tooling cooldown. Registry dependencies in `Cargo.lock` remain subject to the separate
[Cargo dependency cooldown](cargo-cooldown.md).

### Read the report

The report lists each pin with its kind, latest release, release UTC timestamp, and age. When the latest
release is still within its cooldown, subsequent rows list each newer release between the pin and the latest
release.

A flag after the age marks each row that needs attention:

| Flag            | Row                    | Condition                                                                                    |
| --------------- | ---------------------- | -------------------------------------------------------------------------------------------- |
| `** RECENT`     | Pin                    | The latest release differs from the pin and is within the cooldown                           |
| `** UPGRADABLE` | Pin or a newer release | The release is newer than the pin and past the cooldown                                      |
| `** OUTDATED`   | Pin                    | The latest release differs from the pin, is past the cooldown, and is not newer than the pin |

A pin row has no flag when its upgrade-target lookup fails. The summary lists the failed lookup.

In a terminal, colors show each release's flag and age unless `NO_COLOR` is set:

- Green: flagged `** UPGRADABLE`.
- Red: less than a day old.
- Orange: at least a day old and still within the cooldown.
- Uncolored: older releases.

The summary sorts each pin that differs from its latest release into one group:

| Group         | Condition                                                              | Fails the check |
| ------------- | ---------------------------------------------------------------------- | --------------- |
| Upgradable    | A release newer than the pin is past the cooldown                      | Yes             |
| Cooldown hold | The latest release is within the cooldown, and no newer one is past it | No              |
| Pin mismatch  | The latest release is past the cooldown but not newer than the pin     | Yes             |

An upgradable pin's target is the **newest release past the cooldown**. This target can be older than the
latest release. Invalid catalog entries and failed release or upgrade-target lookups also fail the check.

### Update a pin

Update a pin here first. Consumers adopt the reviewed commit.

1. Update the shared version once, in `tools.toml` and each matching pre-commit pin.
1. Validate its release and command-line compatibility.
1. Run `make pre-flight`.
1. Commit the reviewed candidate.

Consumers then [update their vendored artifacts and lock](consumer-adoption.md#update-an-existing-adoption)
to that exact commit.

## CI validation

CI runs on Linux and macOS, the supported development and validation platforms for this repository. Shared
scripts remain portable for downstream use on Linux, macOS, and Windows through Git Bash or MSYS2. This
repository does not validate Windows development.

- Linux and macOS run the functional checks, repository tests, and tool catalog validation against its
  pre-commit and workflow consumers.
- Linux also runs the shell, Python, YAML, Markdown, and TOML linters and the GitHub Action pin check.
