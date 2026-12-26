#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
native_windows=false
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) native_windows=true ;;
esac
test_root=$(mktemp -d "${TMPDIR:-/tmp}/nautilus-security-audit-test.XXXXXX")
test_root=$(cd "$test_root" && pwd -P)
trap 'rm -rf "$test_root"' EXIT
fixture="${test_root}/fixture"
fake_bin="${test_root}/fake-bin"
proxy_bin="${test_root}/proxy-bin"
command_log="${test_root}/commands.log"
fixture_log="$fixture"
mkdir -p \
  "${fixture}/.nautilus-engineering" \
  "${fixture}/fuzz/.supply-chain" \
  "${fixture}/python" \
  "${fixture}/scripts" \
  "${fixture}/supply-chain" \
  "${fixture}/web" \
  "$fake_bin" \
  "$proxy_bin"
cp "${REPO_ROOT}/scripts/security-audit.py" "${fixture}/scripts/"

write_shared_catalog() {
  local cargo_audit_version=$1

  cat > "${fixture}/.nautilus-engineering/tools.toml" << TOML
[cargo-audit]
version = "${cargo_audit_version}"

[cargo-deny]
version = "0.20.2"

[cargo-vet]
version = "0.10.2"

[uv]
version = "0.12.6"

[pip-audit]
version = "2.10.1"

[osv-scanner]
version = "2.5.1"
TOML
}
write_shared_catalog 0.22.2
touch \
  "${fixture}/Cargo.lock" \
  "${fixture}/Cargo.toml" \
  "${fixture}/deny.toml" \
  "${fixture}/fuzz/Cargo.lock" \
  "${fixture}/fuzz/Cargo.toml" \
  "${fixture}/fuzz/deny.toml" \
  "${fixture}/osv-scanner.toml" \
  "${fixture}/python/pyproject.toml" \
  "${fixture}/python/uv.lock" \
  "${fixture}/web/package-lock.json" \
  "${fixture}/web/package.json"
cat > "${fixture}/tools.toml" << 'TOML'
[local-tool]
version = "1.0.0"
TOML

cat > "${fixture}/security-audit.toml" << 'TOML'
version = 1

[[cargo.audit]]
lockfile = "Cargo.lock"
ignore = ["RUSTSEC-2026-0001"]
deny = ["warnings"]
report = true

[[cargo.audit]]
lockfile = "fuzz/Cargo.lock"

[[cargo.deny]]
manifest = "Cargo.toml"
config = "deny.toml"
all-features = true

[[cargo.deny]]
manifest = "fuzz/Cargo.toml"
config = "fuzz/deny.toml"
checks = ["advisories", "bans"]

[[cargo.vet]]
manifest = "Cargo.toml"
store = "supply-chain"

[[cargo.vet]]
manifest = "fuzz/Cargo.toml"
store = "fuzz/.supply-chain"

[[python]]
project = "python"
python = "3.12"
all-extras = true
groups = ["dev", "test"]
ignore-vulns = ["PYSEC-2026-0001"]

[[node]]
project = "web"
production = true
full = "report"
signatures = true

[osv]
config = "osv-scanner.toml"
lockfiles = ["Cargo.lock", "fuzz/Cargo.lock", "python/uv.lock", "web/package-lock.json"]
report = true
TOML

if [[ "$native_windows" == true ]]; then
  if [[ $(python3 -c 'import sys; print(sys.platform)') == win32 ]]; then
    fixture_log=fixture
  fi
  cat > "${fake_bin}/fake-command.py" << 'FAKE_COMMAND'
#!/usr/bin/env python3
import os
from pathlib import Path
import sys


def display_cwd() -> str:
    root = Path(__file__).resolve().parent.parent / "fixture"
    relative = Path.cwd().resolve().relative_to(root)
    if relative.parts:
        return f"fixture/{relative.as_posix()}"
    return "fixture"


