#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# Runs every tests/*_test.sh, each by `bash` in its own temporary folder (the
# working directory), and exits non-zero when any test fails. Arguments name
# the tests to run instead of all of them (paths or bare file names).
#
# The contract a test relies on:
#
#   DEVENV_ROOT        the repo root.
#   DEVENV_ENGINE_LOG  a file, empty at the start, to which the stub
#                         docker and podman on PATH append one line per
#                         invocation: the engine's name, then each argument
#                         preceded by the unit separator (0x1f). `docker run
#                         a b` is recorded as "docker\x1frun\x1fa\x1fb". An
#                         argument holding a newline or 0x1f would forge or
#                         split a record: the stub then appends the single
#                         record "BADARG" instead and exits 64, whatever
#                         DEVENV_STUB_EXIT says.
#   DEVENV_STUB_STDOUT text the stub prints (default: nothing).
#   DEVENV_STUB_EXIT   the stub's exit status (default: 0); an invocation
#                         is recorded whatever its status.
#
# The stubs never run anything. The test sets the two DEVENV_STUB_*
# variables for the call it wants to fail or answer. The host PATH stays behind
# the stubs, so a test that needs "no engine found" sets its own PATH.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

if (($# > 0)); then
    tests=()
    for name in "$@"; do
        tests+=("$root/tests/$(basename "$name")")
    done
else
    tests=("$root"/tests/*_test.sh)
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failed=0
for test in "${tests[@]}"; do
    name=$(basename "$test")
    dir="$work/${name%.sh}"
    mkdir -p "$dir/bin"

    for engine in docker podman; do
        cat >"$dir/bin/$engine" <<'STUB'
#!/usr/bin/env bash
line=${0##*/}
for arg in "$@"; do
    if [[ $arg == *$'\n'* || $arg == *$'\x1f'* ]]; then
        echo BADARG >>"$DEVENV_ENGINE_LOG"
        exit 64
    fi
    line+=$'\x1f'$arg
done
printf '%s\n' "$line" >>"$DEVENV_ENGINE_LOG"
[[ -z ${DEVENV_STUB_STDOUT-} ]] || printf '%s\n' "$DEVENV_STUB_STDOUT"
exit "${DEVENV_STUB_EXIT:-0}"
STUB
        chmod +x "$dir/bin/$engine"
    done
    : >"$dir/engine.log"

    if (cd "$dir" &&
        env -u DEVENV_STUB_STDOUT -u DEVENV_STUB_EXIT \
            PATH="$dir/bin:$PATH" \
            DEVENV_ROOT="$root" \
            DEVENV_ENGINE_LOG="$dir/engine.log" \
            bash "$test"); then
        echo "PASS $name"
    else
        echo "FAIL $name"
        failed=$((failed + 1))
    fi
done

if ((failed > 0)); then
    echo "$failed test(s) failed" >&2
    exit 1
fi
echo "all ${#tests[@]} test(s) passed"
