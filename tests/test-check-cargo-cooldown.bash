#!/usr/bin/env bash
set -euo pipefail

# Companion test for scripts/check-cargo-cooldown.sh.
#
# Builds a throwaway Git repository per case, then drives the script with a fake
# crates.io on PATH so no case needs network access. One case swaps in a BSD
# style `date` that rejects GNU `-d` to prove the timestamp fallback works on
# macOS.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
CHECK_SCRIPT_SOURCE="${REPO_ROOT}/scripts/check-cargo-cooldown.sh"
REAL_DATE="$(command -v date)"
REAL_COMM="$(command -v comm)"

for required in git awk jq curl date grep comm; do
  command -v "$required" > /dev/null || {
    echo "Required test command not on PATH: $required" >&2
    exit 1
  }
done

if [[ $("$REAL_DATE" -u -d "1970-01-01T00:00:01Z" +%s 2> /dev/null) == "1" ]]; then
  REAL_DATE_KIND=gnu
else
  REAL_DATE_KIND=bsd
fi

test_root="$(mktemp -d "${TMPDIR:-/tmp}/nautilus-cooldown-test.XXXXXX")"
trap 'rm -rf "$test_root"' EXIT

fake_bin="${test_root}/bin"
curl_only_bin="${test_root}/bin-curl-only"
mkdir -p "$fake_bin" "$curl_only_bin"

cat > "${fake_bin}/curl" << 'FAKE_CURL'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "${FAKE_CURL_LOG:-/dev/null}"
url=""
for arg in "$@"; do
  case "$arg" in
    https://*) url="$arg" ;;
  esac
done
crate="${url%/*}"
crate="${crate##*/}"
version="${url##*/}"
line="$(grep -E "^${crate} ${version} " "$FAKE_CRATES_FIXTURE" 2> /dev/null || true)"
if [[ -z "$line" ]]; then
  echo "curl: (22) The requested URL returned error: 429" >&2
  exit 22
fi
printf '{"version":{"created_at":"%s"}}\n' "$(printf '%s' "$line" | awk '{print $3}')"
FAKE_CURL
chmod +x "${fake_bin}/curl"

cat > "${fake_bin}/cargo" << 'FAKE_CARGO'
#!/usr/bin/env bash
set -u

printf '%s\n' "$*" >> "${FAKE_CARGO_LOG:-/dev/null}"

command_name=${1:-}
shift || true
case "$command_name" in
  update)
    manifest="Cargo.toml"
    package=""
    precise=""
    offline=false
    while (($# > 0)); do
      case "$1" in
        --offline)
          offline=true
          shift
          ;;
        --manifest-path)
          manifest=$2
          shift 2
          ;;
        -p)
          package=$2
          shift 2
          ;;
        --precise)
          precise=$2
          shift 2
          ;;
        *) shift ;;
      esac
    done
    if [[ -z "$package" || -z "$precise" ]]; then
      echo "fake cargo update requires -p and --precise" >&2
      exit 2
    fi
    if [[ "${FAKE_CARGO_FAIL_PACKAGE:-}" == "$package" ]]; then
      exit 1
    fi
    if [[ "$offline" == true &&
      "${FAKE_CARGO_FAIL_OFFLINE_PACKAGE:-}" == "$package" ]]; then
      exit 1
    fi
    crate=${package%@*}
    current=${package##*@}
    lock="$(dirname "$manifest")/Cargo.lock"
    tmp="${lock}.tmp"
    if ! awk -v crate="$crate" -v current="$current" -v precise="$precise" '
      { sub(/\r$/, "") }
      /^\[\[package\]\]/ { name="" }
      /^name = "/ {
        name=$0
        sub(/^name = "/, "", name)
        sub(/"$/, "", name)
      }
      /^version = "/ && name == crate {
        version=$0
        sub(/^version = "/, "", version)
        sub(/"$/, "", version)
        if (version == current) {
          print "version = \"" precise "\""
          changed=1
          next
        }
      }
      { print }
      END { if (!changed) exit 3 }
    ' "$lock" > "$tmp"; then
      rm -f "$tmp"
      exit 1
    fi
    mv "$tmp" "$lock"
    ;;
  metadata)
    if [[ " $* " == *" --no-deps "* ]]; then
      echo "metadata validation must include dependencies" >&2
      exit 1
    fi
    if [[ "${FAKE_CARGO_METADATA_FAIL:-0}" == "1" ]]; then
      exit 1
    fi
    ;;
  *)
    echo "unexpected fake cargo command: $command_name" >&2
    exit 2
    ;;
esac
FAKE_CARGO
chmod +x "${fake_bin}/cargo"

# BSD style date: rejects GNU `-d`, serves `-r` and `-j -u -f` via the real date.
cat > "${fake_bin}/date" << 'FAKE_DATE'
#!/usr/bin/env bash
set -u
case " $* " in
  *" -d "*)
    echo "date: illegal option -- d" >&2
    exit 1
    ;;
esac
if [[ "${1:-}" == "-u" && "${2:-}" == "-r" ]]; then
  if [[ "$REAL_DATE_KIND" == gnu ]]; then
    exec "$REAL_DATE" -u -d "@$3" "$4"
  fi
  exec "$REAL_DATE" "$@"
fi
if [[ "${1:-}" == "-j" && "${2:-}" == "-u" && "${3:-}" == "-f" ]]; then
  if [[ "$REAL_DATE_KIND" == gnu ]]; then
    exec "$REAL_DATE" -u -d "$5" "$6"
  fi
  exec "$REAL_DATE" "$@"
fi
exec "$REAL_DATE" "$@"
FAKE_DATE
chmod +x "${fake_bin}/date"

cat > "${fake_bin}/comm" << 'FAKE_COMM'
#!/usr/bin/env bash
if [[ "${LC_ALL:-}" != C ]]; then
  echo "comm did not receive LC_ALL=C" >&2
  exit 9
fi
exec "$REAL_COMM" "$@"
FAKE_COMM
chmod +x "${fake_bin}/comm"

cp "${fake_bin}/curl" "${fake_bin}/cargo" "${fake_bin}/comm" "$curl_only_bin"

fixture="${test_root}/crates.txt"
cargo_log="${test_root}/cargo.log"
curl_log="${test_root}/curl.log"
export FAKE_CRATES_FIXTURE="$fixture"
export FAKE_CARGO_LOG="$cargo_log"
export FAKE_CURL_LOG="$curl_log"
export REAL_DATE
export REAL_DATE_KIND
export REAL_COMM

# Test controls must not inherit state from a developer's shell
unset CHANGED_BASE_SHA CI
unset FAKE_CARGO_FAIL_PACKAGE FAKE_CARGO_FAIL_OFFLINE_PACKAGE FAKE_CARGO_METADATA_FAIL

fresh_date="$("$REAL_DATE" -u +%Y-%m-%dT%H:%M:%SZ)"
old_date="2020-01-01T00:00:00Z"

failures=0