tool = sys.argv[1]
arguments = sys.argv[2:]
command = " ".join(arguments)
command_log = Path(__file__).resolve().parent.parent / "commands.log"
with command_log.open("a", encoding="utf-8", newline="\n") as log:
    label = "osv" if tool == "osv-scanner" else tool
    print(f"{label}|{display_cwd()}|{command}", file=log)

if tool == "cargo":
    if command == "audit --version":
        print(f"cargo-audit {os.environ.get('FAKE_CARGO_AUDIT_VERSION', '0.22.2')}")
    elif command == "deny --version":
        print("cargo-deny 0.20.2")
    elif command == "vet --version":
        print("cargo-vet 0.10.2")
    elif (
        os.environ.get("FAKE_CARGO_AUDIT_FAIL") == "1"
        and command
        == "audit --color never --file Cargo.lock --ignore RUSTSEC-2026-0001 --deny warnings"
    ):
        print("root Cargo audit finding", file=sys.stderr)
        sys.exit(1)
    else:
        print("cargo audit output")
elif tool == "uv":
    if command == "--version":
        print("uv 0.12.6")
    elif "pip-audit --version" in command:
        print("pip-audit 2.10.1")
    elif arguments and arguments[0] == "export":
        print("package==1.0 --hash=sha256:abc")
    else:
        print("No known vulnerabilities found")
elif tool == "npm":
    if command == "--version":
        if os.environ.get("FAKE_NPM_INVALID_UTF8") == "1":
            sys.stdout.buffer.write(b"\xff\n")
        else:
            print("12.0.2")
    elif command == "audit" and os.environ.get("FAKE_NPM_FULL_FAIL") == "1":
        print("development-only finding", file=sys.stderr)
        sys.exit(1)
elif tool == "osv-scanner":
    if command == "--version":
        print("osv-scanner version 2.5.1")
        print("osv-scalibr version 0.5.2")
    else:
        print("OSV scan complete")
else:
    print(f"unexpected fake command: {tool}", file=sys.stderr)
    sys.exit(2)
FAKE_COMMAND
  for tool in cargo npm osv-scanner uv; do
    printf '@echo off\r\npython3 "%%~dp0fake-command.py" %s %%*\r\n' "$tool" \
      > "${fake_bin}/${tool}.cmd"
  done
fi

cat > "${fake_bin}/cargo" << 'FAKE_CARGO'
#!/usr/bin/env bash
set -euo pipefail
printf 'cargo|%s|%s\n' "$PWD" "$*" >> "${FAKE_COMMAND_LOG:?}"
case "$*" in
  "audit --version") printf 'cargo-audit %s\n' "${FAKE_CARGO_AUDIT_VERSION:-0.22.2}" ;;
  "deny --version") printf 'cargo-deny 0.20.2\n' ;;
  "vet --version") printf 'cargo-vet 0.10.2\n' ;;
  *)
    if [[ "${FAKE_CARGO_AUDIT_FAIL:-0}" == 1 &&
      "$*" == "audit --color never --file Cargo.lock --ignore RUSTSEC-2026-0001 --deny warnings" ]]; then
      echo "root Cargo audit finding" >&2
      exit 1
    fi
    printf 'cargo audit output\n'
    ;;
esac
FAKE_CARGO
cat > "${fake_bin}/uv" << 'FAKE_UV'
#!/usr/bin/env bash
set -euo pipefail
printf 'uv|%s|%s\n' "$PWD" "$*" >> "${FAKE_COMMAND_LOG:?}"
case "$*" in
  "--version") printf 'uv 0.12.6\n' ;;
  *"pip-audit --version") printf 'pip-audit 2.10.1\n' ;;
  export*) printf 'package==1.0 --hash=sha256:abc\n' ;;
  *) printf 'No known vulnerabilities found\n' ;;
