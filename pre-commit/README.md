# Pre-commit Definitions

Each YAML file in this directory contains a sequence of complete pre-commit repository entries for the managed
regions of a consumer's `repos` list. These files are not standalone `.pre-commit-config.yaml` files.

Pre-commit and prek cannot include repository entries from another file, so consumer adoption copies selected
definitions into clearly marked managed regions. See the
[consumer adoption guide](../docs/consumer-adoption.md) for the complete procedure: profile selection, the
[region layout](../docs/consumer-adoption.md#choose-a-pre-commit-layout), rendering, staged checks, and
conflict handling.

Keep these contracts when you change a definition:

- **Fixed targets**: Do not change the manifest targets for definition fragments, the sync checker, or the
  managed-section command. The fragments and commands refer to those paths directly.
- **Unconditional checks**: The sync check and managed-section check are unconditional local hooks. Keep
  `always_run: true` and `pass_filenames: false` on both so lock-only changes, deletions, and renamed managed
  files cannot bypass them. During pre-commit, the managed-section check compares staged content.
- **Pins**: Each definition records its rendered hook revision or managed dependency pin. The root
  `tools.toml` remains the version source of truth, and the tool-pin check rejects drift.