# Write a Cargo.lock holding one dependency package plus one workspace member.
write_lock() {
  local dependency_crate=$1 dependency_version=$2 workspace_version=$3
  local package_source=${4:-registry+https://github.com/rust-lang/crates.io-index}
  local package_checksum=${5-0000000000000000000000000000000000000000000000000000000000000000}
  cat > "${repo}/Cargo.lock" << LOCK
version = 4

[[package]]
name = "nautilus-core"
version = "${workspace_version}"
dependencies = [
 "${dependency_crate}",
]

[[package]]
name = "${dependency_crate}"
version = "${dependency_version}"
source = "${package_source}"
LOCK
  if [[ -n "$package_checksum" ]]; then
    printf 'checksum = "%s"\n' "$package_checksum" >> "${repo}/Cargo.lock"
  fi
}

write_cargo_toml() {
  local allow_block=${1:-} trusted_base=${2:-}
  {
    printf '[workspace]\nmembers = []\n\n'
    printf '[workspace.metadata.cooldown]\ndays = 3\n'
    if [[ -n "$trusted_base" ]]; then
      printf 'trusted-base = "%s"\n' "$trusted_base"
    fi
    if [[ -n "$allow_block" ]]; then
      printf '\n[workspace.metadata.cooldown.allow]\n%s\n' "$allow_block"
    fi
  } > "${repo}/Cargo.toml"
}

write_audits() {
  local body=${1:-}
  mkdir -p "${repo}/.supply-chain"
  printf '%s\n' "$body" > "${repo}/.supply-chain/audits.toml"
}

write_db() {
  mkdir -p "${repo}/.supply-chain"
  printf '%s\n' "$@" | jq -Rn '
    [inputs | select(length > 0)] |
    map(split("|")) |
    map({key: (.[0] + "@" + .[1]), value: {published: .[2], verified_at: "2020-01-02T03:04:05Z"}}) |
    from_entries |
    {schema: 1, entries: .}
  ' | jq -S . > "${repo}/.supply-chain/crate-dates.json"
}

commit_db() {
  git -C "$repo" add .supply-chain/crate-dates.json
  git -C "$repo" commit --quiet -m "record publication dates"
}

# Fresh repo with a committed baseline lock, so `git diff HEAD` sees the change.
setup_repo() {
  repo="${test_root}/repo-${1}"
  mkdir -p "$repo/scripts"
  cp "$CHECK_SCRIPT_SOURCE" "$repo/scripts/check-cargo-cooldown.sh"
  git -C "$repo" init --quiet
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name "Test"
  # Contributors sign commits, and a throwaway repo has no usable key.
  git -C "$repo" config commit.gpgsign false
  write_cargo_toml
  write_audits ""
  write_lock "serde" "1.0.0" "0.1.0"
  git -C "$repo" add -A
  git -C "$repo" commit --quiet -m baseline
}

# Only the BSD case shadows `date`, so every other case exercises the GNU branch
# that CI and most contributors actually take.
run_check() {
  local bin_path="$fake_bin"
  local run_dir=${CHECK_CWD:-$repo}
  local script_path=${CHECK_SCRIPT_PATH:-${repo}/scripts/check-cargo-cooldown.sh}
  if [[ "${USE_BSD_DATE:-0}" != "1" ]]; then
    bin_path="$curl_only_bin"
  fi
  (cd "$run_dir" &&
    PATH="${bin_path}:${PATH}" bash "$script_path" "$@" 2>&1)
}

expect() {
  local label=$1 expected_status=$2 expected_text=$3
  shift 3
  local actual_status=0
  local output=""
  # Keep the `||` outside the substitution so the status lands in this scope.
  output="$(run_check "$@")" || actual_status=$?
  if [[ "$actual_status" != "$expected_status" ]]; then
    printf 'FAIL %s: expected exit %s, was %s\n%s\n' \
      "$label" "$expected_status" "$actual_status" "$output" >&2
    failures=$((failures + 1))
    return
  fi
  if [[ "$output" != *"$expected_text"* ]]; then
    printf 'FAIL %s: expected output to contain %s\n%s\n' \
      "$label" "$expected_text" "$output" >&2
    failures=$((failures + 1))
    return
  fi
  printf 'ok   %s\n' "$label"
}

# A workspace-wide version bump must not be treated as a cooldown event; those
# packages have no crates.io release and every lookup would fail.
setup_repo workspace-bump
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
write_lock "serde" "1.0.0" "0.2.0"
expect "workspace version bump is ignored" 0 "No new registry crate versions"

setup_repo workspace-multi-hunk
cat > "${repo}/Cargo.lock" << 'LOCK'
version = 4

[[package]]
name = "serde"
version = "1.0.0"
dependencies = [
 "dependency-a",
 "dependency-b",
 "dependency-c",
 "dependency-d",
 "serde",
]

[[package]]
name = "serde"
version = "1.1.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "0000000000000000000000000000000000000000000000000000000000000000"
dependencies = [
 "old-child",
]
LOCK
git -C "$repo" add Cargo.lock
git -C "$repo" commit --quiet --amend --no-edit
sed -i.bak \
  -e 's/version = "1.0.0"/version = "1.1.0"/' \
  -e 's/"old-child"/"new-child"/' "${repo}/Cargo.lock"
rm "${repo}/Cargo.lock.bak"
: > "$fixture"
expect "multi-hunk workspace state does not create a registry identity" 0 \
  "No new registry crate versions"

setup_repo old-crate
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
: > "$curl_log"
write_lock "serde" "1.1.0" "0.1.0"
expect "crate older than the window passes" 0 "are at least 3 days old"
CHECK_CWD="$test_root" expect "script resolves the consumer root from its own path" 0 \
  "are at least 3 days old"
CHECK_CWD="${repo}/scripts" CHECK_SCRIPT_PATH="../scripts/check-cargo-cooldown.sh" \
  expect "relative invocation resolves its help source" 0 \
  "Flag registry crate versions introduced by a Cargo.lock diff" --help
if grep -Fq -- '--retry 3 --retry-all-errors --retry-max-time 60 --max-time 15' "$curl_log"; then
  printf 'ok   crates.io lookups use bounded retries\n'
else
  printf 'FAIL crates.io lookup omitted bounded retries\n' >&2
  failures=$((failures + 1))
fi

setup_repo fresh-crate
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
expect "fresh crate without an allow entry fails" 1 "within the 3-day cooldown"
if grep -Fq 'version = "1.1.0"' "${repo}/Cargo.lock"; then
  printf 'ok   default cooldown gate leaves the lock unchanged\n'
else
  printf 'FAIL default cooldown gate changed the lock\n' >&2
  failures=$((failures + 1))
fi

: > "$cargo_log"
CHECK_CWD="${repo}/scripts" CHECK_SCRIPT_PATH="../scripts/check-cargo-cooldown.sh" \
  expect "fix restores the prior version through Cargo" 0 \
  "serde 1.1.0 -> 1.0.0 (Cargo.lock)" --fix
if grep -Fq 'version = "1.0.0"' "${repo}/Cargo.lock" &&
  grep -Fq 'update --offline --manifest-path Cargo.toml -p serde@1.1.0 --precise 1.0.0' "$cargo_log"; then
  printf 'ok   fix uses an offline package-qualified precise Cargo update\n'
else
  printf 'FAIL fix did not restore the lock through the expected Cargo command\n' >&2
  failures=$((failures + 1))
fi

setup_repo registry-source-transition
write_lock "serde" "1.1.0" "0.1.0" \
  "git+https://github.com/serde-rs/serde?rev=test#0000000000000000000000000000000000000000" ""
git -C "$repo" add Cargo.lock
git -C "$repo" commit --quiet --amend --no-edit
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
expect "same-version registry source transition is checked" 1 "within the 3-day cooldown"

setup_repo registry-name-transition
write_lock "old-crate" "1.1.0" "0.1.0"
git -C "$repo" add Cargo.lock
git -C "$repo" commit --quiet --amend --no-edit
printf 'new-crate 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "new-crate" "1.1.0" "0.1.0"
expect "same-version registry package replacement is checked" 1 "within the 3-day cooldown"

setup_repo zero-diff-context
git -C "$repo" config diff.context 0
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
expect "configured zero diff context cannot hide a fresh crate" 1 "within the 3-day cooldown"

setup_repo diff-options-environment
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
GIT_DIFF_OPTS=--unified=0 expect "GIT_DIFF_OPTS cannot hide a fresh crate" 1 \
  "- serde 1.1.0 (published ${fresh_date})"

# An untracked lockfile has no diff against the base, so the diff check treats
# every version it resolves as new.
setup_repo untracked-lock
printf 'rand 0.9.0 %s\n' "$fresh_date" > "$fixture"
mkdir -p "${repo}/tools"
git -C "$repo" mv Cargo.lock tools/Cargo.lock
git -C "$repo" commit --quiet -m "move the tracked lock"
write_lock "rand" "0.9.0" "0.1.0"
expect "untracked lock selected for a diff check is fully checked" 1 \
  "- rand 0.9.0 (published ${fresh_date})" --lock Cargo.lock

# Git for Windows checks out CRLF lockfiles when core.autocrlf is enabled.
setup_repo crlf-lock
git -C "$repo" config core.autocrlf true
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
awk '{ printf "%s\r\n", $0 }' "${repo}/Cargo.lock" > "${repo}/Cargo.lock.crlf"
mv "${repo}/Cargo.lock.crlf" "${repo}/Cargo.lock"
expect "CRLF working lock cannot hide a fresh crate" 1 "- serde 1.1.0 (published ${fresh_date})"
expect "full check reads a CRLF working lock" 1 "- serde 1.1.0 (published ${fresh_date})" --all
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
expect "full check accepts an old crate in a CRLF working lock" 0 \
  "OK: all 1 bumped crate(s) are at least 3 days old." --all

setup_repo alternate-registry
: > "$fixture"
write_lock "serde" "1.1.0" "0.1.0" "registry+https://packages.example.invalid/index" ""
expect "alternate registry versions fail closed" 1 "unsupported registry sources"

# Cargo records an alternate sparse registry without the `registry+` prefix.
setup_repo alternate-sparse-registry
: > "$fixture"
write_lock "serde" "1.1.0" "0.1.0" "sparse+https://packages.example.invalid/index/" ""
expect "alternate sparse registry versions fail closed" 1 \
  "serde 1.1.0 in Cargo.lock: sparse+https://packages.example.invalid/index/"
expect "full check rejects an alternate sparse registry version" 1 \
  "serde 1.1.0 in Cargo.lock: sparse+https://packages.example.invalid/index/" --all

setup_repo crates-io-sparse-index
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0" "sparse+https://index.crates.io/" ""
expect "crates.io sparse index versions are checked" 1 "- serde 1.1.0 (published ${fresh_date})"

setup_repo duplicate-registry-identity
write_lock "serde" "1.1.0" "0.1.0" "registry+https://packages.example.invalid/index" ""
git -C "$repo" add Cargo.lock
git -C "$repo" commit --quiet --amend --no-edit
cat >> "${repo}/Cargo.lock" << 'LOCK'

[[package]]
name = "serde"
version = "1.1.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "1111111111111111111111111111111111111111111111111111111111111111"
LOCK
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
expect "new crates.io identity ignores unchanged alternate source" 0 "are at least 3 days old"

setup_repo ci-base
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
git -C "$repo" add Cargo.lock
git -C "$repo" commit --quiet -m "update dependency"
status=0
output="$(CHANGED_BASE_SHA=HEAD^ run_check)" || status=$?
if [[ "$status" == 1 && "$output" == *"within the 3-day cooldown"* ]]; then
  printf 'ok   CI base detects a committed fresh crate\n'
else
  printf 'FAIL CI base handling: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

status=0
output="$(CHANGED_BASE_SHA=0000000000000000000000000000000000000000 run_check)" || status=$?
if [[ "$status" == 2 && "$output" == *"Could not resolve a trustworthy CI comparison base"* ]]; then
  printf 'ok   CI branch-creation sentinel fails closed without origin\n'
else
  printf 'FAIL CI sentinel handling: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

status=0
output="$(CHANGED_BASE_SHA=1111111111111111111111111111111111111111 run_check)" || status=$?
if [[ "$status" == 2 && "$output" == *"Could not resolve a trustworthy CI comparison base"* ]]; then
  printf 'ok   unreachable CI base fails closed without origin\n'
else
  printf 'FAIL unreachable CI base handling: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

status=0
output="$(CHANGED_BASE_SHA=0000000000000000000000000000000000000000 \
  run_check --base HEAD)" || status=$?
if [[ "$status" == 0 && "$output" == *"No new registry crate versions vs HEAD"* ]]; then
  printf 'ok   explicit base overrides the CI comparison base\n'
else
  printf 'FAIL explicit base override: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo ci-remote-base
remote="${test_root}/ci-remote-base.git"
git init --bare --quiet "$remote"
git --git-dir="$remote" symbolic-ref HEAD refs/heads/dev
git -C "$repo" remote add origin "$remote"
git -C "$repo" push --quiet -u origin HEAD:dev
git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
git -C "$repo" add Cargo.lock
git -C "$repo" commit --quiet -m "update dependency"
printf 'unrelated\n' > "${repo}/note.txt"
git -C "$repo" add note.txt
git -C "$repo" commit --quiet -m "add note"
status=0
output="$(CHANGED_BASE_SHA=0000000000000000000000000000000000000000 run_check)" || status=$?
if [[ "$status" == 1 && "$output" == *"within the 3-day cooldown"* ]]; then
  printf 'ok   CI sentinel uses the live dev merge base across multiple commits\n'
else
  printf 'FAIL CI dev-base handling: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo offline-fallback
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
: > "$cargo_log"
FAKE_CARGO_FAIL_OFFLINE_PACKAGE=serde@1.1.0 expect \
  "fix retries online when the offline pass cannot progress" 0 \
  "retrying 1 remaining rollback(s) with network access" --fix
if grep -Fq 'update --offline --manifest-path Cargo.toml -p serde@1.1.0 --precise 1.0.0' \
  "$cargo_log" &&
  grep -Fq 'update --manifest-path Cargo.toml -p serde@1.1.0 --precise 1.0.0' \
    "$cargo_log"; then
  printf 'ok   fix falls back to a network-capable precise Cargo update\n'
else
  printf 'FAIL fix did not retry the offline rollback with network access\n' >&2
  failures=$((failures + 1))
fi

# The update wrapper's snapshot is the rollback baseline for changes made by
# the current update, preserving older staged lockfile work.
setup_repo snapshot-prior
printf 'serde 1.0.5 %s\nserde 1.1.0 %s\n' "$old_date" "$fresh_date" > "$fixture"
write_lock "serde" "1.0.5" "0.1.0"
mkdir -p "${repo}/snapshot"
cp "${repo}/Cargo.lock" "${repo}/snapshot/Cargo.lock"
write_lock "serde" "1.1.0" "0.1.0"
: > "$cargo_log"
expect "fix prefers the pre-update snapshot version" 0 \
  "serde 1.1.0 -> 1.0.5 (Cargo.lock)" --fix --snapshot-dir snapshot

setup_repo snapshot-crlf
printf 'serde 1.0.5 %s\nserde 1.1.0 %s\n' "$old_date" "$fresh_date" > "$fixture"
write_lock "serde" "1.0.5" "0.1.0"
mkdir -p "${repo}/snapshot"
cp "${repo}/Cargo.lock" "${repo}/snapshot/Cargo.lock"
write_lock "serde" "1.1.0" "0.1.0"
awk '{ printf "%s\r\n", $0 }' "${repo}/Cargo.lock" > "${repo}/Cargo.lock.crlf"
mv "${repo}/Cargo.lock.crlf" "${repo}/Cargo.lock"
: > "$cargo_log"
expect "fix compares a CRLF working lock with its LF snapshot" 0 \
  "serde 1.1.0 -> 1.0.5 (Cargo.lock)" --fix --snapshot-dir snapshot

# A fresh violation already present in the snapshot still falls back to the
# committed prior version rather than accepting the violation unchanged.
setup_repo snapshot-existing-fresh
printf 'serde 1.0.5 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.0.5" "0.1.0"
mkdir -p "${repo}/snapshot"
cp "${repo}/Cargo.lock" "${repo}/snapshot/Cargo.lock"
: > "$cargo_log"
expect "fix repairs a fresh version already present in the snapshot" 0 \
  "serde 1.0.5 -> 1.0.0 (Cargo.lock)" --fix --snapshot-dir snapshot

# Snapshot-relative candidates remain visible even when the update happens to
# return the lockfile to the exact version already committed at HEAD.
setup_repo snapshot-only-change
printf 'serde 1.0.0 %s\nserde 1.1.0 %s\n' "$old_date" "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
git -C "$repo" add Cargo.lock
git -C "$repo" commit --quiet --amend --no-edit
write_lock "serde" "1.0.0" "0.1.0"
mkdir -p "${repo}/snapshot"
cp "${repo}/Cargo.lock" "${repo}/snapshot/Cargo.lock"
write_lock "serde" "1.1.0" "0.1.0"
: > "$cargo_log"
expect "fix detects an update hidden by the HEAD comparison" 0 \
  "serde 1.1.0 -> 1.0.0 (Cargo.lock)" --fix --snapshot-dir snapshot

setup_repo snapshot-unreadable
printf 'serde 1.0.0 %s\nserde 1.1.0 %s\n' "$old_date" "$fresh_date" > "$fixture"
mkdir -p "${repo}/snapshot"
cp "${repo}/Cargo.lock" "${repo}/snapshot/Cargo.lock"
write_lock "serde" "1.1.0" "0.1.0"
chmod 000 "${repo}/snapshot/Cargo.lock"
# A superuser and Git Bash can still read the file, so the failure cannot occur there.
if [[ ! -r "${repo}/snapshot/Cargo.lock" ]]; then
  expect "fix stops when the snapshot cannot be read" 2 \
    "Could not compare Cargo.lock with its pre-update snapshot" --fix --snapshot-dir snapshot
fi

setup_repo fresh-allowed-no-audit
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_cargo_toml 'serde = "1.1.0"'
write_lock "serde" "1.1.0" "0.1.0"
expect "allowed crate without an audit fails" 1 "missing a cargo-vet audit"

setup_repo fresh-allowed-audited
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_cargo_toml 'serde = "1.1.0"'
write_audits '[[audits.serde]]
who = "Test <test@example.com>"
criteria = "safe-to-deploy"
delta = "1.0.0 -> 1.1.0"'
write_lock "serde" "1.1.0" "0.1.0"
expect "allowed crate with a delta audit passes" 0 "audited exception"

: > "$cargo_log"
expect "fix preserves an audited allow entry" 0 "No cooldown rollback required" --fix
if grep -Fq 'version = "1.1.0"' "${repo}/Cargo.lock" &&
  ! grep -q '^update ' "$cargo_log"; then
  printf 'ok   audited allow entry bypasses rollback\n'
else
  printf 'FAIL audited allow entry was unexpectedly rolled back\n' >&2
  failures=$((failures + 1))
fi

setup_repo fresh-allowed-full-audit
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_cargo_toml 'serde = "1.1.0"'
write_audits '[[audits.serde]]
who = "Test <test@example.com>"
criteria = "safe-to-deploy"
version = "1.1.0"'
write_lock "serde" "1.1.0" "0.1.0"
expect "allowed crate with a full-version audit passes" 0 "audited exception"

# An allow entry pinned to a different version must not carry the new one.
setup_repo allow-version-mismatch
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_cargo_toml 'serde = "1.0.9"'
write_audits '[[audits.serde]]
who = "Test <test@example.com>"
criteria = "safe-to-deploy"
delta = "1.0.0 -> 1.1.0"'
write_lock "serde" "1.1.0" "0.1.0"
expect "allow entry for another version does not apply" 1 "within the 3-day cooldown"

# A newly introduced transitive crate has no safe prior version to select
setup_repo new-transitive
printf 'serde 1.0.0 %s\nanyhow 2.0.0 %s\n' "$old_date" "$fresh_date" > "$fixture"
cat >> "${repo}/Cargo.lock" << 'LOCK'

[[package]]
name = "anyhow"
version = "2.0.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "1111111111111111111111111111111111111111111111111111111111111111"
LOCK
: > "$cargo_log"
expect "fix refuses a fresh crate without a prior version" 1 \
  "no prior version is present in the diff" --fix
if [[ ! -s "$cargo_log" ]]; then
  printf 'ok   ambiguous repair does not invoke Cargo\n'
else
  printf 'FAIL ambiguous repair invoked Cargo\n' >&2
  failures=$((failures + 1))
fi

setup_repo multiple-fresh-versions
printf 'serde 1.1.0 %s\nserde 1.2.0 %s\n' "$fresh_date" "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
cat >> "${repo}/Cargo.lock" << 'LOCK'

[[package]]
name = "serde"
version = "1.2.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "2222222222222222222222222222222222222222222222222222222222222222"
LOCK
: > "$cargo_log"
expect "fix refuses multiple fresh versions without unique pairing" 1 \
  "2 fresh versions have no unique rollback pairing" --fix
if [[ ! -s "$cargo_log" ]]; then
  printf 'ok   multi-version ambiguity does not invoke Cargo\n'
else
  printf 'FAIL multi-version ambiguity invoked Cargo\n' >&2
  failures=$((failures + 1))
fi

setup_repo cargo-failure
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
FAKE_CARGO_FAIL_PACKAGE=serde@1.1.0 expect "Cargo rollback failure remains fatal" 1 \
  "could not make progress on 1 cooldown rollback" --fix

# An unreachable registry must never pass silently.
setup_repo lookup-failure
: > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
expect "unreachable registry fails closed" 1 "could not be reached on crates.io"
expect "lookup preserves HTTP failure diagnostics" 1 \
  "curl: (22) The requested URL returned error: 429"
expect "lookup identifies the requested crate and URL" 1 \
  "Looking up serde 1.1.0: https://crates.io/api/v1/crates/serde/1.1.0"
expect "lookup summary includes curl exit status" 1 \
  "serde 1.1.0: registry request failed (curl exit 22, https://crates.io/api/v1/crates/serde/1.1.0)"
expect "diff check lookup failure names the hook bypass" 1 \
  "  Retry with the registry reachable, or use SKIP=cargo-cooldown to bypass the gate."
status=0
output="$(run_check --all)" || status=$?
if [[ "$status" == 1 && "$output" == *$'\n  Retry with the registry reachable.' &&
  "$output" != *"SKIP=cargo-cooldown"* ]]; then
  printf 'ok   full check lookup failure omits the hook bypass\n'
else
  printf 'FAIL full check lookup hint: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# The gate must work where GNU date is unavailable, as on macOS.
setup_repo bsd-date
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
USE_BSD_DATE=1 expect "BSD style date still evaluates the window" 1 "within the 3-day cooldown"

# A crate version present in two locks is reported once, not per lock.
setup_repo multi-lock
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
mkdir -p "${repo}/nested"
cp "${repo}/Cargo.lock" "${repo}/nested/Cargo.lock"
git -C "$repo" add nested/Cargo.lock
git -C "$repo" commit --quiet -m "add second lock"
write_lock "serde" "1.2.0" "0.1.0"
cp "${repo}/Cargo.lock" "${repo}/nested/Cargo.lock"
printf 'serde 1.2.0 %s\n' "$old_date" > "$fixture"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 && "$(grep -c '^serde ' <<< "$output")" == 1 ]]; then
  printf 'ok   discovered crate in two locks is checked once\n'
