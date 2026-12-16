#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# build.sh against the stub engines: the engine command line for each
# target and engine, how the engine is chosen, the push path and its
# credentials, and that the repository holds neither a token nor a registry
# host.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

US=$'\x1f'
build=$DEVENV_ROOT/build.sh
dockerfile=$DEVENV_ROOT/Dockerfile
versions=$DEVENV_ROOT/versions.env

# A made-up token, set through the environment only. No file outside tests/ may
# hold it.
token=tok-FAKE-0123456789abcdef
registry=registry.example:5000/team

# The push path's throwaway credential folder is made under TMPDIR.
export TMPDIR=$PWD/tmp
mkdir -p "$TMPDIR"
auth_pattern=$TMPDIR/devenv-auth.??????

# build.sh <args...> with a clean environment: the three registry variables and
# DEVENV_ENGINE unset unless the caller sets them. Sets out, err (files) and rc.
run() {
    rc=0
    env -u DEVENV_ENGINE -u DEVENV_REGISTRY -u DEVENV_REGISTRY_USER \
        -u DEVENV_REGISTRY_TOKEN "$@" >out 2>err || rc=$?
}

# The --build-arg words build.sh derives from versions.env, in file order.
buildargs() {
    local line
    while IFS= read -r line; do
        [[ -z $line || $line == '#'* ]] && continue
        printf '%s' "${US}--build-arg${US}$line"
    done <"$versions"
}

# The expected build record: engine, target, reference.
expect_build() {
    local line=$1${US}build${US}--file${US}$dockerfile${US}--target${US}$2${US}--tag${US}$3
    printf '%s%s%s%s\n' "$line" "$(buildargs)" "$US" "$DEVENV_ROOT"
}

