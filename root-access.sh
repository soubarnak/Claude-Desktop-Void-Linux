# shellcheck shell=bash
# Root access for the steps of update.sh that need it: registering the repository and running xbps-install.
# Sourced by update.sh and tests/test-root-access.sh; it only defines functions and runs nothing.
# The caller defines die.
#
# Selection, done once:
#   1. Running as root: commands run directly, and CLAUDE_VOID_SU is ignored.
#   2. CLAUDE_VOID_SU set: that tool, given as one command name (looked up in PATH) or an absolute path, with no arguments.
#      It must accept the sudo calling convention, TOOL COMMAND ARGS...; sudo and doas both do.
#   3. Otherwise sudo if it is in PATH, then doas.
#   4. Otherwise it fails, and asks for sudo, doas, CLAUDE_VOID_SU, root, or --no-install.

su_tool=''
su_resolved=0

# find_exe NAME: print the absolute path of the executable file NAME names, or fail.
# Functions, aliases and builtins do not count.
find_exe() {
  local path
  path=$(command -v -- "$1" 2>/dev/null) || return 1
  case $path in /*) ;; *) return 1 ;; esac
  [ -f "$path" ] && [ -x "$path" ] || return 1
  printf '%s\n' "$path"
}

# resolve_root_cmd: choose how to run commands as root, and fail now if there is no way.
# Sets su_tool to the tool's absolute path, or to empty when already root.
resolve_root_cmd() {
  [ "$su_resolved" = 1 ] && return 0
  if [ "$(id -u)" -eq 0 ]; then
    su_tool=''
  elif [ -n "${CLAUDE_VOID_SU:-}" ]; then
    case $CLAUDE_VOID_SU in
      *[[:space:]]*) die "CLAUDE_VOID_SU='$CLAUDE_VOID_SU' must be one command name or absolute path, without arguments" ;;
    esac
    su_tool=$(find_exe "$CLAUDE_VOID_SU") \
      || die "CLAUDE_VOID_SU=$CLAUDE_VOID_SU: not found or not executable"
  elif ! su_tool=$(find_exe sudo) && ! su_tool=$(find_exe doas); then
    die "installing needs root: install sudo or doas, set CLAUDE_VOID_SU, run as root, or use --no-install"
  fi
  su_resolved=1
}

# as_root COMMAND [ARG...]: run COMMAND as root, and fail with a clear message if it fails.
as_root() {
  local status=0
  resolve_root_cmd
  if [ -n "$su_tool" ]; then
    "$su_tool" "$@" || status=$?
  else
    "$@" || status=$?
  fi
  [ "$status" = 0 ] || die "root command failed${su_tool:+ via $su_tool} (exit $status): $*"
}