else
  printf 'FAIL crate in two locks: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# Fix mode maps each lock to the Cargo.toml beside it, including standalone
# fuzz workspaces outside the root workspace.
setup_repo multi-lock-fix
mkdir -p "${repo}/nested"
printf '[workspace]\nmembers = []\n' > "${repo}/nested/Cargo.toml"
cp "${repo}/Cargo.lock" "${repo}/nested/Cargo.lock"
git -C "$repo" add nested
git -C "$repo" commit --quiet -m "add standalone workspace"
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
cp "${repo}/Cargo.lock" "${repo}/nested/Cargo.lock"
: > "$cargo_log"
status=0
output="$(run_check --fix --lock Cargo.lock --lock nested/Cargo.lock)" || status=$?
if [[ "$status" == 0 && "$output" == *"Rolled back 2 fresh lockfile update(s)"* ]] &&
  grep -Fq -- '--manifest-path Cargo.toml' "$cargo_log" &&
  grep -Fq -- '--manifest-path nested/Cargo.toml' "$cargo_log"; then
  printf 'ok   fix updates root and standalone workspace locks\n'
else
  printf 'FAIL multi-lock fix: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo binary-attribute
printf 'Cargo.lock binary\n' > "${repo}/.gitattributes"
git -C "$repo" add .gitattributes
git -C "$repo" commit --quiet --amend --no-edit
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
expect "binary attributes cannot hide a fresh crate" 1 "within the 3-day cooldown"