# The recorded argv is $1, with the throwaway credential folder's random name
# read as AUTH.
log_is() {
    local got
    got=$(<"$DEVENV_ENGINE_LOG")
    got=${got//$auth_pattern/AUTH}
    [[ $got == "$1" ]] ||
        fail "$2: recorded argv differs: $(od -c "$DEVENV_ENGINE_LOG" | head -n 40)"
}

reset_log() { : >"$DEVENV_ENGINE_LOG"; }

# versions.env holds the build arguments, one KEY=VALUE per line.
for key in FEDORA_TAG QT_VERSION QT_COMMIT EMSDK_VERSION EMSDK_COMMIT QT_WASM_CONFIGURE AQTINSTALL_VERSION; do
    grep -q "^$key=." "$versions" || fail "versions.env lacks $key"
done

# The argv of each target and engine, the default tag and the explicit one.
for engine in docker podman; do
    for target in base full; do
        reset_log
        run bash "$build" "$target" --engine "$engine"
        [[ $rc -eq 0 ]] || fail "$engine $target: exit $rc: $(<err)"
        log_is "$(expect_build "$engine" "$target" "$target:f45")" "$engine $target"

        reset_log
        run bash "$build" "$target" --engine "$engine" --tag 2026-11
        [[ $rc -eq 0 ]] || fail "$engine $target --tag: exit $rc: $(<err)"
        log_is "$(expect_build "$engine" "$target" "$target:2026-11")" "$engine $target --tag"
    done
done

# --qt-wasm-install, for full only, adds the build argument QT_WASM_FORM=install
# after those of versions.env; without it the command line is the one above,
# and the Dockerfile's default form applies.
for engine in docker podman; do
    for args in "full --qt-wasm-install" "--qt-wasm-install full" "full --tag t3 --qt-wasm-install"; do
        reset_log
        # shellcheck disable=SC2086
        run bash "$build" $args --engine "$engine"
        [[ $rc -eq 0 ]] || fail "$engine $args: exit $rc: $(<err)"
        ref=full:f45
        [[ $args == *--tag* ]] && ref=full:t3
        expected=$(expect_build "$engine" full "$ref")
        log_is "${expected%"$US$DEVENV_ROOT"}$US--build-arg${US}QT_WASM_FORM=install$US$DEVENV_ROOT" "$engine $args"
    done
done
! grep -q 'QT_WASM_FORM' "$versions" || fail "versions.env sets QT_WASM_FORM, which only --qt-wasm-install passes"
grep -qxF 'ARG QT_WASM_FORM=build-tree' "$dockerfile" || fail "the Dockerfile's default QT_WASM_FORM is not build-tree"
for args in "base --qt-wasm-install" "--qt-wasm-install base --engine docker" \
    "--qt-wasm-install" "full --qt-wasm-install=1"; do
    reset_log
    # shellcheck disable=SC2086
    run bash "$build" $args
    [[ $rc -eq 2 ]] || fail "'$args' was not refused with 2: exit $rc"
    [[ -s err ]] || fail "'$args' was refused without a message"
    [[ ! -s $DEVENV_ENGINE_LOG ]] || fail "'$args' ran an engine"
done
grep -qF -- '--qt-wasm-install' <(bash "$build" --help) || fail "the usage does not name --qt-wasm-install"

# Options and the target may come in either order.
reset_log
run bash "$build" --tag t1 --engine docker full
[[ $rc -eq 0 ]] || fail "options before the target: exit $rc: $(<err)"
log_is "$(expect_build docker full full:t1)" "options before the target"

# A registry in the environment prefixes the reference of a plain build.
reset_log
run env DEVENV_REGISTRY="$registry" bash "$build" base --engine podman
[[ $rc -eq 0 ]] || fail "registry prefix: exit $rc: $(<err)"
log_is "$(expect_build podman base "$registry/base:f45")" "registry prefix"

# The build fails when the engine does.
reset_log
run env DEVENV_STUB_EXIT=7 bash "$build" base --engine docker
[[ $rc -ne 0 ]] || fail "a failing engine build exited 0"

# Engine choice: --engine, else DEVENV_ENGINE, else podman, else docker.
reset_log
run bash "$build" base
[[ $rc -eq 0 ]] || fail "default engine: exit $rc: $(<err)"
log_is "$(expect_build podman base base:f45)" "podman is preferred when both exist"

reset_log
run env DEVENV_ENGINE=docker bash "$build" base
[[ $rc -eq 0 ]] || fail "DEVENV_ENGINE: exit $rc: $(<err)"
log_is "$(expect_build docker base base:f45)" "DEVENV_ENGINE"

reset_log
run env DEVENV_ENGINE=docker bash "$build" base --engine podman
[[ $rc -eq 0 ]] || fail "--engine over DEVENV_ENGINE: exit $rc: $(<err)"
log_is "$(expect_build podman base base:f45)" "--engine beats DEVENV_ENGINE"

# One engine on PATH: it is chosen. The folders hold that engine and bash, the
# host PATH is not behind them.
tools=$PWD/tools
mkdir -p "$tools/only-docker" "$tools/only-podman" "$tools/none"
ln -s "$(command -v docker)" "$tools/only-docker/docker"
ln -s "$(command -v podman)" "$tools/only-podman/podman"
# The stubs start with `env bash`.
ln -s "$BASH" "$tools/only-docker/bash"
ln -s "$BASH" "$tools/only-podman/bash"
reset_log
run env PATH="$tools/only-docker" "$BASH" "$build" base
[[ $rc -eq 0 ]] || fail "docker only: exit $rc: $(<err)"
log_is "$(expect_build docker base base:f45)" "docker only"
reset_log
run env PATH="$tools/only-podman" "$BASH" "$build" base
[[ $rc -eq 0 ]] || fail "podman only: exit $rc: $(<err)"
log_is "$(expect_build podman base base:f45)" "podman only"

# No engine: a message, a non-zero exit, nothing run.
reset_log
run env PATH="$tools/none" "$BASH" "$build" base
[[ $rc -ne 0 ]] || fail "no engine: exit 0"
[[ -s err ]] || fail "no engine: no message"
[[ ! -s $DEVENV_ENGINE_LOG ]] || fail "no engine: something ran"

# A named engine that is not on PATH refuses too.
reset_log
run env PATH="$tools/only-docker" "$BASH" "$build" base --engine podman
[[ $rc -ne 0 && -s err && ! -s $DEVENV_ENGINE_LOG ]] || fail "absent --engine podman not refused"

# Refusals run no engine: an unknown target, no target, an unknown engine, an
# unknown option, a tag or an engine that would read as an option.
for args in "" "nope" "base extra" "base --engine rkt" "base --tag" "base --tag -x" \
    "base --tag a/b" "base --tag $(printf 'a\nb')" "base --engine" "base --frobnicate" \
    "--push"; do
    reset_log
    # shellcheck disable=SC2086
    run bash "$build" $args
    [[ $rc -ne 0 ]] || fail "'$args' was not refused"
    [[ -s err ]] || fail "'$args' was refused without a message"
    [[ ! -s $DEVENV_ENGINE_LOG ]] || fail "'$args' ran an engine"
done
for args in "--tag" "--engine"; do
    reset_log
    run bash "$build" base "$args" ''
    [[ $rc -ne 0 && -s err && ! -s $DEVENV_ENGINE_LOG ]] || fail "an empty value of $args not refused"
done
for bad in https://registry.example/team registry.example//x registry.example:abc/x \
    Registry.example/team registry.example/Team registry.example/ registry.example: \
    -registry.example registry.example/-x 'registry.example/a b' registry.example/..; do
    reset_log
    run env DEVENV_REGISTRY="$bad" bash "$build" base --engine docker
    [[ $rc -ne 0 && -s err && ! -s $DEVENV_ENGINE_LOG ]] || fail "registry '$bad' not refused"
done
for good in registry.example registry.example:5000 localhost:5000/team registry.example/a/b-c_d.e; do
    reset_log
    run env DEVENV_REGISTRY="$good" bash "$build" base --engine docker
    [[ $rc -eq 0 ]] || fail "registry '$good' refused: $(<err)"
done
reset_log
run env DEVENV_ENGINE=rkt bash "$build" base
[[ $rc -ne 0 && -s err && ! -s $DEVENV_ENGINE_LOG ]] || fail "DEVENV_ENGINE=rkt not refused"
reset_log
run bash "$build" base --tag $'a\nb'
[[ $rc -ne 0 && -s err && ! -s $DEVENV_ENGINE_LOG ]] || fail "a tag with a newline not refused"

# --push needs the registry, the user and the token; each missing one refuses
# before any engine runs, and the message names the variable.
full_env=(DEVENV_REGISTRY="$registry" DEVENV_REGISTRY_USER=builder
    DEVENV_REGISTRY_TOKEN="$token")
for missing in DEVENV_REGISTRY DEVENV_REGISTRY_USER DEVENV_REGISTRY_TOKEN; do
    for empty in unset empty; do
        vars=()
        for kv in "${full_env[@]}"; do
            if [[ ${kv%%=*} == "$missing" ]]; then
                [[ $empty == empty ]] && vars+=("$missing=")
            else
                vars+=("$kv")
            fi
        done
        reset_log
        run env "${vars[@]}" bash "$build" base --engine docker --tag t1 --push
        [[ $rc -ne 0 ]] || fail "--push with $missing $empty exited 0"
        grep -q "$missing" err || fail "--push with $missing $empty: message lacks the name: $(<err)"
        [[ ! -s $DEVENV_ENGINE_LOG ]] || fail "--push with $missing $empty ran an engine"
        ! grep -qF "$token" out err || fail "the token was printed"
    done
done

# The push path: login with the token on stdin, build, push. The token is in no
# argument, in no output.
for engine in docker podman; do
    reset_log
    run env "${full_env[@]}" bash "$build" full --engine "$engine" --tag t2 --push
    [[ $rc -eq 0 ]] || fail "$engine --push: exit $rc: $(<err)"
    ref=$registry/full:t2
    login=--username=builder${US}--password-stdin${US}registry.example:5000
    push=$ref
    if [[ $engine == podman ]]; then
        login=--username=builder${US}--authfile=AUTH/auth.json${US}--password-stdin${US}registry.example:5000
        push=--authfile=AUTH/auth.json${US}$ref
    fi
    log_is "$engine${US}login${US}$login
$(expect_build "$engine" full "$ref")
$engine${US}push${US}$push" "$engine --push"
    ! grep -qF "$token" "$DEVENV_ENGINE_LOG" || fail "$engine: the token is in an argument"
    ! grep -qF "$token" out err || fail "$engine: the token was printed"
done

# The push builds with the option too.
reset_log
run env "${full_env[@]}" bash "$build" full --engine docker --tag t2 --push --qt-wasm-install
[[ $rc -eq 0 ]] || fail "--push --qt-wasm-install: exit $rc: $(<err)"
expected=$(expect_build docker full "$registry/full:t2")
log_is "docker${US}login${US}--username=builder${US}--password-stdin${US}registry.example:5000
${expected%"$US$DEVENV_ROOT"}$US--build-arg${US}QT_WASM_FORM=install$US$DEVENV_ROOT
docker${US}push${US}$registry/full:t2" "--push --qt-wasm-install"

# --push without --tag is refused before anything runs, whatever the order of
# the arguments and with the registry environment complete; the message names
# --tag. The default tag is for a local build only, and a tag that equals it,
# given explicitly, is pushed.
for args in "base --push" "--push full --engine docker" "base --engine podman --push"; do
    reset_log
    # shellcheck disable=SC2086
    run env "${full_env[@]}" bash "$build" $args
    [[ $rc -eq 2 ]] || fail "'$args' without --tag: exit $rc, not the refusal 2"
    grep -qF -- '--push needs an explicit --tag' err || fail "'$args' without --tag: the message does not name --tag: $(<err)"
    [[ ! -s $DEVENV_ENGINE_LOG ]] || fail "'$args' without --tag ran an engine"
    [[ -z $(ls -A "$TMPDIR") ]] || fail "'$args' without --tag made a login folder"
    ! grep -qF "$token" out err || fail "'$args' without --tag printed the token"
done
reset_log
run env "${full_env[@]}" bash "$build" base --engine docker --tag f45 --push
[[ $rc -eq 0 ]] || fail "an explicit --tag f45 --push: exit $rc: $(<err)"
log_is "docker${US}login${US}--username=builder${US}--password-stdin${US}registry.example:5000
$(expect_build docker base "$registry/base:f45")
docker${US}push${US}$registry/base:f45" "an explicit --tag f45 --push"
grep -qF -- '--push    log in to the registry, build, then push the image. It needs' <(bash "$build" --help) ||
    fail "the usage does not say that --push needs --tag"

# A registry with no path is its own login host.
reset_log
run env DEVENV_REGISTRY=registry.example DEVENV_REGISTRY_USER=builder \
    DEVENV_REGISTRY_TOKEN="$token" bash "$build" base --engine docker --tag t1 --push
[[ $rc -eq 0 ]] || fail "bare registry host: exit $rc: $(<err)"
log_is "docker${US}login${US}--username=builder${US}--password-stdin${US}registry.example
$(expect_build docker base registry.example/base:t1)
docker${US}push${US}registry.example/base:t1" "bare registry host"

# A failing login stops everything: no build, no push.
reset_log
run env "${full_env[@]}" DEVENV_STUB_EXIT=1 bash "$build" base --engine docker --tag t1 --push
[[ $rc -ne 0 ]] || fail "a failing login exited 0"
[[ $(wc -l <"$DEVENV_ENGINE_LOG") -eq 1 ]] || fail "work went on after a failed login"
! grep -qF "$token" out err || fail "a failed login printed the token"

# An engine of the test's own, for what the shared stub cannot show. It runs as
# docker or podman, writes the credentials the way the real engines do (docker
# to $DOCKER_CONFIG, else $HOME/.docker; podman to --authfile, else
# $XDG_RUNTIME_DIR/containers), refuses a push that finds none, and dumps its
# environment, the mode of the credential folder and, for docker, the context it
# would use and the folder its contexts come from, one file per call, into
# $DEVENV_ENV_DIR. Docker with no credentials in its config picks a default
# credential store by itself; that is simulated by writing the token to
# $DEVENV_STORE_FILE.
own=$PWD/own
mkdir -p "$own"
cat >"$own/docker" <<'OWN'
#!/usr/bin/env bash
name=${0##*/}
line=$name
for arg in "$@"; do line+=$'\x1f'$arg; done
printf '%s\n' "$line" >>"$DEVENV_ENGINE_LOG"
call=$1
dump=$DEVENV_ENV_DIR/$(wc -l <"$DEVENV_ENGINE_LOG").$call
env | sort >"$dump"

authfile=
if [[ $name == docker ]]; then
    cfgdir=${DOCKER_CONFIG:-$HOME/.docker}
    authfile=$cfgdir/config.json
    context=${DOCKER_CONTEXT-}
    [[ -n $context || ! -f $authfile ]] ||
        context=$(jq -r '.currentContext // empty' "$authfile")
    {
        echo "CONTEXT=$context"
        echo "CONTEXTS=$(readlink -f "$cfgdir/contexts")"
    } >>"$dump"
else
    authfile=${XDG_RUNTIME_DIR:-/nonexistent}/containers/auth.json
    for arg in "$@"; do
        [[ $arg == --authfile=* ]] && authfile=${arg#--authfile=}
    done
fi
case $call in
login)
    cat >"$DEVENV_STDIN_FILE"
    mkdir -p "$(dirname "$authfile")"
    if [[ $name == docker ]]; then
        [[ ! -f $authfile ]] || echo "SEEDED=$(jq -c . "$authfile")" >>"$dump"
        [[ -f $authfile ]] || echo '{}' >"$authfile"
        if jq -e '(.auths // {}) | length > 0' "$authfile" >/dev/null; then
            jq --arg h "${@: -1}" --arg t "$(<"$DEVENV_STDIN_FILE")" \
                '.auths[$h] = {auth: $t}' "$authfile" >"$authfile.new"
            mv "$authfile.new" "$authfile"
        else
            cp "$DEVENV_STDIN_FILE" "$DEVENV_STORE_FILE"
        fi
    else
        cp "$DEVENV_STDIN_FILE" "$authfile"
    fi
    echo "AUTHDIR=$(dirname "$authfile") MODE=$(stat -c %a "$(dirname "$authfile")")" >>"$dump"
    [[ -z ${DEVENV_FAIL_LOGIN-} ]] || exit 6
    ;;
build)
    [[ -z ${DEVENV_FAIL_BUILD-} ]] || exit 5
    ;;
push)
    [[ -f $authfile ]] || exit 9
    [[ $name != docker ]] || jq -e '.auths | length > 0' "$authfile" >/dev/null || exit 9
    [[ -z ${DEVENV_FAIL_PUSH-} ]] || exit 7
    ;;
