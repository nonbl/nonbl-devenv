#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# Sourced by build.sh, which builds and pushes the images, and by sources.sh,
# which reads the pushed images: the choice of the container engine, the
# registry reference, and the push path with its credentials. Sourcing defines
# functions only. The sourcing script defines die and refuse (a message and exit
# 1; a message, its usage and exit 2), switches tracing and allexport off, and
# unsets DEVENV_REGISTRY_TOKEN, having read it into the variable token if it
# pushes, all before it sources this file: the token is never traced, and no
# sourced file or engine sees it in the environment. It also unsets authdir, so
# engine_cleanup removes only a folder that engine_login made.
#
# The credentials come from the environment only:
#
#   DEVENV_REGISTRY         the registry host, with an optional path, for
#                              example host:port/namespace
#   DEVENV_REGISTRY_USER    the user to log in as
#   DEVENV_REGISTRY_TOKEN   the password or token; it reaches the engine on
#                              standard input and is never an argument

# engine_choose: engine is the one named in engine (--engine), else DEVENV_ENGINE,
# else podman, else docker.
engine_choose() {
    if [[ -z $engine ]]; then
        engine=${DEVENV_ENGINE:-}
    fi
    case $engine in
    docker | podman)
        command -v "$engine" >/dev/null || die "$engine is not on PATH"
        ;;
    '')
        if command -v podman >/dev/null; then
            engine=podman
        elif command -v docker >/dev/null; then
            engine=docker
        else
            die "no container engine: install podman or docker, or name one with --engine"
        fi
        ;;
    *) refuse "unknown engine: $engine (docker or podman)" ;;
    esac
}

# engine_registry: registry is DEVENV_REGISTRY, which is empty or a host
# with an optional path.
engine_registry() {
    registry=${DEVENV_REGISTRY:-}
    if [[ -n $registry ]]; then
        [[ $registry != *://* ]] ||
            refuse "DEVENV_REGISTRY is a host with an optional path, without a scheme: $registry"
        # host[:port], then lower-case path components separated by single slashes.
        local host=${registry%%/*}
        local path=${registry:${#host}}
        local component='[a-z0-9]+([._-][a-z0-9]+)*'
        [[ $host =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]+)?$ ]] &&
            [[ -z $path || $path =~ ^(/$component)+$ ]] ||
            refuse "invalid DEVENV_REGISTRY (host[:port][/path], lower case): $registry"
    fi
}

# engine_login: logs in to the registry for a push. engine_env and push_args
# are what engine_push puts around the engine and its push; authdir is the
# throwaway folder, which engine_cleanup removes (the caller runs it at exit).
# The caller has set token and run engine_choose and engine_registry.
engine_login() {
    engine_env=()
    push_args=()
    local login_args=()
    local user=${DEVENV_REGISTRY_USER:-}
    local missing=()
    [[ -n $registry ]] || missing+=(DEVENV_REGISTRY)
    [[ -n $user ]] || missing+=(DEVENV_REGISTRY_USER)
    [[ -n $token ]] || missing+=(DEVENV_REGISTRY_TOKEN)
    ((${#missing[@]} == 0)) || die "--push needs ${missing[*]} in the environment"

    # The login lives in a folder of mode 700 that exists for this run: the
    # push token is never written to the person's own docker or podman login.
    # Podman finds it through --authfile on the login and the push. Docker
    # finds it through DOCKER_CONFIG on the login and the push (the build keeps
    # the person's own config, for the daemon and for pulling base images), so
    # that folder holds what docker would otherwise read from the person's:
    #  - a config.json whose "auths" names the login host, so docker selects no
    #    credential store of its own (pass, the keyring) and the login is
    #    written to this file;
    #  - the person's current context, and their contexts folder, so the push
    #    reaches the daemon the build used. An exported DOCKER_CONTEXT or
    #    DOCKER_HOST still decides, as it does for the build.
    authdir=
    authdir=$(mktemp -d "${TMPDIR:-/tmp}/devenv-auth.XXXXXX") || die "cannot make a folder for the login"
    if [[ $engine == docker ]]; then
        command -v jq >/dev/null || die "--push with docker needs jq"
        local own_config=${DOCKER_CONFIG:-${HOME:-/nonexistent}/.docker}
        local context=
        if [[ -f $own_config/config.json ]]; then
            context=$(jq -r '.currentContext // empty' "$own_config/config.json") ||
                die "cannot read $own_config/config.json"
        fi
        jq -n --arg host "${registry%%/*}" --arg context "$context" \
            '{auths: {($host): {}}} + (if $context == "" then {} else {currentContext: $context} end)' \
            >"$authdir/config.json" || die "cannot write the login folder"
        if [[ -d $own_config/contexts ]]; then
            ln -s -- "$(CDPATH= cd -- "$own_config/contexts" && pwd)" "$authdir/contexts" ||
                die "cannot link the docker contexts"
        fi
        engine_env=(env "DOCKER_CONFIG=$authdir")
    else
        login_args=("--authfile=$authdir/auth.json")
        push_args=("--authfile=$authdir/auth.json")
    fi

    "${engine_env[@]}" "$engine" login --username="$user" "${login_args[@]}" --password-stdin \
        "${registry%%/*}" <<<"$token" || die "$engine login failed"
}

# engine_push <image>: pushes it with the login of engine_login.
engine_push() {
    "${engine_env[@]}" "$engine" push "${push_args[@]}" "$1" || die "$engine push of $1 failed"
}

# engine_cleanup: removes the login folder, if there is one.
engine_cleanup() {
    [[ -z ${authdir:-} ]] || rm -rf -- "$authdir"
}