setup_repo invalid-days
expect "zero-day window is rejected" 2 "Cooldown days must be an integer" --days 0
expect "empty explicit window is rejected" 2 "Cooldown days must be an integer" --days ""
expect "leading-zero window is rejected" 2 \
  "Cooldown days must be an integer from 1 to 365 without leading zeros, received: 010" --days 010
expect "oversized timeout is rejected" 2 "Request timeout must be an integer" --timeout 301
expect "leading-zero timeout is rejected" 2 \
  "Request timeout must be an integer from 1 to 300 without leading zeros, received: 08" --timeout 08
expect "missing option value is a usage error" 2 "--days requires a value
Usage: scripts/check-cargo-cooldown.sh" --days

setup_repo missing-days
printf '[workspace]\nmembers = []\n' > "${repo}/Cargo.toml"
expect "repository-local cooldown policy is required" 2 \
  "Cooldown days missing from [workspace.metadata.cooldown]"

setup_repo invalid-lock-path
expect "unsafe lock path is rejected" 2 "contains an unsafe component" --lock ../Cargo.lock
expect "duplicate lock path is rejected" 2 "supplied more than once" \
  --lock Cargo.lock --lock Cargo.lock

setup_repo ambiguous-audits
mkdir -p "${repo}/supply-chain"
: > "${repo}/supply-chain/audits.toml"
expect "ambiguous cargo-vet audit paths fail" 2 "Both supported cargo-vet audit paths exist"

