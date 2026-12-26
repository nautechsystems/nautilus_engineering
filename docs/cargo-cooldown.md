# Gate Rust Compilation on Dependency Cooldown

Each consumer must run the full cooldown check before each entry point that can compile Rust. This ordering
checks resolved registry versions before dependency build scripts or procedural macros can execute. Vendoring
the script alone does not enforce this policy.

Cooldown reduces exposure to newly published malicious registry releases. It does not certify
older releases, sandbox build scripts, or vet Git and local path dependencies.

The check can verify publication dates only for crates.io packages. A version from another registry source
always fails: the diff-based check fails when a change introduces it, and the full check fails while a
lockfile resolves it.

## Before you start

- Vendor the `cargo-cooldown-check` artifact, which installs `scripts/check-cargo-cooldown.sh`. The
  [`cargo` profile](consumer-adoption.md#cargo-tools) includes it.
- Install curl and jq alongside Git and Bash.
- Set `days` in the consumer's `Cargo.toml` under `[workspace.metadata.cooldown]` to an integer in [1, 365].
  Alternatively, pass `--days` with that value.

## Run the gate

Run the gate from the consumer root:

```bash
bash scripts/check-cargo-cooldown.sh --all --cache target/.cargo-cooldown.json
```

The full check covers each tracked `Cargo.lock`, including versions already committed or pulled from another
branch. Without a configured trusted base, the full check needs no Git comparison base or full checkout
history.

Keep the diff-based mode for dependency-update and pre-commit feedback. **An empty diff does not prove** that
resolved dependencies satisfy the cooldown. Register the pre-commit hook with the id `cargo-cooldown`, because
the check's lookup-failure hint names `SKIP=cargo-cooldown` as the bypass.

## Allow a fresh version

To accept a version inside the cooldown, list the crate and its exact version in the root `Cargo.toml`:

```toml
[workspace.metadata.cooldown.allow]
serde = "1.0.228"
```

The entry applies only when a cargo-vet audit covers that exact version, as `version = "1.0.228"` or as the
target of a `delta`. Without that audit, the allowed version fails the gate. The check reads
`.supply-chain/audits.toml` or `supply-chain/audits.toml`. Pass `--audits` to use another path.

## Wire the gate

Wire the gate into each command that can compile Rust, including direct CI commands and source-install paths.
Cover build, check, lint, test, documentation, benchmark, stub-generation, and code-generation commands that
can compile Rust. Enforce these requirements in the consumer:

- Each compilation command waits for a successful gate, including under parallel task execution. A gate listed
  beside another compilation prerequisite does not establish that ordering.
- Compilation uses `--locked`, or an equivalent tool-enforced constraint, so Cargo cannot resolve unchecked
  replacements. Keep manifests and lockfiles unchanged between the check and compilation.
- A rejected gate produces no compilation invocations. Test this with mocked build commands under parallel
  execution. Also verify that an accepted gate allows compilation.
- External tool installations with separate lockfiles need their own checks. A repository-lockfile check does
  not cover those dependencies or intercept arbitrary direct Cargo invocations.

## Cache full checks

The cache records only successful full checks. If the lockfiles, policy, audits, database, script, and
trusted-base content are all unchanged, the check returns early without registry requests. A change to any
input requires another full check.

Keep the cache as local verification state. **Never restore it from an untrusted source**.

## Commit the publication-date database

Commit the cooldown database (`.supply-chain/crate-dates.json`) beside the audits. Registry publication dates
are immutable, so the full check trusts recorded entries offline without registry requests. The committed
database is the trust anchor for those dates.

Against a comparison base, the check re-verifies added entries against crates.io based on what
the base holds at the same path:

- **Base has the database**: each added entry, including a database-only addition.
- **Base lacks the database**: only versions that the same diff introduces in a lockfile. The database is a
  **seed**, as in its first commit or a move between supported paths. Review a seed because the offline gate
  trusts it.

A recorded date that disagrees with the registry fails the gate.

The dependency-update transaction records dates for each change it accepts. It ends with a check of each
resolved registry version in the lockfiles it updates, so a version that already violated the cooldown when
it was committed also fails the update. That final check differs from the compilation gate:

- It does not re-verify database entries against a trusted base.
- With `--lock`, it covers only the selected lockfiles.

After any manual lockfile edit, run `bash scripts/check-cargo-cooldown.sh --update-db` to reconcile the
database. The command also removes entries that no tracked lock resolves.

## Set a trusted base

Without a trusted base, a branch can add a backdated entry beside the version it introduces. The offline full
check trusts that entry. To close that gap, set `trusted-base` in `[workspace.metadata.cooldown]` to a
revision whose database you trust, such as `origin/develop`.

The full check then re-verifies against crates.io each database entry that the trusted base lacks.
When the trusted base has no database, the seed rule applies: only entries for versions that its
lockfiles did not resolve are re-verified.

The check caches the successful result, so registry requests repeat only when the branch or the trusted base
changes.

- **Unresolved revision**: A checkout that cannot resolve the trusted base fails the gate, except for the
  shallow-checkout case below.
- **Shallow checkout**: If the configured trusted base is missing, the check trusts recorded dates instead.
  Keep a full-history job, such as pre-commit, that runs the check against the trusted base.
- **Explicit override**: `--base` overrides the setting and must resolve, including in a shallow checkout.
