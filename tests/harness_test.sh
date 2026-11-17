#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The harness puts a stub docker and podman first on PATH and records each
# invocation in the file named by DEVENV_ENGINE_LOG.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

US=$'\x1f'

[[ -d $DEVENV_ROOT/tests ]] || fail "DEVENV_ROOT does not name the repo"
[[ $(command -v docker) == "$(dirname "$(command -v podman)")/docker" ]] ||
    fail "docker and podman do not come from the same stub folder"

docker run --rm "an argument with spaces" "" >/dev/null
podman ps -a >/dev/null

expected="docker${US}run${US}--rm${US}an argument with spaces${US}
podman${US}ps${US}-a"
[[ $(<"$DEVENV_ENGINE_LOG") == "$expected" ]] ||
    fail "recorded argv differs: $(od -c "$DEVENV_ENGINE_LOG")"

# The stub's stdout and exit code come from the environment.
out=$(DEVENV_STUB_STDOUT=hello DEVENV_STUB_EXIT=3 docker info) && rc=0 || rc=$?
[[ $out == hello && $rc -eq 3 ]] || fail "stub stdout/exit not controllable: '$out' $rc"
[[ $(tail -n 1 "$DEVENV_ENGINE_LOG") == "docker${US}info" ]] ||
    fail "a failing invocation was not recorded"

# An argument holding a newline or 0x1f would forge or split a record: the stub
# records a BADARG line instead and exits 64, whatever DEVENV_STUB_EXIT says.
before=$(wc -l <"$DEVENV_ENGINE_LOG")
for bad in $'one\ntwo' "one${US}two"; do
    DEVENV_STUB_EXIT=0 docker run "$bad" >/dev/null && rc=0 || rc=$?
    [[ $rc -eq 64 ]] || fail "bad argument was not refused with 64: $rc"
    before=$((before + 1))
    [[ $(wc -l <"$DEVENV_ENGINE_LOG") -eq $before ]] ||
        fail "bad argument wrote more than one record: $(od -c "$DEVENV_ENGINE_LOG")"
    [[ $(tail -n 1 "$DEVENV_ENGINE_LOG") == BADARG ]] ||
        fail "no BADARG record: $(od -c "$DEVENV_ENGINE_LOG")"
done
