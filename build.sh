#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# Builds one stage of Dockerfile as an image, and with --push publishes
# it. The publish workflow runs it with --push, and a person may.

# The token passes through shell variables, so tracing and allexport stay off
# for the whole script, whether they came from the command line, SHELLOPTS or
# the environment; the token is then taken out of the environment before any
# engine can start, whichever target and options follow.
{ set +o xtrace +o allexport +o verbose; } 2>/dev/null
unset BASH_XTRACEFD
unset -v token authdir
token=${DEVENV_REGISTRY_TOKEN:-}
unset DEVENV_REGISTRY_TOKEN

set -euo pipefail

usage() {
    cat <<'USAGE'
usage: build.sh <target> [--tag TAG] [--push] [--engine docker|podman]
                      [--qt-wasm-install]

  target    base or full: a stage of Dockerfile and the name
            of the image.
  --tag     the image tag. Without it, for a local build only, the tag is f
            followed by FEDORA_TAG, e.g. f45.
  --push    log in to the registry, build, then push the image. It needs
            --tag, so that no push replaces a published image by default.
            The login is kept in a throwaway folder that is removed at exit;
            the engine's own login and credential store are left alone.
            Docker needs jq.
  --engine  the container engine. Without it: $DEVENV_ENGINE, else podman if it
            is on PATH, else docker.
  --qt-wasm-install
            full only: build Qt for WebAssembly out of tree and install it
            into /opt/qt-wasm, which then holds no Qt sources (the build
            argument QT_WASM_FORM=install). Without it, /opt/qt-wasm is Qt's
            build tree, sources included, and the image is larger.

The build arguments are the lines of versions.env, and QT_WASM_FORM
with --qt-wasm-install.

The image is named <registry>/<target>:<tag> when DEVENV_REGISTRY is set,
else <target>:<tag>. --push reads, from the environment only:

  DEVENV_REGISTRY         the registry host, with an optional path, for
                             example host:port/namespace
  DEVENV_REGISTRY_USER    the user to log in as
  DEVENV_REGISTRY_TOKEN   the password or token; it reaches the engine on
                             standard input and is never an argument
USAGE
}

die() {
    echo "build.sh: $*" >&2
    exit 1
}

refuse() {
    echo "build.sh: $*" >&2
    usage >&2
    exit 2
}

# The folder of the script itself, symlinks resolved: engine.sh is the file
# beside the script, never one beside a link to it.
self=${BASH_SOURCE[0]}
if [[ -L $self ]]; then
    self=$(readlink -f -- "$self") || die "cannot resolve the link $0"
fi
[[ $self == */* ]] || self=./$self
here=$(CDPATH= cd -P -- "${self%/*}" && pwd -P) || die "cannot find the folder of $0"
root=$here
[[ -f $here/engine.sh ]] || die "engine.sh is not beside the script: $here"
# shellcheck source=engine.sh
source "$here/engine.sh"
dockerfile=$root/Dockerfile
versions=$root/versions.env

target=
tag=
engine=
push=0
qt_wasm_install=0
while (($# > 0)); do
    case $1 in
    --tag | --engine)
        (($# >= 2)) || refuse "$1 needs a value"
        [[ -n $2 ]] || refuse "$1 needs a non-empty value"
        if [[ $1 == --tag ]]; then tag=$2; else engine=$2; fi
        shift 2
        ;;
    --push)
        push=1
        shift
        ;;
    --qt-wasm-install)
        qt_wasm_install=1
        shift
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    -*) refuse "unknown option: $1" ;;
    *)
        [[ -z $target ]] || refuse "more than one target: $target, $1"
        target=$1
        shift
        ;;
    esac
done

case $target in
base | full) ;;
'') refuse "no target" ;;
*) refuse "unknown target: $target" ;;
esac
if ((qt_wasm_install)) && [[ $target != full ]]; then
    refuse "--qt-wasm-install applies to the target full only, not $target"
fi
if ((push)) && [[ -z $tag ]]; then
    refuse "--push needs an explicit --tag; the default tag, f<FEDORA_TAG>, is for a local build only"
fi

# Build arguments: each KEY=VALUE line of versions.env, the value verbatim.
buildargs=()
fedora_tag=
while IFS= read -r line || [[ -n $line ]]; do
    [[ -z $line || $line == '#'* ]] && continue
    [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.+)$ ]] || die "versions.env: not KEY=VALUE: $line"
    [[ ${BASH_REMATCH[1]} != FEDORA_TAG ]] || fedora_tag=${BASH_REMATCH[2]}
    buildargs+=(--build-arg "$line")
done <"$versions" || die "cannot read $versions"
[[ -n $fedora_tag ]] || die "versions.env sets no FEDORA_TAG"
((!qt_wasm_install)) || buildargs+=(--build-arg QT_WASM_FORM=install)

[[ -n $tag ]] || tag=f$fedora_tag
[[ $tag =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || refuse "invalid tag: $tag"

engine_choose
engine_registry
if [[ -n $registry ]]; then
    image=$registry/$target:$tag
else
    image=$target:$tag
fi

if ((push)); then
    trap engine_cleanup EXIT
    engine_login
fi

"$engine" build --file "$dockerfile" --target "$target" --tag "$image" \
    "${buildargs[@]}" "$root" || die "$engine build of $image failed"

if ((push)); then
    engine_push "$image"
fi
