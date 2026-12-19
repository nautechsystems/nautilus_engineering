# Nautilus Engineering

Nautilus Engineering provides shared engineering standards, lint configurations, pre-commit definitions, and
repository checks for Nautilus projects. Consumer repositories vendor selected files at a pinned commit. They
review each update locally and keep their own project policy.

## How shared changes reach a repository

1. Maintainers commit and test a shared change here.
1. A consumer vendors selected artifacts from that exact commit.
1. The sync command records the source revision, manifest hash, target paths, file hashes, and executable
   modes in `.nautilus-engineering.lock`.
1. The consumer reviews and tests the adoption as a normal repository change.

A commit here never changes a consumer by itself. Updates stay reproducible, and each repository adopts them
on its own schedule.

## Repository map

| Path          | Contents                                                                                     |
| ------------- | -------------------------------------------------------------------------------------------- |
| `standards/`  | Written standards for Markdown and shell scripts                                             |
| `config/`     | Authoritative baselines for markdownlint, rustfmt, yamllint, Prettier, and npm-check-updates |
| `tombi.toml`  | Shared TOML formatting policy and repository configuration for Tombi                         |
| `pre-commit/` | Authoritative hook definitions rendered into managed consumer sections                       |
| `scripts/`    | Portable checks, Python formatting, version readers, installers, and dependency update tools |
| `scripts/ci/` | CI tool installation, lint commands, and companion tests                                     |
| `sync/`       | The artifact catalog, vendoring command, checker, and section renderer                       |
| `docs/`       | Adoption, cooldown, supply-chain security, and maintainer guides                             |
| `tests/`      | Focused tests for shared behavior                                                            |

## Documentation

- [Consumer adoption](docs/consumer-adoption.md): select profiles, make a first adoption,
  update an existing lock, and integrate the managed pre-commit section. It includes a phased path
  for established repositories, where local hooks and target paths must remain intact.
- [Cargo dependency cooldown](docs/cargo-cooldown.md): gate each command that can compile Rust on the
  release age of resolved registry dependencies.
- [Supply-chain security](docs/supply-chain-security.md): the shared scanner catalog,
  typed audit policy, installation path, and local and CI wiring for dependency security checks.
- [Maintainer guide](docs/maintaining.md): local validation, adoption status, tool updates, and CI for this
  repository.
- [Markdown standard](standards/markdown.md): Markdown syntax and formatting.
- [Shell standard](standards/shell.md): shell selection, portability, failure handling, formatting, and testing.
- [Pre-commit definitions](pre-commit/README.md): the contracts that each shared hook definition keeps.

## Ownership boundaries

Shared files define behavior that should stay consistent across projects. They provide a baseline rather
than a complete repository policy.

**Shared**:

- The root `tools.toml` owns pins for tools used by multiple Nautilus repositories, including Cargo Binstall,
  Cargo Fuzz, Cargo Hack, and Cargo Machete. Consumers vendor it to `.nautilus-engineering/tools.toml`.
- Shared Prettier and npm-check-updates configurations define formatting and release-age policy.
- Optional hook profiles cover spelling, secrets, commit messages, Dockerfiles, and Mermaid diagrams.

**Consumer**:

- Consumer `tools.toml` and Cargo metadata own pins for tools used by only that repository.
- JavaScript manifests and lockfiles own npm tool versions.
- Consumer `rust-toolchain.toml` files keep independent compiler pins.
- Repository-specific pre-commit hooks, exclusions, and top-level settings remain outside the
  managed sections.
- Makefiles and workflows remain local and call shared scripts where the behavior is reusable.
- Advisory exceptions, generated-file rules, release jobs, and deployment policy remain local.

## Maintainer checks

Run the complete local CI-readiness gate:

```bash
make pre-flight
```

To run only syntax checks, tool-pin validation, and repository tests, use `make check`. See the
[maintainer guide](docs/maintaining.md) for file selection, adoption status, tool updates, and CI.

## License

This repository is licensed under the GNU Lesser General Public License v3.0 or later. See
[`LICENSE`](LICENSE).