esac
if [[ -n ${DEVENV_HANG-} && $call == "$DEVENV_HANG" ]]; then
    : >"$DEVENV_HANG_MARK"
    sleep 3
fi
exit 0
OWN
chmod +x "$own/docker"
ln -s docker "$own/podman"

fakehome=$PWD/home
envdir=$PWD/envs
own_env=(PATH="$own:$PATH" DEVENV_STDIN_FILE="$PWD/stdin" DEVENV_ENV_DIR="$envdir"
    DEVENV_STORE_FILE="$PWD/store" HOME="$fakehome" XDG_RUNTIME_DIR="$fakehome/run")
# The person's own docker login: a current context, a context folder, a login.
own_docker='{"currentContext":"rootless","auths":{"registry.example:5000":{"auth":"OWN"}}}' 

# own_run <args...>: build.sh against the own engine with the full push
# environment, fresh logs and a fake home holding the person's own logins.
own_prepare() {
    reset_log
    rm -rf "$envdir" "$fakehome"
    mkdir -p "$envdir" "$fakehome/.docker/contexts/meta/abc" "$fakehome/run/containers"
    rm -f store
    echo '{"Name":"rootless"}' >"$fakehome/.docker/contexts/meta/abc/meta.json"
    echo "$own_docker" >"$fakehome/.docker/config.json"
    echo own-podman >"$fakehome/run/containers/auth.json"
}
own_run() {
    own_prepare
    run env "${own_env[@]}" "$@"
}