esac
FAKE_UV
cat > "${fake_bin}/npm" << 'FAKE_NPM'
#!/usr/bin/env bash
set -euo pipefail
printf 'npm|%s|%s\n' "$PWD" "$*" >> "${FAKE_COMMAND_LOG:?}"
if [[ "$*" == "--version" ]]; then
  if [[ "${FAKE_NPM_INVALID_UTF8:-0}" == 1 ]]; then
    printf '\377\n'
  else
    printf '12.0.2\n'
  fi
elif [[ "$*" == "audit" && "${FAKE_NPM_FULL_FAIL:-0}" == 1 ]]; then
  echo "development-only finding" >&2
  exit 1
fi
FAKE_NPM
cat > "${fake_bin}/osv-scanner" << 'FAKE_OSV'
#!/usr/bin/env bash
set -euo pipefail
printf 'osv|%s|%s\n' "$PWD" "$*" >> "${FAKE_COMMAND_LOG:?}"
if [[ "$*" == "--version" ]]; then
  printf 'osv-scanner version 2.5.1\n'
  printf 'osv-scalibr version 0.5.2\n'
else
  printf 'OSV scan complete\n'
fi
FAKE_OSV
chmod +x "${fake_bin}/cargo" "${fake_bin}/npm" "${fake_bin}/osv-scanner" "${fake_bin}/uv"

if [[ "$native_windows" == false ]]; then
  cat > "${proxy_bin}/rustup" << 'FAKE_RUSTUP'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$(basename "$0")" != cargo ]]; then
  echo "rustup proxy was invoked without the cargo alias" >&2
  exit 1
fi
exec "${FAKE_CARGO_TARGET:?}" "$@"
FAKE_RUSTUP
  chmod +x "${proxy_bin}/rustup"
  ln -s rustup "${proxy_bin}/cargo"
fi

failures=0
run_audit() {
  local command=$1
  shift
  FAKE_COMMAND_LOG="$command_log" \
    PATH="${fake_bin}:${PATH}" \
    python3 "${fixture}/scripts/security-audit.py" \
    "$command" \
    --root "$fixture" \
    "$@"
}

if [[ "$native_windows" == true ]]; then
  printf 'Skipping Unix proxy alias fixture on native Windows\n'
else
  : > "$command_log"
  status=0
  output=$(FAKE_CARGO_TARGET="${fake_bin}/cargo" \
    FAKE_COMMAND_LOG="$command_log" \
    PATH="${proxy_bin}:${fake_bin}:${PATH}" \
    python3 "${fixture}/scripts/security-audit.py" \
    check-tools \
    --root "$fixture" 2>&1) || status=$?
  if [[ "$status" == 0 && "$output" == *"All required supply-chain tools"* ]] &&
    grep -Fq "cargo|${fixture}|audit --version" "$command_log"; then
    printf 'ok   executable resolution preserves rustup proxy aliases\n'
  else
    printf 'FAIL rustup proxy alias: exit %s\n%s\n' "$status" "$output" >&2
    failures=$((failures + 1))
  fi
fi

: > "$command_log"
status=0
output=$(FAKE_NPM_FULL_FAIL=1 run_audit run 2>&1) || status=$?
expected_commands=(
  "cargo|${fixture_log}|audit --color never --file Cargo.lock --ignore RUSTSEC-2026-0001 --deny warnings"
  "cargo|${fixture_log}|audit --color never --file fuzz/Cargo.lock"
  "cargo|${fixture_log}|deny --manifest-path Cargo.toml --config deny.toml --all-features --locked check advisories licenses sources bans"
  "cargo|${fixture_log}|deny --manifest-path fuzz/Cargo.toml --config fuzz/deny.toml --locked check advisories bans"
  "cargo|${fixture_log}|vet --manifest-path Cargo.toml --store-path supply-chain --locked"
  "cargo|${fixture_log}|vet --manifest-path fuzz/Cargo.toml --store-path fuzz/.supply-chain --locked"
  "uv|${fixture_log}|export --project python --python 3.12 --no-emit-local --frozen --all-extras --group dev --group test"
  "npm|${fixture_log}|--version"
  "npm|${fixture_log}/web|audit --omit=dev"
  "npm|${fixture_log}/web|audit"
  "npm|${fixture_log}/web|audit signatures --min-release-age=0"
  "osv|${fixture_log}|scan source --config=osv-scanner.toml --lockfile=Cargo.lock --lockfile=fuzz/Cargo.lock --lockfile=python/uv.lock --lockfile=web/package-lock.json"
)
missing=0
for command in "${expected_commands[@]}"; do
  if ! grep -Fqx "$command" "$command_log"; then
    printf 'Missing command: %s\n' "$command" >&2
    missing=$((missing + 1))
  fi