setup_repo ci-missing-base
status=0
output=$(CI=true run_check) || status=$?
if [[ "$status" == 2 && "$output" == *"Could not resolve a trustworthy CI comparison base"* ]]; then
  printf 'ok   CI without a changed base fails closed\n'
else
  printf 'FAIL missing CI base: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo full-lock
printf 'serde 1.0.0 %s\n' "$fresh_date" > "$fixture"
CI=true CHANGED_BASE_SHA=unavailable expect "full check catches committed fresh versions without a base" \
  1 "within the 3-day cooldown" --all
expect "full check with a trusted base still checks every resolved version" 1 \
  "within the 3-day cooldown" --all --base HEAD
expect "full check cannot repair" 2 "--all cannot be combined" --all --fix
expect "diff check cannot use a full-check cache" 2 "--cache requires --all" --cache "$test_root/cache"

cache="$test_root/full-cache"
expect "failed full check does not cache success" 1 "within the 3-day cooldown" --all --cache "$cache"
if [[ -e "$cache" ]]; then
  printf 'FAIL failed full check created a cache file\n' >&2
  failures=$((failures + 1))
fi
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
cache_parent="$test_root/cache-parent-file"
: > "$cache_parent"
expect "cache write failure reports an environment error" 2 \
  "are at least 3 days old" --all --cache "$cache_parent/cache"
