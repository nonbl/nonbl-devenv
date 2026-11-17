#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# Every stage of every Dockerfile runs its RUN lines under bash with pipefail.
# The OCI image format Podman saves by default does not keep SHELL, so a stage
# built FROM an earlier stage or image loses it unless it states it again: each
# FROM is followed by the SHELL line before any RUN.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

shell='SHELL ["/bin/bash", "-o", "pipefail", "-c"]'

for dockerfile in "$DEVENV_ROOT"/Dockerfile; do
    [[ -f $dockerfile ]] || fail "missing $dockerfile"
    stage="" seen=0 stages=0
    while IFS= read -r line; do
        case $line in
            FROM\ *)
                stage=$line seen=0 stages=$((stages + 1))
                ;;
            "$shell")
                seen=1
                ;;
            RUN\ *)
                ((seen)) || fail "$dockerfile: a RUN in '$stage' comes before its SHELL line"
                ;;
        esac
    done <"$dockerfile"
    ((stages > 0)) || fail "$dockerfile has no FROM"
done

echo "shell test passed"