done
if [[ "$status" == 0 && "$missing" == 0 && "$output" == *"development-only finding"* &&
  "$output" == *"All configured supply-chain audits passed"* ]]; then
  printf 'ok   all configured ecosystems and secondary paths run with typed flags\n'
else
  printf 'FAIL complete audit: exit %s, missing %s\n%s\n' "$status" "$missing" "$output" >&2
  failures=$((failures + 1))
fi

python3 - "${fixture}/scripts/security-audit.py" "$fixture" << 'PYTHON_SHARED_VET'
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tomllib
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("security_audit", sys.argv[1])
runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = runner
spec.loader.exec_module(runner)
root = Path(sys.argv[2])
store = root / "supply-chain"
original = '''[cargo-vet]
version = "0.10"
[policy.present]
audit-as-crates-io = false
[policy.present.dependency-criteria]
dependency = "safe-to-run"
[policy."absent.crate"]
audit-as-crates-io = false
[[exemptions.dependency]]
version = "1.2.3"
criteria = "safe-to-deploy"
'''
(store / "config.toml").write_text(original, encoding="utf-8")
(store / "audits.toml").write_text("# existing audits\n", encoding="utf-8")
(store / "imports.lock").write_text("# existing imports\n", encoding="utf-8")
baseline = {p.name: p.read_bytes() for p in store.iterdir()}
context = runner.Context(root, {}, {"cargo": "fake-cargo"})
borrowed = runner.CargoVet(Path("fuzz/Cargo.toml"), Path("supply-chain"))
scoped_paths = []

def metadata(args, **kwargs):
    assert args == [
        "fake-cargo", "metadata", "--manifest-path", "fuzz/Cargo.toml",
        "--all-features", "--locked", "--format-version", "1",
    ], args
    assert kwargs == {"root": root}, kwargs
    return subprocess.CompletedProcess(args, 0, json.dumps({"packages": [{"name": "present"}]}), "")

def vet(context_arg, label, args):
    assert context_arg == context
    assert label == "cargo vet fuzz/Cargo.toml"
    assert args[:4] == ["fake-cargo", "vet", "--manifest-path", "fuzz/Cargo.toml"], args
    assert args[-1] == "--locked", args
    scoped = Path(args[args.index("--store-path") + 1])
    assert scoped != store
    scoped_paths.append(scoped)
    expected = tomllib.loads(original)
    del expected["policy"]["absent.crate"]
    assert tomllib.loads((scoped / "config.toml").read_text()) == expected
    assert (scoped / "audits.toml").read_bytes() == baseline["audits.toml"]
    assert (scoped / "imports.lock").read_bytes() == baseline["imports.lock"]

with patch.object(runner, "_run_process", side_effect=metadata), patch.object(runner, "_run_step", side_effect=vet):
    runner._run_cargo_vet(context, borrowed)
assert len(scoped_paths) == 1 and not scoped_paths[0].exists()
assert {p.name: p.read_bytes() for p in store.iterdir()} == baseline
print("ok   borrowed vet store scopes absent policies without changing audit requirements or source files")

def failed_vet(*args):
    vet(*args)
    raise runner.AuditError("vetting failed")

with patch.object(runner, "_run_process", side_effect=metadata), patch.object(runner, "_run_step", side_effect=failed_vet):
    try:
        runner._run_cargo_vet(context, borrowed)
    except runner.AuditError as error:
        assert str(error) == "vetting failed", error
    else:
        raise AssertionError("failed vetting must remain a failure")