expect "full check accepts old committed versions" 0 "Checking 1 resolved" --all --cache "$cache"
: > "$fixture"
expect "identical full check reuses success without network" 0 "full-check cache matches" --all --cache "$cache"
printf '# policy change\n' >> "${repo}/Cargo.toml"
expect "policy change invalidates cache" 1 "could not be reached" --all --cache "$cache"
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
expect "changed policy can be checked again" 0 "Checking 1 resolved" --all --cache "$cache"
printf '# audit change\n' >> "${repo}/.supply-chain/audits.toml"
: > "$fixture"
expect "audit change invalidates cache" 1 "could not be reached" --all --cache "$cache"
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
expect "changed audits can be checked again" 0 "Checking 1 resolved" --all --cache "$cache"
write_lock "serde" "1.1.0" "0.1.0"
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
expect "lock change invalidates cache" 1 "within the 3-day cooldown" --all --cache "$cache"
write_cargo_toml 'serde = "1.1.0"'
write_audits '[[audits.serde]]
version = "1.1.0"'
expect "full check accepts audited exception" 0 "audited exception" --all --cache "$cache"
write_audits ""
expect "revoked audit invalidates cached exception" 1 "missing a cargo-vet audit" --all --cache "$cache"
write_audits '[[audits.serde]]
version = "1.1.0"'
expect "exception can be checked again" 0 "full-check cache matches" --all --cache "$cache"
printf '# script change\n' >> "$repo/scripts/check-cargo-cooldown.sh"
: > "$fixture"
expect "script change invalidates cache" 1 "could not be reached" --all --cache "$cache"
printf '{broken' > "$cache"
expect "corrupt cache fails closed when registry is unavailable" 1 "could not be reached" --all --cache "$cache"

# A committed database entry satisfies the gate without any registry request.
setup_repo db-offline
write_db "serde|1.1.0|$old_date"
commit_db
write_lock "serde" "1.1.0" "0.1.0"
: > "$fixture"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 && "$output" == *"are at least 3 days old"* &&
  "$output" == *"Publication dates: 1 from the cooldown database, 0 from crates.io"* ]] &&
  ! grep -Fq 'serde/1.1.0' "$curl_log"; then
  printf 'ok   committed database entry satisfies the gate without network\n'
else
  printf 'FAIL offline database hit: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# Versions missing from the database are checked online and reported.
setup_repo db-missing
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 && "$output" == *"are at least 3 days old"* &&
  "$output" == *"not recorded in .supply-chain/crate-dates.json"* &&
  "$output" == *"Publication dates: 0 from the cooldown database, 1 from crates.io"* ]] &&
  grep -Fq 'serde/1.1.0' "$curl_log"; then
  printf 'ok   unrecorded version passes via the registry and reports the hint\n'
else
  printf 'FAIL unrecorded version handling: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# A lockfile bump is re-verified even when the database file itself is new.
setup_repo db-new-entry
write_db "serde|1.1.0|$old_date"
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 && "$output" == *"Publication dates: 0 from the cooldown database, 1 from crates.io"* &&
  "$output" != *"disagree"* ]] && grep -Fq 'serde/1.1.0' "$curl_log"; then
  printf 'ok   database entry added by the diff is verified against the registry\n'
else
  printf 'FAIL new database entry verification: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# A database absent from the comparison base is a seed. Unchanged versions are
# trusted without a registry request, even when the recorded date would disagree.
setup_repo db-seed-offline
write_db "serde|1.0.0|2099-01-01T00:00:00Z"
: > "$fixture"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 && "$output" == "No new registry crate versions vs HEAD." ]] &&
  ! grep -q . "$curl_log"; then
  printf 'ok   seeded unchanged dates are trusted without a registry check\n'
else
  printf 'FAIL seeded database trust: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# A seed still re-verifies a version the same diff introduces in a lockfile.
setup_repo db-seed-with-bump
write_db "serde|1.0.0|$old_date" "tokio|1.0.0|$old_date"
printf 'tokio 1.0.0 %s\n' "$old_date" > "$fixture"
write_lock "tokio" "1.0.0" "0.1.0"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 &&
  "$output" == *"Publication dates: 0 from the cooldown database, 1 from crates.io"* ]] &&
  grep -Fq 'tokio/1.0.0' "$curl_log" &&
  ! grep -Fq 'serde/1.0.0' "$curl_log"; then
  printf 'ok   seed re-verifies only the lockfile bump\n'
else
  printf 'FAIL seed bump verification: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# The comm branch needs a database committed with keys plus a key added in the
# working tree; tokio and tokio-util collide under UTF-8 collation.
setup_repo db-committed-extended
write_db "tokio-util|1.0.0|$old_date"
commit_db
write_db "tokio-util|1.0.0|$old_date" "tokio|1.0.0|$old_date"
printf 'tokio 1.0.0 %s\n' "$old_date" > "$fixture"
write_lock "tokio" "1.0.0" "0.1.0"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 && "$output" == *"Publication dates: 0 from the cooldown database, 1 from crates.io"* ]] &&
  grep -Fq 'tokio/1.0.0' "$curl_log" &&
  ! grep -Fq 'tokio-util/1.0.0' "$curl_log"; then
  printf 'ok   only the database key added above the committed set is verified\n'
else
  printf 'FAIL committed database extension: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# A database-only addition must be verified even with no lockfile change;
# otherwise a two-step commit could plant an unverified date.
setup_repo db-only-entry
write_db "serde|1.0.0|$old_date"
commit_db
write_db "serde|1.0.0|$old_date" "serde|1.1.0|$old_date"
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 && "$output" == *"No new registry crate versions"* ]] &&
  grep -Fq 'serde/1.1.0' "$curl_log"; then
  printf 'ok   database-only addition is verified without a lock change\n'
else
  printf 'FAIL database-only verification: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-only-tampered
write_db "serde|1.0.0|$old_date"
commit_db
write_db "serde|1.0.0|$old_date" "serde|1.1.0|2020-01-05T00:00:00Z"
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
expect "database-only tampered entry fails without a lock change" 1 \
  "database date(s) disagree with crates.io"

setup_repo db-only-unreachable
write_db "serde|1.0.0|$old_date"
commit_db
write_db "serde|1.0.0|$old_date" "serde|1.1.0|$old_date"
: > "$fixture"
expect "database-only addition fails closed when the registry is unreachable" 1 \
  "could not be reached on crates.io"

setup_repo db-record-corrupt
printf '{broken' > "${repo}/.supply-chain/crate-dates.json"
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
status=0
output="$(run_check --update-db)" || status=$?
if [[ "$status" == 0 &&
  "$output" == *"WARN: .supply-chain/crate-dates.json is not a valid cooldown database"* &&
  "$output" == *"Recorded 1 publication date(s)"* ]] &&
  [[ "$(jq -r '.entries["serde@1.0.0"].published' "${repo}/.supply-chain/crate-dates.json" 2> /dev/null)" == "$old_date" ]]; then
  printf 'ok   update-db rebuilds a corrupt database from the registry\n'
else
  printf 'FAIL corrupt database rebuild: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-cache-invalidation
invalidation_cache="$test_root/db-invalidation-cache"
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
expect "full check seeds the cache before the database exists" 0 \
  "Checking 1 resolved" --all --cache "$invalidation_cache"
write_db "serde|1.0.0|$old_date"
: > "$fixture"
status=0
output="$(run_check --all --cache "$invalidation_cache")" || status=$?
if [[ "$status" == 0 && "$output" != *"full-check cache matches"* &&
  "$output" == *"1 from the cooldown database, 0 from crates.io"* ]]; then
  printf 'ok   database change invalidates the full-check cache\n'
else
  printf 'FAIL database cache invalidation: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo fix-explicit-db
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
: > "$cargo_log"
expect "fix honors an explicit database path through verification" 0 \
  "serde 1.1.0 -> 1.0.0 (Cargo.lock)" --fix --db custom-dates.json