# Nothing of the person's own logins changed and nothing was added to the home.
home_untouched() {
    [[ $(<"$fakehome/.docker/config.json") == "$own_docker" &&
        $(<"$fakehome/run/containers/auth.json") == own-podman ]] ||
        fail "$1: the person's own login was replaced"
    [[ $(find "$fakehome" -type f | wc -l) -eq 3 ]] || fail "$1: a file was added to the home"
    [[ ! -e store ]] || fail "$1: the token went to a default credential store"
}

# The token is in no recorded engine environment, no argv, no output.
token_nowhere() {
    ! grep -rqF "$token" "$envdir" || fail "$1: the token is in an engine's environment"
    ! grep -qF "$token" "$DEVENV_ENGINE_LOG" || fail "$1: the token is in an argument"
    ! grep -qF "$token" out err || fail "$1: the token was printed"
}

# The token arrives on stdin; the credentials go to a throwaway folder of mode
# 700 that is gone afterwards, and the person's own logins are untouched.
for engine in docker podman; do
    own_run "${full_env[@]}" bash "$build" base --engine "$engine" --tag t1 --push
    [[ $rc -eq 0 ]] || fail "$engine own engine --push: exit $rc: $(<err)"
    [[ $(<stdin) == "$token" ]] || fail "$engine: the token did not arrive on stdin"
    token_nowhere "$engine --push"
    home_untouched "$engine --push"
    shopt -s nullglob
    logins=("$envdir"/*.login)
    pushes=("$envdir"/*.push)
    builds=("$envdir"/*.build)
    shopt -u nullglob
    ((${#logins[@]} == 1 && ${#pushes[@]} == 1 && ${#builds[@]} == 1)) ||
        fail "$engine: not one login, build and push"
    mode=$(grep '^AUTHDIR=' "${logins[0]}")
    [[ $mode == "AUTHDIR=$TMPDIR/devenv-auth."*" MODE=700" ]] ||
        fail "$engine: the credentials did not go to a 700 folder under TMPDIR: $mode"
    if [[ $engine == docker ]]; then
        for f in "${logins[0]}" "${pushes[0]}"; do
            grep -q "^DOCKER_CONFIG=$TMPDIR/devenv-auth\." "$f" ||
                fail "docker: DOCKER_CONFIG does not name the throwaway folder in $f"
        done
        ! grep -q '^DOCKER_CONFIG=' "${builds[0]}" || fail "docker: the build runs with DOCKER_CONFIG"
        # The login finds credentials in the seeded config, so docker selects no
        # credential store, and the seed names none; login, build and push use
        # the person's current context and its context folder.
        seeded=$(sed -n 's/^SEEDED=//p' "${logins[0]}")
        jq -e '(.auths["registry.example:5000"] | type) == "object"' <<<"$seeded" >/dev/null ||
            fail "docker: the seeded config has no auths entry for the login host: $seeded"
        ! jq -e 'has("credsStore") or has("credHelpers")' <<<"$seeded" >/dev/null ||
            fail "docker: the seeded config selects a credential store: $seeded"
        for f in "${logins[0]}" "${builds[0]}" "${pushes[0]}"; do
            grep -qx 'CONTEXT=rootless' "$f" || fail "docker: $f does not use the person's context"
            grep -qx "CONTEXTS=$fakehome/.docker/contexts" "$f" ||
                fail "docker: $f does not use the person's context folder"
        done
    fi
    [[ -z $(ls -A "$TMPDIR") ]] || fail "$engine: the throwaway folder survived: $(ls -A "$TMPDIR")"
done

# The folder is gone after a failed login, a failed build and a failed push.
for failing in DEVENV_FAIL_LOGIN DEVENV_FAIL_BUILD DEVENV_FAIL_PUSH; do
    for engine in docker podman; do
        own_run "${full_env[@]}" "$failing=1" bash "$build" base --engine "$engine" --tag t1 --push
        [[ $rc -ne 0 ]] || fail "$engine $failing exited 0"
        home_untouched "$engine $failing"
        token_nowhere "$engine $failing"
        [[ -z $(ls -A "$TMPDIR") ]] || fail "$engine $failing: the throwaway folder survived"
    done
done
own_run "${full_env[@]}" DEVENV_FAIL_BUILD=1 bash "$build" base --engine docker --tag t1 --push
! grep -q "${US}push${US}" "$DEVENV_ENGINE_LOG" || fail "a failed build was pushed"

# An authdir in the caller's environment is not the script's: a run that stops
# before it makes its own login folder leaves the caller's folder alone.
mkdir -p mine
: >mine/keep
run env authdir="$PWD/mine" bash "$build" base --engine docker --tag t1 --push
[[ $rc -ne 0 ]] || fail "--push without credentials exited 0"
[[ -f mine/keep ]] || fail "an authdir of the caller's environment was removed"

# A signal during the run removes the folder too. TERM and HUP go to the script
# alone. Ctrl-C reaches the whole foreground process group: a background job
# ignores INT, so a small python3 starts the run in its own process group with
# INT restored and signals the group.

for sig in TERM HUP; do
for engine in docker podman; do
    own_prepare
    rm -f mark
    env "${own_env[@]}" "${full_env[@]}" DEVENV_HANG=build DEVENV_HANG_MARK="$PWD/mark" \
        bash "$build" base --engine "$engine" --tag t1 --push >out 2>err &
    pid=$!
    for _ in $(seq 100); do [[ -e mark ]] && break; sleep 0.1; done
    [[ -e mark ]] || fail "$engine: the build never started"
    [[ -n $(ls -A "$TMPDIR") ]] || fail "$engine: no throwaway folder while running"
    kill -"$sig" "$pid"
    { wait "$pid" && wrc=0 || wrc=$?; } 2>/dev/null
    [[ $wrc -ne 0 ]] || fail "$engine: a terminated run exited 0"
    [[ -z $(ls -A "$TMPDIR") ]] || fail "$engine: the folder survived SIG$sig"
done
done

own_prepare
rm -f mark
rc=0
env "${full_env[@]}" DEVENV_OWN="$own" DEVENV_STDIN_FILE="$PWD/stdin" \
    python3 -I - "$build" "$PWD/mark" "$envdir" "$fakehome" <<'PY' >out 2>err || rc=$?
import os, signal, subprocess, sys, time
build, mark, envdir, home = sys.argv[1:]
env = dict(os.environ, PATH=os.environ["DEVENV_OWN"] + ":" + os.environ["PATH"],
           DEVENV_STDIN_FILE=os.environ["DEVENV_STDIN_FILE"],
           DEVENV_ENV_DIR=envdir, HOME=home, XDG_RUNTIME_DIR=home + "/run",
           DEVENV_HANG="build", DEVENV_HANG_MARK=mark)
p = subprocess.Popen(["bash", build, "base", "--engine", "docker", "--tag", "t1", "--push"], env=env,
                     start_new_session=True,
                     preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
for _ in range(100):
    if os.path.exists(mark):
        break
    time.sleep(0.1)
else:
    p.kill()
    sys.exit("the build never started")
os.killpg(p.pid, signal.SIGINT)
sys.exit(0 if p.wait() != 0 else "an interrupted run exited 0")
PY
[[ $rc -eq 0 ]] || fail "SIGINT run: $(<err)"
[[ -z $(ls -A "$TMPDIR") ]] || fail "the folder survived SIGINT"

# A plain build with the token exported hands the engine no token.
own_run "${full_env[@]}" bash "$build" base --engine docker
[[ $rc -eq 0 ]] || fail "plain build with the token exported: exit $rc: $(<err)"
token_nowhere "plain build"
home_untouched "plain build"
[[ $(find "$envdir" -type f | wc -l) -eq 1 ]] || fail "plain build ran more than the build"

# An exported DOCKER_CONTEXT is honoured by login, build and push alike.
own_run "${full_env[@]}" DOCKER_CONTEXT=other bash "$build" base --engine docker --tag t1 --push
[[ $rc -eq 0 ]] || fail "DOCKER_CONTEXT: exit $rc: $(<err)"
for f in "$envdir"/*; do
    grep -qx 'CONTEXT=other' "$f" || fail "DOCKER_CONTEXT is not honoured in $f"
done

# Tracing and allexport, from the command line or SHELLOPTS, do not print the
# token or export it; nor does a variable of the caller's named like ours.
for mode in "bash -x" "SHELLOPTS=xtrace" "SHELLOPTS=allexport" "SHELLOPTS=xtrace:allexport" "token=junk"; do
    cmd=(bash)
    extra=()
    case $mode in
    "bash -x") cmd=(bash -x) ;;
    *=*) extra=("$mode") ;;
    esac
    own_run "${full_env[@]}" "${extra[@]}" "${cmd[@]}" "$build" base --engine docker --tag t1 --push
    [[ $rc -eq 0 ]] || fail "$mode: exit $rc: $(<err)"
    token_nowhere "$mode"
    home_untouched "$mode"
done

# Through a symlink the script takes its own folder's engine.sh, never one that
# sits next to the link, and no sourced file sees the token. A copy of the
# script alone, with no engine.sh beside it, is refused before an engine runs.
linked=$PWD/linked
rm -rf "$linked"
mkdir -p "$linked/bin" "$linked/lonely"
ln -s "$build" "$linked/bin/wb-build"
printf 'printf "%%s\n" "planted ${DEVENV_REGISTRY_TOKEN-} ${token-}" >"%s"\n' "$PWD/plant.mark" >"$linked/bin/engine.sh"
rm -f plant.mark
own_run "${full_env[@]}" bash "$linked/bin/wb-build" base --engine docker --tag t1 --push
[[ $rc -eq 0 ]] || fail "through a symlink: exit $rc: $(<err)"
[[ ! -e plant.mark ]] || fail "through a symlink the engine.sh next to the link ran: $(<plant.mark)"
token_nowhere "through a symlink"
cp "$build" "$linked/lonely/build.sh"
reset_log
run env "${full_env[@]}" bash "$linked/lonely/build.sh" base --engine docker --tag t1 --push
[[ $rc -ne 0 ]] && grep -q engine.sh err && [[ ! -s $DEVENV_ENGINE_LOG ]] || fail "engine.sh missing beside the script: not refused: $(<err)"

# CDPATH does not redirect the cd of the contexts link: the push finds docker's
# contexts through a relative DOCKER_CONFIG.
own_run "${full_env[@]}" CDPATH=. DOCKER_CONFIG=home/.docker bash "$build" base --engine docker --tag t1 --push
[[ $rc -eq 0 ]] || fail "CDPATH with a relative DOCKER_CONFIG: exit $rc: $(<err)"
for f in "$envdir"/*.login; do
    grep -qx "CONTEXTS=$fakehome/.docker/contexts" "$f" || fail "CDPATH: the contexts link is broken in $f: $(grep CONTEXTS "$f")"
done

# The working directory and CDPATH do not matter.
rc=0
(cd "$DEVENV_ROOT" && env CDPATH=. bash build.sh base --engine docker >"$OLDPWD/out" 2>"$OLDPWD/err") || rc=$?
[[ $rc -eq 0 ]] || fail "CDPATH=. from the repo root: exit $rc: $(<err)"

# The repository holds no token and no registry host. The files are the
# tracked and the not-ignored untracked ones; without git, every file but .git.
#  - The made-up token of this test is in no file outside tests/, and no file
#    outside tests/ holds a run of 32 or more hex digits (the shape of a forge
#    token); this catches a pasted token, not a made-up one of another shape.
#  - No file but the tests assigns a literal to a registry variable.
#  - build.sh and versions.env, the files that handle the registry, hold no URL,
#    address or host name. Other files that name download hosts, the Dockerfile
#    among them, are for review.
scan_tree() { # scan_tree <root> <file list: NUL-separated on stdin>
    local root=$1 f n=0
    while IFS= read -r -d '' f; do
        [[ -f $root/$f ]] || continue
        n=$((n + 1))
        [[ $f == tests/* ]] && continue
        ! grep -qF -- "$token" "$root/$f" || fail "$f holds the test's token"
        # The hex strings a file may hold are a pinned commit, in versions.env,
        # on a line of exactly the shape KEY=<40 lower-case hex> for one of two
        # keys (the qt5 and emsdk commits), the checksums of the simdjson and fmt
        # archives, in versions.env, on a line of exactly the shape
        # <KEY>=<64 lower-case hex> for one of two keys (SIMDJSON_SHA256 and
        # FMT_SHA256), and the image digests, in the publish workflow.
        # The filtered text is held in a variable: a pipe that closes early
        # would turn a failing writer into a pass.
        if [[ $f == versions.env ]]; then
            rest=$(grep -v -e '^\(QT_COMMIT\|EMSDK_COMMIT\)=[0-9a-f]\{40\}$' -e '^\(SIMDJSON_SHA256\|FMT_SHA256\)=[0-9a-f]\{64\}$' "$root/$f" || true)
            if grep -qE '[0-9a-fA-F]{32,}' <<<"$rest"; then fail "$f holds a long hex string"; fi
        elif [[ $f == .github/workflows/publish.yml ]]; then
            # The others are the digests the Syft and ORAS images are pinned
            # by, each on a line of exactly the shape
            # SYFT_IMAGE: ghcr.io/anchore/syft:v<version>@sha256:<64 lower-case hex>
            # ORAS_IMAGE: ghcr.io/oras-project/oras:v<version>@sha256:<64 lower-case hex>
            rest=$(grep -v -e '^      SYFT_IMAGE: ghcr\.io/anchore/syft:v[0-9.]*@sha256:[0-9a-f]\{64\}$' \
                -e '^      ORAS_IMAGE: ghcr\.io/oras-project/oras:v[0-9.]*@sha256:[0-9a-f]\{64\}$' "$root/$f" || true)
            if grep -qE '[0-9a-fA-F]{32,}' <<<"$rest"; then fail "$f holds a long hex string"; fi
        elif grep -qE '[0-9a-fA-F]{32,}' "$root/$f"; then
            fail "$f holds a long hex string"
        fi
        ! grep -qE 'DEVENV_REGISTRY(_USER|_TOKEN)?=[^[:space:]"]' "$root/$f" ||
            fail "$f assigns a registry variable"
    done
    ((n > 0)) || fail "no files scanned in $root"
    for f in build.sh versions.env; do
        ! grep -nE -- '[a-z]+://|[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|[A-Za-z0-9-]+\.(com|org|net|io|dev|local|lan|internal|example)\b' \
            "$root/$f" || fail "$f names a host"
    done
}
# The guard itself, on a made-up tree: a scan of a tree holding the build files
# only passes; each planted file below must fail it. A hex string that looks
# like a token fails wherever it is, however large the file is (the scan must
# not depend on a pipe closing early), and a commit line is excepted in
# versions.env alone.
guard_root=$PWD/guard
rm -rf "$guard_root"
mkdir -p "$guard_root"
cp "$DEVENV_ROOT/build.sh" "$DEVENV_ROOT/versions.env" "$guard_root/"
hex48=0123456789abcdef0123456789abcdef0123456789abcdef
hex64=${hex48}0123456789abcdef
hex40=${hex48:0:40}
guard_passes() { # guard_passes <file...>: scan_tree over these files of guard_root
    (printf '%s\0' "$@" | scan_tree "$guard_root") >/dev/null 2>&1
}
guard_passes build.sh versions.env || fail "the guard rejects the build files"
printf 'token=%s\n' "$hex48" >"$guard_root/small.txt"
{ printf 'token=%s\n' "$hex48"; seq 1 40000; } >"$guard_root/big.txt"
{ seq 1 40000; printf 'token=%s\n' "$hex48"; } >"$guard_root/big-last.txt"
for planted in small.txt big.txt big-last.txt; do
    ! guard_passes build.sh versions.env "$planted" ||
        fail "the guard passes a $planted with a token-like hex string"
done
cp "$guard_root/build.sh" "$guard_root/build.sh.orig"
# A 64-digit checksum line is excepted nowhere but the lines SIMDJSON_SHA256 and
# FMT_SHA256 of versions.env: not in build.sh, not in another file, not under
# another key.
printf 'SOME_SHA256=%s\n' "$hex64" >>"$guard_root/build.sh"
! guard_passes build.sh versions.env ||
    fail "the guard passes a checksum line in build.sh"
cp "$guard_root/build.sh.orig" "$guard_root/build.sh"
printf 'SOME_SHA256=%s\n' "$hex64" >"$guard_root/other.env"
! guard_passes build.sh versions.env other.env ||
    fail "the guard passes a checksum line in another file"
printf 'SOME_SHA256=%s\n' "$hex64" >>"$guard_root/versions.env"
! guard_passes build.sh versions.env ||
    fail "the guard passes a checksum line in versions.env"
sed -i '$d' "$guard_root/versions.env"
# Each of the two keys takes 64 hex digits in versions.env, nowhere else, and no
# other shape.
for key in SIMDJSON_SHA256 FMT_SHA256; do
    sed -i "/^$key=/d" "$guard_root/versions.env"
    printf '%s=%s\n' "$key" "$hex64" >>"$guard_root/versions.env"
    guard_passes build.sh versions.env || fail "the guard rejects a $key line in versions.env"
    sed -i '$d' "$guard_root/versions.env"
    printf '%s=%s\n' "$key" "$hex64" >>"$guard_root/build.sh"
    ! guard_passes build.sh versions.env || fail "the guard passes a $key line outside versions.env"
    cp "$guard_root/build.sh.orig" "$guard_root/build.sh"
    for shaped in "$key=${hex64}0" "$key=${hex64} " "${key,,}=$hex64" "$key=${hex64^^}" "$key=$hex40" "OTHER_SHA256=$hex64"; do
        printf '%s\n' "$shaped" >>"$guard_root/versions.env"
        ! guard_passes build.sh versions.env || fail "the guard passes the line '$shaped'"
        sed -i '$d' "$guard_root/versions.env"
    done
done
# A key that only contains the name of one is not excepted: the keys match
# whole.
for shaped in "FMT_SHA256X=$hex64" "XFMT_SHA256=$hex64" "SIMDJSON_SHA256_=$hex64" "FMT_SHA256SIMDJSON_SHA256=$hex64"; do
    printf '%s\n' "$shaped" >>"$guard_root/versions.env"
    ! guard_passes build.sh versions.env || fail "the guard passes the line '$shaped'"
    sed -i '$d' "$guard_root/versions.env"
done
# The two commit keys take 40 hex digits in versions.env, nowhere else,
# and no other shape or key.
for key in QT_COMMIT EMSDK_COMMIT; do
    printf '%s=%s\n' "$key" "$hex40" >>"$guard_root/versions.env"
    guard_passes build.sh versions.env || fail "the guard rejects a $key line in versions.env"
    sed -i '$d' "$guard_root/versions.env"
    printf '%s=%s\n' "$key" "$hex40" >>"$guard_root/build.sh"
    ! guard_passes build.sh versions.env || fail "the guard passes a $key line outside versions.env"
    cp "$guard_root/build.sh.orig" "$guard_root/build.sh"
    for shaped in "$key=${hex40}0" "$key=${hex40} " "${key,,}=$hex40" "$key=${hex40^^}" "$key=$hex64" "OTHER_COMMIT=$hex40"; do
        printf '%s\n' "$shaped" >>"$guard_root/versions.env"
        ! guard_passes build.sh versions.env || fail "the guard passes the line '$shaped'"
        sed -i '$d' "$guard_root/versions.env"
    done
done

if git -C "$DEVENV_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    git -C "$DEVENV_ROOT" ls-files -co --exclude-standard -z | scan_tree "$DEVENV_ROOT"
    # The same scan on a copy of the tree without .git, listed by find.
    copy=$PWD/copy
    mkdir -p "$copy"
    git -C "$DEVENV_ROOT" ls-files -co --exclude-standard -z |
        (cd "$DEVENV_ROOT" && xargs -0 cp --parents -t "$copy")
    root=$copy
else
    root=$DEVENV_ROOT
fi
(cd "$root" && find . -type f -not -path './.git/*' -printf '%P\0') | scan_tree "$root"

# The README's sentence on versions.env names what each of its keys pins, by
# the key's first word, and says it holds SHA-256s; its image table says what
# full builds for WebAssembly.
readme=$DEVENV_ROOT/README.md
holds=$(awk '/^`versions.env` holds/ { on = 1 } on && /^$/ { exit } on' "$readme" | tr -s ' \n' '  ')
[[ -n $holds ]] || fail "the README has no paragraph on what versions.env holds"
declare -A named=([FEDORA]=Fedora [QT]=Qt [EMSDK]=Emscripten [AQTINSTALL]=aqtinstall [SIMDJSON]=simdjson [FMT]=fmt)
while IFS='=' read -r key _; do
    [[ $key =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
    word=${named[${key%%_*}]:-}
    [[ -n $word ]] || fail "build_test.sh does not know what $key pins"
    grep -qw -- "$word" <<<"$holds" || fail "the README's sentence on versions.env does not name $word ($key)"
done <"$DEVENV_ROOT/versions.env"
grep -qF SHA-256 <<<"$holds" || fail "the README's sentence on versions.env does not say it holds SHA-256s"
grep -E '^\| `full` \|' "$readme" | grep -qw fmt || fail "the README's image table does not say full builds fmt for WebAssembly"