assert len(scoped_paths) == 2 and not scoped_paths[1].exists()
assert {p.name: p.read_bytes() for p in store.iterdir()} == baseline
print("ok   failed borrowed-store vetting propagates and removes the temporary copy")

failure = subprocess.CompletedProcess([], 17, "", "metadata failed")
with patch.object(runner, "_run_process", return_value=failure), patch.object(runner, "_run_step") as check:
    try:
        runner._run_cargo_vet(context, borrowed)
    except runner.AuditError as error:
        assert "metadata failed" in str(error), error
    else:
        raise AssertionError("failed metadata must prevent vetting")
    check.assert_not_called()
print("ok   failed metadata prevents borrowed-store vetting")

own = runner.CargoVet(Path("Cargo.toml"), Path("supply-chain"))
with patch.object(runner, "_run_process") as probe, patch.object(runner, "_run_step") as check:
    runner._run_cargo_vet(context, own)
    probe.assert_not_called()
    check.assert_called_once_with(context, "cargo vet Cargo.toml", [
        "fake-cargo", "vet", "--manifest-path", "Cargo.toml",
        "--store-path", "supply-chain", "--locked",
    ])
print("ok   an owned vet store retains the native policy validation")
PYTHON_SHARED_VET

python3 - "${fixture}/scripts/security-audit.py" "$fixture" << 'PYTHON_AUDIT_RETRIES'
import importlib.util
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import subprocess
import sys
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("security_audit", sys.argv[1])
audit_runner = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = audit_runner
spec.loader.exec_module(audit_runner)
context = audit_runner.Context(
    root=Path(sys.argv[2]),
    versions={"pip-audit": "2.10.1"},
    executables={"uv": "fake-uv"},
)
audit = audit_runner.PythonAudit(Path("python"), "3.12", True, True, (), ())
connection_error = "ERROR:pip_audit._cli:Could not connect to PyPI's vulnerability feed"
connection = (1, "", connection_error)
success = (0, "No known vulnerabilities found", "")
finding = (1, "Found a known vulnerability", "")
cases = [
    ("success", [success], 1, False),
    ("connection recovery", [connection] * 3 + [success], 4, False),
    ("connection exhaustion", [connection] * 4, 4, True),
    ("vulnerability finding", [finding], 1, True),
    ("finding after connection recovery", [connection, finding], 2, True),
    ("unrelated failure", [(2, connection_error, "invalid arguments")], 1, True),
]
for label, results, expected_calls, expected_failure in cases:
    responses = iter(results)
    commands = []

    def run_command(args, **kwargs):
        if args[1] == "export":
            return subprocess.CompletedProcess(args, 0, "package==1.0\n", "")
        commands.append(args)
        assert args[args.index("--timeout") + 1] == "30", args
        status, stdout, stderr = next(responses)
        return subprocess.CompletedProcess(args, status, stdout, stderr)

    failed = False
    with (
        patch.object(audit_runner.subprocess, "run", side_effect=run_command),
        redirect_stdout(StringIO()),
        redirect_stderr(StringIO()),
    ):
        try:
            audit_runner._run_python_audit(context, audit)
        except audit_runner.AuditError:
            failed = True
    assert failed == expected_failure, (label, failed)
    assert len(commands) == expected_calls, (label, commands)
    print(f"ok   Python audit {label} uses the required timeout and retry limit")
PYTHON_AUDIT_RETRIES

: > "$command_log"
status=0
output=$(FAKE_CARGO_AUDIT_FAIL=1 run_audit run 2>&1) || status=$?
if [[ "$status" == 1 && "$output" == *"root Cargo audit finding"* &&
  "$output" == *"1 audit step(s) failed"* ]] &&
  grep -Fq "osv|${fixture_log}|scan source" "$command_log"; then
  printf 'ok   gating failure is aggregated after later dependency surfaces run\n'