setup_repo db-mismatch
write_db "serde|1.1.0|2020-01-02T00:00:00Z"
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
expect "a database date that disagrees with the registry fails" 1 \
  "database date(s) disagree with crates.io"

# Recorded dates are the source of truth once committed, even without network.
setup_repo db-trusted
write_db "serde|1.1.0|$fresh_date"
commit_db
write_lock "serde" "1.1.0" "0.1.0"
: > "$fixture"
: > "$curl_log"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 1 && "$output" == *"within the 3-day cooldown"* &&
  "$output" == *"Publication dates: 1 from the cooldown database, 0 from crates.io"* ]] &&
  ! grep -q . "$curl_log"; then
  printf 'ok   committed database dates are the offline source of truth\n'
else
  printf 'FAIL trusted database dates: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-full-offline
write_db "serde|1.0.0|$old_date"
commit_db
: > "$fixture"
: > "$curl_log"
status=0
output="$(run_check --all)" || status=$?
if [[ "$status" == 0 && "$output" == *"Publication dates: 1 from the cooldown database, 0 from crates.io"* ]] &&
  ! grep -q . "$curl_log"; then
  printf 'ok   full check with a complete database needs no network\n'
else
  printf 'FAIL full offline check: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-full-partial
cat >> "${repo}/Cargo.lock" << 'LOCK'

[[package]]
name = "anyhow"
version = "2.0.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "1111111111111111111111111111111111111111111111111111111111111111"
LOCK
write_db "serde|1.0.0|$old_date"
printf 'anyhow 2.0.0 %s\n' "$old_date" > "$fixture"
: > "$curl_log"
status=0
output="$(run_check --all)" || status=$?
if [[ "$status" == 0 && "$output" == *"Publication dates: 1 from the cooldown database, 1 from crates.io"* ]] &&
  grep -Fq 'anyhow/2.0.0' "$curl_log" &&
  ! grep -Fq 'serde/1.0.0' "$curl_log"; then
  printf 'ok   full check fetches only versions missing from the database\n'
else
  printf 'FAIL partial database full check: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# A full check re-verifies database entries absent at the configured trusted
# base, so a branch cannot vouch for a date it adds itself.
setup_repo db-trusted-base
write_db "serde|1.0.0|$old_date"
commit_db
git -C "$repo" branch trusted
write_cargo_toml "" trusted
write_lock "serde" "1.1.0" "0.1.0"
write_db "serde|1.0.0|$old_date" "serde|1.1.0|$old_date"
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
: > "$curl_log"
status=0
output="$(run_check --all)" || status=$?
if [[ "$status" == 0 && "$output" == *"Publication dates: 0 from the cooldown database, 1 from crates.io"* ]] &&
  grep -Fq 'serde/1.1.0' "$curl_log" && ! grep -Fq 'serde/1.0.0' "$curl_log"; then
  printf 'ok   full check re-verifies only entries absent at the trusted base\n'
else
  printf 'FAIL trusted-base full check: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
expect "full check rejects a backdated entry absent at the trusted base" 1 \
  "database date(s) disagree with crates.io" --all

# The cache key covers the trusted base, so a pass cached while trusting every
# recorded date never satisfies a check against a trusted base.
setup_repo db-trusted-base-cache
write_db "serde|1.0.0|$old_date"
commit_db
git -C "$repo" branch trusted
write_lock "serde" "1.1.0" "0.1.0"
write_db "serde|1.0.0|$old_date" "serde|1.1.0|$old_date"
printf 'serde 1.1.0 %s\n' "$fresh_date" > "$fixture"
trusted_cache="$test_root/trusted-base-cache"
expect "full check without a trusted base trusts a recorded date" 0 \
  "1 from the cooldown database, 0 from crates.io" --all --cache "$trusted_cache"
expect "trusted base ignores a pass cached without one" 1 \
  "database date(s) disagree with crates.io" --all --base trusted --cache "$trusted_cache"
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
expect "trusted-base pass seeds the cache" 0 "1 from crates.io" \
  --all --base trusted --cache "$trusted_cache"
: > "$fixture"
expect "unchanged trusted base reuses the cache offline" 0 "full-check cache matches" \
  --all --base trusted --cache "$trusted_cache"
git -C "$repo" add -A
git -C "$repo" commit --quiet -m "record serde 1.1.0"
git -C "$repo" branch --force trusted HEAD
expect "trusted base content change invalidates the cache" 0 \
  "1 from the cooldown database, 0 from crates.io" --all --base trusted --cache "$trusted_cache"

# A trusted base without a database is a seed: only versions that base did not
# resolve are re-verified.
setup_repo db-trusted-base-seed
git -C "$repo" branch trusted
cat >> "${repo}/Cargo.lock" << 'LOCK'

[[package]]
name = "tokio"
version = "1.0.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "1111111111111111111111111111111111111111111111111111111111111111"
LOCK
write_db "serde|1.0.0|$old_date" "tokio|1.0.0|$old_date"
printf 'tokio 1.0.0 %s\n' "$old_date" > "$fixture"
: > "$curl_log"
status=0
output="$(run_check --all --base trusted)" || status=$?
if [[ "$status" == 0 && "$output" == *"Publication dates: 1 from the cooldown database, 1 from crates.io"* ]] &&
  grep -Fq 'tokio/1.0.0' "$curl_log" && ! grep -Fq 'serde/1.0.0' "$curl_log"; then
  printf 'ok   trusted-base seed re-verifies only versions the base did not resolve\n'
else
  printf 'FAIL trusted-base seed: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# A failed database-only verification must not leave a cached pass behind.
setup_repo db-trusted-base-no-registry
write_lock "local-crate" "1.0.0" "0.1.0" "git+https://example.com/local-crate#0000" ""
write_db "serde|1.0.0|$old_date"
git -C "$repo" add -A
git -C "$repo" commit --quiet -m "record without registry packages"
git -C "$repo" branch trusted
write_db "serde|1.0.0|$old_date" "serde|1.1.0|$old_date"
: > "$fixture"
failed_cache="$test_root/trusted-base-failed-cache"
expect "database-only verification failure fails the full check" 1 \
  "could not be reached on crates.io" --all --base trusted --cache "$failed_cache"
expect "failed database-only verification leaves no cached pass" 1 \
  "could not be reached on crates.io" --all --base trusted --cache "$failed_cache"

setup_repo trusted-base-missing
write_cargo_toml "" missing-branch
expect "configured trusted base must resolve in a full checkout" 2 \
  "Trusted base does not resolve to a commit: missing-branch" --all
expect "empty explicit trusted base is rejected" 2 "--base requires a value" --all --base ""

# A shallow CI checkout lacks the trusted base and falls back to recorded dates.
setup_repo trusted-base-shallow
write_db "serde|1.0.0|$old_date"
write_cargo_toml "" trusted
git -C "$repo" add -A
git -C "$repo" commit --quiet -m "configure trusted base"
git clone --quiet --depth 1 "file://${repo}" "${repo}-clone"
repo="${repo}-clone"
: > "$fixture"
: > "$curl_log"
status=0
output="$(run_check --all)" || status=$?
if [[ "$status" == 0 && "$output" == *"trusted base trusted is not in this shallow checkout"* &&
  "$output" == *"1 from the cooldown database, 0 from crates.io"* ]] && ! grep -q . "$curl_log"; then
  printf 'ok   shallow checkout without the trusted base trusts recorded dates offline\n'
