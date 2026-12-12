#!/usr/bin/env bash
# Regression tests for root-access.sh and for the early root check in update.sh.
# Needs no network and no real root: sudo, doas, id and the Void tools are stubs.
# Every case runs with a PATH of stubs plus a few linked tools, so a sudo or doas on the host cannot leak in.
# Runs on bash 3.2 and later, so it also works on macOS.
# shellcheck disable=SC2016 # single quotes defer expansion to eval and to the stubs, on purpose
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
real_bash=$(command -v bash)

# The real tools that root-access.sh, update.sh up to its first download, and the stubs use.
base=$work/base
mkdir -p "$base"
for tool in cat dirname env readlink true; do
  ln -s "$(type -P "$tool")" "$base/$tool"
done

# id reports FAKE_UID, so a case picks root or not.
cat > "$base/id" <<'EOF'
#!/bin/sh
[ "$1" = -u ] && echo "${FAKE_UID:-1000}"
EOF

# An escalation stub logs its name and arguments, then runs them, or fails when FAKE_FAIL=1.
stubs=$work/stubs
mkdir -p "$stubs"
cat > "$stubs/su" <<'EOF'
#!/bin/sh
echo "${0##*/} $*" >> "$LOG"
[ "${FAKE_FAIL:-0}" = 1 ] && exit 1
exec "$@"
EOF
for tool in sudo doas mysu; do
  cp "$stubs/su" "$stubs/$tool"
done
# Void tools for update.sh: the arch check passes, the tool check passes, and mktemp marks the first step after the root check.
printf '#!/bin/sh\necho x86_64\n' > "$stubs/xbps-uhelper"
for tool in curl gpg sha256sum ar tar xz zstd xbps-query xbps-rindex xbps-create; do
  printf '#!/bin/sh\nexit 0\n' > "$stubs/$tool"