else
  printf 'FAIL gating audit: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

cat > "${fixture}/borrowed-store.toml" << 'TOML'
version = 1

[[cargo.vet]]
manifest = "fuzz/Cargo.toml"
store = "supply-chain"

[osv]
lockfiles = ["Cargo.lock"]
TOML
: > "$command_log"
status=0
output=$(run_audit run --config borrowed-store.toml 2>&1) || status=$?
if [[ "$status" == 1 && "$output" == *"1 audit step(s) failed"* &&
  "$output" == *"- cargo vet fuzz/Cargo.toml failed: JSONDecodeError"* ]] &&
  grep -Fqx "osv|${fixture_log}|scan source --lockfile=Cargo.lock" "$command_log"; then
  printf 'ok   unreadable borrowed-store metadata is aggregated after later surfaces run\n'
else
  printf 'FAIL borrowed-store metadata: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

: > "$command_log"
status=0
output=$(FAKE_CARGO_AUDIT_VERSION=0.21.0 run_audit check-tools 2>&1) || status=$?
if [[ "$status" == 1 && "$output" == *"cargo-audit version mismatch"* ]] &&
  ! grep -Fq 'audit --color' "$command_log"; then
  printf 'ok   tool mismatch stops before dependency auditing\n'
else
  printf 'FAIL version mismatch: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

for version in 0.22.2-alpha 0.22.2-beta.1 0.22.2-rc.1 0.22.2+local 0.22.2.1; do
  : > "$command_log"
  status=0
  output=$(FAKE_CARGO_AUDIT_VERSION="$version" run_audit check-tools 2>&1) || status=$?
  if [[ "$status" == 1 && "$output" == *"cargo-audit version mismatch"* &&
    "$output" == *"$version"* ]] &&
    ! grep -Fq 'audit --color' "$command_log"; then
    printf 'ok   reported version %s does not satisfy the stable pin\n' "$version"
  else
    printf 'FAIL reported version %s: exit %s\n%s\n' \
      "$version" "$status" "$output" >&2
    failures=$((failures + 1))
  fi
done

for version in 0.22.2-alpha 0.22.2-beta.1 0.22.2-rc.1 0.22.2+local 0.22.2.1; do
  write_shared_catalog "$version"
  : > "$command_log"
  status=0
  output=$(run_audit check-tools 2>&1) || status=$?
  if [[ "$status" == 1 &&
    "$output" == *"[cargo-audit].version must be a stable X.Y.Z release"* ]] &&
    [[ ! -s "$command_log" ]]; then
    printf 'ok   shared catalog rejects unstable pin %s\n' "$version"
  else
    printf 'FAIL unstable shared pin %s: exit %s\n%s\n' \
      "$version" "$status" "$output" >&2
    failures=$((failures + 1))
  fi
done
write_shared_catalog 0.22.2

status=0
output=$(FAKE_NPM_INVALID_UTF8=1 run_audit check-tools 2>&1) || status=$?
if [[ "$status" == 0 && "$output" == *"All required supply-chain tools"* ]]; then
  printf 'ok   undecodable tool output cannot escape the audit error boundary\n'
else
  printf 'FAIL tool output decoding: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

cp "${fake_bin}/npm" "${fake_bin}/npm.good"
printf 'invalid executable\n' > "${fake_bin}/npm"
chmod +x "${fake_bin}/npm"
if [[ "$native_windows" == true ]]; then
  mv "${fake_bin}/npm.cmd" "${fake_bin}/npm.cmd.good"
fi
: > "$command_log"
status=0
output=$(run_audit check-tools 2>&1) || status=$?
if [[ "$native_windows" == true ]]; then
  mv "${fake_bin}/npm.cmd.good" "${fake_bin}/npm.cmd"
fi
mv "${fake_bin}/npm.good" "${fake_bin}/npm"
if [[ "$status" == 1 && "$output" == *"could not execute"* &&
  "$output" != *"Traceback"* ]]; then
  printf 'ok   process launch failure reports a clean audit error\n'