else
  printf 'FAIL shallow trusted-base fallback: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi
expect "explicit trusted base must resolve in a shallow checkout" 2 \
  "Trusted base does not resolve to a commit: trusted" --all --base trusted

setup_repo db-record
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
status=0
output="$(run_check --update-db)" || status=$?
verified_at=$(jq -r '.entries["serde@1.0.0"].verified_at' "${repo}/.supply-chain/crate-dates.json" 2> /dev/null)
if [[ "$status" == 0 && "$output" == *"Recorded 1 publication date(s) in .supply-chain/crate-dates.json"* ]] &&
  [[ "$(jq -r '.entries["serde@1.0.0"].published' "${repo}/.supply-chain/crate-dates.json" 2> /dev/null)" == "$old_date" ]] &&
  [[ "$verified_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
  printf 'ok   update-db records resolved publication dates\n'
else
  printf 'FAIL update-db recording: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi
: > "$fixture"
: > "$curl_log"
status=0
output="$(run_check --all)" || status=$?
if [[ "$status" == 0 && "$output" == *"1 from the cooldown database, 0 from crates.io"* ]] &&
  ! grep -q . "$curl_log"; then
  printf 'ok   recorded dates satisfy a later offline full check\n'
else
  printf 'FAIL offline recheck after recording: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi
status=0
output="$(run_check --update-db)" || status=$?
if [[ "$status" == 0 && "$output" == *"Cooldown database already matches the resolved registry versions"* ]]; then
  printf 'ok   unchanged database is not rewritten\n'
else
  printf 'FAIL unchanged database rewrite: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# A lock without registry packages has nothing to check or record.
setup_repo db-record-no-registry
cat > "${repo}/Cargo.lock" << 'LOCK'
version = 4

[[package]]
name = "nautilus-core"
version = "0.1.0"
LOCK
: > "$fixture"
status=0
output="$(run_check --all)" || status=$?
if [[ "$status" == 0 && "$output" == "No resolved registry crate versions" ]]; then
  printf 'ok   full check without registry versions reports no checked versions\n'
else
  printf 'FAIL full check without registry versions: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi
status=0
output="$(run_check --update-db)" || status=$?
if [[ "$status" == 0 && ! -e "${repo}/.supply-chain/crate-dates.json" &&
  "$output" == $'No resolved registry crate versions\nCooldown database already matches the resolved registry versions' ]]; then
  printf 'ok   update-db without registry versions reconciles the database once\n'
else
  printf 'FAIL update-db without registry versions: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-prune
write_db "serde|1.0.0|$old_date" "serde|1.0.99|$old_date"
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
status=0
output="$(run_check --update-db)" || status=$?
if [[ "$status" == 0 && "$output" == *"Pruned stale entries absent from every tracked lock: 1"* &&
  "$(jq -r '.entries | keys[]' "${repo}/.supply-chain/crate-dates.json" 2> /dev/null)" == "serde@1.0.0" ]]; then
  printf 'ok   update-db prunes entries no lock resolves\n'
else
  printf 'FAIL update-db pruning: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-merge
write_db "serde|0.9.0|$old_date"
printf 'serde 1.0.0 %s\n' "$old_date" > "$fixture"
status=0
output="$(run_check --update-db --lock Cargo.lock)" || status=$?
db_keys=$(jq -r '.entries | keys[]' "${repo}/.supply-chain/crate-dates.json" 2> /dev/null | LC_ALL=C sort)
if [[ "$status" == 0 && "$output" != *"Pruned"* &&
  "$db_keys" == $'serde@0.9.0\nserde@1.0.0' ]]; then
  printf 'ok   update-db with a lock subset merges instead of pruning\n'
else
  printf 'FAIL update-db merge: exit %s\n%s\n%s\n' "$status" "$output" "$db_keys" >&2
  failures=$((failures + 1))
fi

setup_repo db-record-failure
: > "$fixture"
status=0
output="$(run_check --update-db)" || status=$?
if [[ "$status" == 1 && "$output" == *"could not be reached on crates.io"* ]] &&
  [[ ! -e "${repo}/.supply-chain/crate-dates.json" ]]; then
  printf 'ok   failed update-db writes no database\n'
else
  printf 'FAIL failed update-db handling: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-conflicts
expect "update-db cannot repair" 2 "--update-db cannot be combined" --update-db --fix
expect "update-db cannot use a base" 2 "--update-db cannot be combined" --update-db --base HEAD
expect "update-db cannot pair with a full check" 2 "--update-db cannot be combined" --all --update-db
expect "update-db cannot pair with a full-check cache" 2 "--cache requires --all" \
  --cache "$test_root/db-cache" --update-db

setup_repo db-ambiguous
mkdir -p "${repo}/supply-chain"
: > "${repo}/supply-chain/crate-dates.json"
: > "${repo}/.supply-chain/crate-dates.json"
expect "ambiguous cooldown database paths fail" 2 "Both supported cooldown database paths exist"

setup_repo db-corrupt
printf '{broken' > "${repo}/.supply-chain/crate-dates.json"
printf 'serde 1.1.0 %s\n' "$old_date" > "$fixture"
write_lock "serde" "1.1.0" "0.1.0"
status=0
output="$(run_check)" || status=$?
if [[ "$status" == 0 &&
  "$output" == *"WARN: .supply-chain/crate-dates.json is not a valid cooldown database"* &&
  "$output" == *"Publication dates: 0 from the cooldown database, 1 from crates.io"* ]]; then
  printf 'ok   corrupt database warns and falls back to the registry\n'
else
  printf 'FAIL corrupt database handling: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo db-path-validation
expect "unsafe database path is rejected" 2 "unsafe component" --db ../crate-dates.json
expect "absolute database path is rejected" 2 "repository-relative POSIX path" --db /tmp/crate-dates.json
expect "directory database path is rejected" 2 "not a regular file" --db .supply-chain
expect "empty database path is rejected" 2 "--db requires a path" --db ""

setup_repo bad-argument
status=0
output="$(run_check --nonsense)" || status=$?
if [[ "$status" == 2 && "$output" == "Unknown argument: --nonsense
Usage: scripts/check-cargo-cooldown.sh "* ]]; then
  printf 'ok   unknown argument exits 2\n'
else
  printf 'FAIL unknown argument: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

setup_repo help
status=0
output="$(run_check --help)" || status=$?
if [[ "$status" == 0 &&
  "$output" == *"use \`SKIP=cargo-cooldown\` to commit"* &&
  "$output" == *"without the gate."* ]]; then
  printf 'ok   help includes the complete policy header\n'
else
  printf 'FAIL help output: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

if ((failures > 0)); then
  printf '\n%s check-cargo-cooldown test(s) failed\n' "$failures" >&2
  exit 1
fi

printf '\nAll check-cargo-cooldown tests passed\n'