done
printf '#!/bin/sh\necho mktemp >> "$LOG"\nexit 3\n' > "$stubs/mktemp"
chmod +x "$base/id" "$stubs"/*

# bin_with STUB...: make a fresh directory holding the named stubs, and print its path.
bin_with() {
  local dir stub
  dir=$(mktemp -d "$work/bin.XXXXXX")
  for stub in "$@"; do
    cp "$stubs/$stub" "$dir/"
  done
  printf '%s\n' "$dir"
}

# run_as_root BIN [VAR=VALUE...]: source root-access.sh in a clean environment and run `as_root true`.
# Sets out (stdout and stderr), status, and log (what the escalation stubs recorded).
run_as_root() {
  local bin=$1
  shift
  log=$bin/log
  : > "$log"
  status=0
  out=$(env -i PATH="$bin:$base" LOG="$log" ${1+"$@"} "$real_bash" -c '
    set -euo pipefail
    die() { printf "ERROR: %s\n" "$*" >&2; exit 1; }
    . "$1"
    as_root true
    echo "as_root returned"
  ' _ "$here/root-access.sh" 2>&1) || status=$?
}

# run_update BIN [VAR=VALUE...] [-- ARG...]: run a copy of update.sh, without git, in a clean environment.
# Sets out, status and log as run_as_root does.
run_update() {
  local bin=$1 vars=''
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    vars="$vars $1"
    shift
  done
  [ $# -gt 0 ] && shift
  log=$bin/log
  : > "$log"
  status=0
  # shellcheck disable=SC2086 # vars holds VAR=VALUE words without spaces
  out=$(env -i PATH="$bin:$base" LOG="$log" HOME="$work" $vars "$real_bash" "$app/update.sh" --no-self-update ${1+"$@"} 2>&1) || status=$?
}
app=$work/app
mkdir -p "$app"
cp "$here/update.sh" "$here/root-access.sh" "$app/"

passed=0 failed=0
# check NAME COMMAND...: count and report one assertion.
check() {
  local name=$1
  shift
  if "$@"; then
    passed=$((passed + 1))
    echo "PASS: $name"
  else
    failed=$((failed + 1))
    echo "FAIL: $name"
    printf '  status: %s\n  output: %s\n  log: %s\n' "$status" "$out" "$(cat "$log")"
  fi
}
ok() { [ "$status" = 0 ]; }
failed_with() { [ "$status" != 0 ] && [[ $out == *"$1"* ]]; }
used() { [ "$(cat "$log")" = "$1" ]; }
unused() { [ ! -s "$log" ]; }

# Automatic selection.
run_as_root "$(bin_with sudo)"
check "sudo only: uses sudo" eval 'ok && used "sudo true"'
run_as_root "$(bin_with doas)"
check "doas only: uses doas" eval 'ok && used "doas true"'
run_as_root "$(bin_with sudo doas)"
check "sudo and doas: prefers sudo" eval 'ok && used "sudo true"'

# Root needs no tool, and ignores CLAUDE_VOID_SU.
run_as_root "$(bin_with sudo doas)" FAKE_UID=0
check "root: runs directly" eval 'ok && unused && [[ $out == *"as_root returned"* ]]'
run_as_root "$(bin_with sudo doas)" FAKE_UID=0 CLAUDE_VOID_SU=doas
check "root: ignores CLAUDE_VOID_SU" eval 'ok && unused'
run_as_root "$(bin_with)" FAKE_UID=0
check "root: needs neither sudo nor doas" ok

# Explicit override.
run_as_root "$(bin_with sudo doas)" CLAUDE_VOID_SU=doas
check "CLAUDE_VOID_SU=doas: uses doas over sudo" eval 'ok && used "doas true"'
custom=$(bin_with mysu)
run_as_root "$(bin_with sudo)" CLAUDE_VOID_SU="$custom/mysu"
check "CLAUDE_VOID_SU=/abs/path: uses that path" eval 'ok && used "mysu true"'

# Missing or unusable executables.
run_as_root "$(bin_with)"
check "neither tool: fails asking for root" failed_with "installing needs root"
run_as_root "$(bin_with sudo)" CLAUDE_VOID_SU=doas
check "CLAUDE_VOID_SU names a missing tool: fails" eval 'failed_with "CLAUDE_VOID_SU=doas: not found" && unused'
run_as_root "$(bin_with sudo)" CLAUDE_VOID_SU="$work/nowhere/doas"
check "CLAUDE_VOID_SU names a missing path: fails" eval 'failed_with "not found or not executable" && unused'
noexec=$(bin_with)
printf '#!/bin/sh\n' > "$noexec/doas"
chmod -x "$noexec/doas"
run_as_root "$(bin_with sudo)" CLAUDE_VOID_SU="$noexec/doas"
check "CLAUDE_VOID_SU names a non-executable file: fails" eval 'failed_with "not found or not executable" && unused'
run_as_root "$(bin_with sudo)" CLAUDE_VOID_SU="sudo -n"
check "CLAUDE_VOID_SU with arguments: fails" eval 'failed_with "without arguments" && unused'

# Escalation failure.
run_as_root "$(bin_with sudo)" FAKE_FAIL=1
check "sudo fails: as_root fails with the tool and command" eval 'failed_with "via " && failed_with "sudo (exit 1): true" && [[ $out != *"as_root returned"* ]]'
run_as_root "$(bin_with doas)" FAKE_FAIL=1
check "doas fails: as_root fails with the tool and command" failed_with "doas (exit 1): true"

# update.sh checks for root before its first step that downloads or builds (mktemp), and only when installing.
void_tools="xbps-uhelper curl gpg sha256sum ar tar xz zstd xbps-query xbps-rindex xbps-create mktemp"
# shellcheck disable=SC2086 # split the tool list into stub names
run_update "$(bin_with $void_tools)"
check "update.sh, no root tool: stops before any download" eval 'failed_with "installing needs root" && unused'
# shellcheck disable=SC2086
run_update "$(bin_with $void_tools)" -- --no-install
check "update.sh --no-install, no root tool: goes on rootless" eval '[ "$status" = 3 ] && used mktemp'
# shellcheck disable=SC2086
run_update "$(bin_with $void_tools doas)"
check "update.sh, doas only: reports doas, then goes on" eval '[ "$status" = 3 ] && [[ $out == *"Root steps will run with "*"/doas"* ]] && used mktemp'
# shellcheck disable=SC2086
run_update "$(bin_with $void_tools sudo)" CLAUDE_VOID_SU=doas
check "update.sh, CLAUDE_VOID_SU missing: stops before any download" eval 'failed_with "CLAUDE_VOID_SU=doas: not found" && unused'
# shellcheck disable=SC2086
run_update "$(bin_with $void_tools)" FAKE_UID=0
check "update.sh as root: needs no tool, then goes on" eval '[ "$status" = 3 ] && [[ $out == *"already root"* ]] && used mktemp'

echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