else
  printf 'FAIL process launch error: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

cat >> "${fixture}/tools.toml" << 'TOML'

[cargo-audit]
version = "0.21.0"
TOML
: > "$command_log"
status=0
output=$(run_audit check-tools 2>&1) || status=$?
if [[ "$status" == 1 && "$output" == *"duplicate [cargo-audit] table"* ]] &&
  [[ ! -s "$command_log" ]]; then
  printf 'ok   duplicate shared and local scanner pins fail before tool execution\n'
else
  printf 'FAIL duplicate scanner pin: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

cat > "${fixture}/invalid.toml" << 'TOML'
version = 1
unexpected = true

[[node]]
project = "web"
TOML
status=0
output=$(run_audit validate --config invalid.toml 2>&1) || status=$?
if [[ "$status" == 1 && "$output" == *"unknown field(s): unexpected"* ]]; then
  printf 'ok   unknown policy fields fail validation\n'
else
  printf 'FAIL unknown policy field: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

cat > "${fixture}/unsafe.toml" << 'TOML'
version = 1

[[node]]
project = "../outside"
TOML
status=0
output=$(run_audit validate --config unsafe.toml 2>&1) || status=$?
if [[ "$status" == 1 && "$output" == *"must stay within the repository"* ]]; then
  printf 'ok   repository path traversal fails validation\n'
else
  printf 'FAIL unsafe path: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

cat > "${fixture}/disabled-node.toml" << 'TOML'
version = 1

[[node]]
project = "web"
production = false
full = "off"
signatures = false
TOML
status=0
output=$(run_audit validate --config disabled-node.toml 2>&1) || status=$?
if [[ "$status" == 1 && "$output" == *"must enable at least one audit"* ]]; then
  printf 'ok   disabled Node policy fails validation\n'
else
  printf 'FAIL disabled Node policy: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

for version in true 1.0 '"1"' 2; do
  printf 'version = %s\n\n[[node]]\nproject = "web"\n' "$version" > "${fixture}/version.toml"
  status=0
  output=$(run_audit validate --config version.toml 2>&1) || status=$?
  if [[ "$status" == 1 && "$output" == *"version.toml: version must be 1" ]]; then
    printf 'ok   policy version %s fails validation\n' "$version"
  else
    printf 'FAIL policy version %s: exit %s\n%s\n' "$version" "$status" "$output" >&2
    failures=$((failures + 1))
  fi
done

cat > "${fixture}/duplicate-lockfile.toml" << 'TOML'
version = 1

[osv]
lockfiles = ["Cargo.lock", "./Cargo.lock"]
TOML
status=0
output=$(run_audit validate --config duplicate-lockfile.toml 2>&1) || status=$?
if [[ "$status" == 1 &&
  "$output" == "Security audit failed: osv.lockfiles contains a duplicate" ]]; then
  printf 'ok   lockfile aliases of one path fail validation\n'
else
  printf 'FAIL duplicate lockfile: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

# The octal bytes spell 3.12 in UTF-8 fullwidth digits
printf 'version = 1\n\n[[python]]\nproject = "python"\npython = "%s"\n' \
  "$(printf '\357\274\223.\357\274\221\357\274\222')" > "${fixture}/python-version.toml"
status=0
output=$(run_audit validate --config python-version.toml 2>&1) || status=$?
if [[ "$status" == 1 &&
  "$output" == "Security audit failed: python[0].python must be a major.minor version" ]]; then
  printf 'ok   non-ASCII Python version digits fail validation\n'
else
  printf 'FAIL Python version digits: exit %s\n%s\n' "$status" "$output" >&2
  failures=$((failures + 1))
fi

if ((failures > 0)); then
  printf '\n%s security audit test(s) failed\n' "$failures" >&2
  exit 1
fi

printf '\nAll security audit tests passed\n'
