#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The base image without an engine: the Dockerfile's base stage, the
# devcontainer.metadata label and its source, the .dockerignore, and the smoke
# script smoke/base.sh. The Dockerfile is checked as text; the smoke
# script runs here against stub tools and compilers and a made-up home, which
# shows its logic and not the image. Building the image and running the smoke
# script in it is a by-hand step.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

images=$DEVENV_ROOT
dockerfile=$images/Dockerfile
versions=$images/versions.env
metadata=$images/devcontainer.metadata.json
smoke=$images/smoke/base.sh
ignore=$DEVENV_ROOT/.dockerignore

for f in "$dockerfile" "$versions" "$metadata" "$smoke" "$ignore"; do
    [[ -f $f ]] || fail "missing $f"
done
bash -n "$smoke" || fail "$smoke does not parse"

# The extensions the base image carries, by id. The OpenCode extension's id is
# the one the Visual Studio Marketplace lists for the OpenCode project.
extensions=(
    ms-vscode.cmake-tools
    llvm-vs-code-extensions.vscode-clangd
    ms-vscode.cpptools
    anthropic.claude-code
    sst-dev.opencode
)

# --- devcontainer.metadata.json ---------------------------------------

jq -e . "$metadata" >/dev/null || fail "$metadata is not JSON"
jq -e 'type == "array" and length == 1' "$metadata" >/dev/null ||
    fail "the metadata is not an array of one configuration"
[[ $(jq -r '.[0].remoteUser' "$metadata") == dev ]] || fail "remoteUser is not dev"
listed=$(jq -r '.[0].customizations.vscode.extensions | length' "$metadata")
((listed == ${#extensions[@]})) || fail "the metadata lists $listed extensions, not ${#extensions[@]}"
for id in "${extensions[@]}"; do
    jq -e --arg id "$id" '.[0].customizations.vscode.extensions | index($id) != null' "$metadata" >/dev/null ||
        fail "the metadata lacks the extension $id"
done
[[ $(jq -r '.[0].customizations.vscode.extensions | unique | length' "$metadata") -eq $listed ]] ||
    fail "the metadata lists an extension twice"

# --- the Dockerfile as text ---------------------------------------------------

# Logical lines of the Dockerfile: comment lines dropped, continuations joined.
logical() {
    grep -v '^[[:space:]]*#' "$dockerfile" |
        sed -e ':a' -e '/\\$/N; s/\\\n[[:space:]]*/ /; ta'
}
lines=$(logical)

# The base image is two stages, each from its FROM up to the next FROM:
# base-tools, on which every image is built, and base, which adds only the
# description of its environment. $stage is the two together.
tools_stage=$(awk '/^FROM / { on = ($0 ~ / AS base-tools$/) } on' <<<"$lines")
[[ $tools_stage == "FROM fedora:\${FEDORA_TAG} AS base-tools"* ]] ||
    fail "no stage base-tools from fedora:\${FEDORA_TAG}"
grep -q '^FROM ' <<<"$(tail -n +2 <<<"$tools_stage")" && fail "the base-tools stage holds another FROM"
base_stage=$(awk '/^FROM / { on = ($0 ~ / AS base$/) } on' <<<"$lines")
[[ $base_stage == $'FROM base-tools AS base\nSHELL ["/bin/bash", "-o", "pipefail", "-c"]\nCOPY --chmod=0644 NOTICE-base.txt /usr/share/doc/nonbl-devenv/NOTICE\nCOPY --chmod=0644 NOTICE-fedora.txt /usr/share/doc/nonbl-devenv/NOTICE-fedora\nCOPY environment/base.md /etc/devenv/environment.md'* ]] ||
    fail "the base stage is not base-tools with the base notice, the Fedora notice and the description of its environment: $base_stage"
[[ -z $(grep -Ev '^(FROM|SHELL|COPY) |^$' <<<"$base_stage") ]] ||
    fail "the base stage holds more than the description: $base_stage"
stage=$tools_stage$'\n'$base_stage
grep -q '^ARG FEDORA_TAG$' <<<"$(awk '/^FROM / { exit } { print }' <<<"$lines")" ||
    fail "FEDORA_TAG is not declared before the first FROM"
[[ $(grep -c '^FROM ' <<<"$lines") -ge 1 ]] || fail "no FROM"
while IFS= read -r from; do
    [[ $from == 'FROM fedora:${FEDORA_TAG} AS base-tools' || $from == 'FROM base-tools AS '* || $from == 'FROM qt-desktop AS qt-wasm' || $from == 'FROM qt-desktop AS full' ]] ||
        fail "a stage starts from something other than fedora:\${FEDORA_TAG}, base-tools or the desktop Qt stage: $from"
done < <(grep '^FROM ' <<<"$lines")

# Every build argument of versions.env is declared, or the engine warns that it
# was not consumed.
while IFS= read -r line; do
    [[ -z $line || $line == '#'* ]] && continue
    key=${line%%=*}
    grep -Eq "^ARG $key(=.*)?\$" <<<"$lines" || fail "versions.env's $key is not declared as an ARG"
done <"$versions"

# The label is the compact form of the metadata file.
label=$(sed -n "s/^LABEL devcontainer\.metadata='\(.*\)'\$/\1/p" <<<"$stage")
[[ -n $label ]] || fail "the base stage has no LABEL devcontainer.metadata='...'"
[[ $label == "$(jq -c . "$metadata")" ]] ||
    fail "the label differs from devcontainer.metadata.json: $label"

# The packages: every word of every dnf install line.
packages=$(grep -E '(^|[ &;])dnf install ' <<<"$stage" | tr ' ' '\n')
for p in gcc gcc-c++ clang lld llvm compiler-rt libasan libubsan libtsan cmake ninja-build \
    ccache git reuse clang-tools-extra gdb nodejs nodejs-npm mosquitto gcovr sudo \
    openssl-devel libsodium-devel libcurl-devel libicu-devel libpq-devel jemalloc-devel \
    brotli-devel zlib-ng-compat-devel pkgconf-pkg-config python3 python3-pyyaml jq curl \
    openssh-clients fmt-devel spdlog-devel gtest-devel gmock-devel; do
    grep -qxF "$p" <<<"$packages" || fail "the base stage installs no $p"
done
# The images carry Fedora 45's compilers and nothing older.
! grep -Eq '^(compat-|gcc-?[0-9]|gcc[0-9]|clang-?[0-9]|clang[0-9]|llvm-?[0-9])' <<<"$packages" ||
    fail "a versioned or compat compiler package is installed: $(grep -E '^(compat-|gcc-?[0-9]|clang-?[0-9]|llvm-?[0-9])' <<<"$packages")"
! grep -Eq 'apt(-get)?[[:space:]]+install' <<<"$stage" || fail "the base stage uses apt"

# Fedora's simdjson-devel exports SIMDJSON_DEVELOPMENT_CHECKS to every program
# that links it, so no stage installs it: the base-tools stage builds simdjson
# itself. The words of every dnf line of the whole file are checked.
! grep -E '(^|[ &;])dnf install ' <<<"$lines" | tr ' ' '\n' | grep -qxF simdjson-devel ||
    fail "a stage installs simdjson-devel"
simdjson_run=$(grep -E '^RUN .*github\.com/simdjson/simdjson/' <<<"$tools_stage" || true)
[[ -n $simdjson_run ]] || fail "the base-tools stage has no RUN that builds simdjson from its release"
[[ $(wc -l <<<"$simdjson_run") -eq 1 ]] || fail "the base-tools stage downloads simdjson in more than one RUN"
for needle in 'curl -fsSL -o ' \
    'https://github.com/simdjson/simdjson/archive/refs/tags/v${SIMDJSON_VERSION}.tar.gz' \
    'sha256sum -c' '${SIMDJSON_SHA256}' bsdtar \
    -DBUILD_SHARED_LIBS=ON -DSIMDJSON_DEVELOPMENT_CHECKS=OFF -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr/local \
    /usr/local/share/licenses/simdjson /etc/ld.so.conf.d/usr-local-lib64.conf ldconfig; do
    grep -qF -e "$needle" <<<"$simdjson_run" || fail "the simdjson RUN lacks $needle"
done
for licence in LICENSE LICENSE-MIT; do
    grep -qE "/$licence( |\$)" <<<"$simdjson_run" ||
        fail "the simdjson RUN does not install $licence"
done
# The loader finds libsimdjson.so under /usr/local/lib64 once its folder is
# listed and the cache is rebuilt, in that order.
[[ $simdjson_run == *"/usr/local/lib64"*"/etc/ld.so.conf.d/usr-local-lib64.conf"*"ldconfig"* ]] ||
    fail "the simdjson RUN does not list /usr/local/lib64 for the loader, then run ldconfig"
! grep -Eq 'cmake .*(FetchContent|DOWNLOAD)' <<<"$simdjson_run" || fail "the simdjson build fetches code"

# No agent command-line tool: the words appear only in the label and in the
# name of the home folder a dev container mounts the agent's state onto.
without_label=$(grep -v '^LABEL ' <<<"$stage" | sed 's#/home/dev/\.claude##g')
! grep -Eiq 'claude|opencode|anthropic' <<<"$without_label" ||
    fail "the base stage mentions an agent tool outside the label: $(grep -Ei 'claude|opencode|anthropic' <<<"$without_label")"

# The non-root user, uid 1000, with passwordless sudo.
grep -Eq 'useradd .*--uid 1000 .*dev|useradd .*-u 1000 .*dev' <<<"$stage" || fail "no useradd of dev with uid 1000"
grep -q 'NOPASSWD' <<<"$stage" || fail "dev has no passwordless sudo"
[[ $(grep '^USER ' <<<"$stage" | tail -n 1) == "USER dev" ]] || fail "the stage does not end as USER dev"

# Every home mount point exists, made while USER is dev so each is owned by dev.
mounts=(
    /home/dev/.cache/ccache
    /home/dev/.claude
    /home/dev/.config
    /home/dev/.vscode-server
    /home/dev/.local
    /home/dev/.shared/login
)
made=$(awk '$1 == "USER" { user = $2 } $1 == "RUN" && user == "dev" && /mkdir/' <<<"$stage")
for m in "${mounts[@]}"; do
    grep -qE "mkdir .*(^| )$m( |\$)" <<<"$made" || fail "$m is not made by a mkdir that runs as dev"
done
grep -q '^ENV PATH=/home/dev/.local/bin:' <<<"$stage" || fail "the tools folder is not on PATH"

# uv is Fedora's package, so its licence notices and its source come with the
# package. Nothing is piped from the network into a shell, and no pin is left
# for an installer.
grep -qE '^RUN dnf install .* uv( .*)? && dnf clean all$' <<<"$tools_stage" || fail "uv is not a package of the base-tools stage"
! grep -Eiq '(curl|wget)[^|&;]*\|' <<<"$lines" || fail "the Dockerfile pipes a download into another command"
! grep -q 'UV_' "$dockerfile" "$versions" || fail "a uv installer pin is left"

# The arguments no package layer uses come after all package layers, so a new
# value of one does not rebuild them.
lineno() { grep -nE "$1" <<<"$stage" | tail -n 1 | cut -d: -f1; }
last_dnf=$(lineno '(^|[ &;])dnf install ')
for key in SIMDJSON_VERSION SIMDJSON_SHA256 QT_VERSION QT_COMMIT EMSDK_VERSION EMSDK_COMMIT QT_WASM_CONFIGURE AQTINSTALL_VERSION; do
    at=$(lineno "^ARG $key(=.*)?\$")
    ((at > last_dnf)) || fail "ARG $key is declared before the layers that do not use it"
done

# Third-party hosts, by eye: only the base-tools stage names one, the host of
# the simdjson release (tests/full_test.sh checks the hosts of the whole file).
# The base stage names none. No private host, no registry, no token anywhere in
# the file. The label that links the image to its repository names a page, not
# a download.
hosts=$(grep -v '^LABEL org.opencontainers.image.source=' <<<"$tools_stage" | grep -oE '[a-z]+://[^/ "]+' | LC_ALL=C sort -u || true)
[[ $hosts == "https://github.com" ]] || fail "the base-tools stage names hosts other than https://github.com: $hosts"
hosts=$(grep -oE '[a-z]+://[^/ "]+' <<<"$base_stage" | LC_ALL=C sort -u || true)
[[ -z $hosts ]] || fail "the base stage names a host: $hosts"
! grep -Eiq 'rai''cho|token|--password|docker login|REGISTRY' "$dockerfile" ||
    fail "the Dockerfile names a private host, a registry or a credential"

# --- .dockerignore ------------------------------------------------------------

for p in .git .github; do
    grep -qxF "$p" "$ignore" || fail ".dockerignore lacks $p"
done

# --- smoke/base.sh -----------------------------------------------------

# What the script is meant to check, as text.
for needle in -std=c++23 -fsanitize=address -fsanitize=undefined -fsanitize=thread -fuse-ld=lld \
    g++ clang++ claude opencode devcontainer.metadata /usr/bin/uv \
    simdjson spdlog /usr/local/lib64/libsimdjson.so SIMDJSON_DEVELOPMENT_CHECKS \
    'find_package(simdjson CONFIG REQUIRED)' 'find_package(spdlog CONFIG REQUIRED)'; do
    grep -qF -e "$needle" "$smoke" || fail "the smoke script lacks $needle"
done
for m in "${mounts[@]}"; do
    rel=${m#/home/dev/}
    grep -qF "$rel" "$smoke" || fail "the smoke script does not check $rel"
done
for id in "${extensions[@]}"; do
    grep -qF "$id" "$smoke" || fail "the smoke script does not assert $id"
done

# The remaining checks run the script's sections against stand-ins.
work=$PWD/smoke
rm -rf "$work"
mkdir -p "$work"
export TMPDIR=$work

# Section: toolchains. Stub g++ and clang++ log their arguments; with -o they
# write a program that prints the line the real program prints, so the script's
# comparison of the output can be passed and failed.
expected_out="devenv smoke 42"
stubs=$work/compilers
mkdir -p "$stubs"
for cc in g++ clang++; do
    cat >"$stubs/$cc" <<'STUB'
#!/usr/bin/env bash
name=${0##*/}
printf '%s' "$name" >>"$SMOKE_CC_LOG"
for a in "$@"; do printf '\x1f%s' "$a" >>"$SMOKE_CC_LOG"; done
printf '\n' >>"$SMOKE_CC_LOG"
if [[ -n ${SMOKE_CC_FAIL:-} && " $* " == *" $SMOKE_CC_FAIL "* ]]; then
    exit 1
fi
out=
while (($# > 0)); do
    [[ $1 == -o ]] && out=$2
    shift
done
[[ -n $out ]] || exit 0
printf '#!/usr/bin/env bash\necho "%s"\n' "${SMOKE_PROGRAM_OUT-devenv smoke 42}" >"$out"
chmod +x "$out"
STUB
    chmod +x "$stubs/$cc"
done
# Behind the stubs the script finds only these system tools, so a tool the
# image must provide is not found on the host by accident.
sys=$work/sys
mkdir -p "$sys"
for t in bash env sh jq mktemp rm mkdir stat id find grep sed awk head tail sort cat tr cut \
    dirname basename readlink realpath ls true false uname sleep chmod ln mv cp wc tee xargs \
    diff printf getent; do
    src=$(command -v "$t") || continue
    ln -sf "$src" "$sys/$t"
done
base_path=$sys
# The same without jq, for the section that must find jq among the stubs.
nojq=$work/sys-nojq
mkdir -p "$nojq"
for t in "$sys"/*; do
    [[ ${t##*/} == jq ]] || ln -sf "$t" "$nojq/${t##*/}"
done

run_smoke() { # run_smoke <env...> -- <sections...>; sets rc, out, err
    local envs=()
    while [[ $1 != -- ]]; do
        envs+=("$1")
        shift
    done
    shift
    rc=0
    env "${envs[@]}" bash "$smoke" "$@" >"$work/out" 2>"$work/err" || rc=$?
}

cclog=$work/cc.log
: >"$cclog"
run_smoke PATH="$stubs:$base_path" SMOKE_CC_LOG="$cclog" -- toolchains
[[ $rc -eq 0 ]] || fail "toolchains with passing stubs: exit $rc: $(<"$work/err") $(<"$work/out")"
# Both compilers, five configurations each, all C++23.
for cc in g++ clang++; do
    for flag in none -fsanitize=address -fsanitize=undefined -fsanitize=thread -fuse-ld=lld; do
        n=$(awk -F'\x1f' -v cc="$cc" -v flag="$flag" '
            $1 == cc {
                std = 0; has = 0; plain = 1
                for (i = 2; i <= NF; i++) {
                    if ($i == "-std=c++23") std = 1
                    if ($i ~ /^-fsanitize=|^-fuse-ld=/) plain = 0
                    if ($i == flag) has = 1
                }
                if (std && ((flag == "none" && plain) || has)) n++
            }
            END { print n + 0 }' "$cclog")
        ((n >= 1)) || fail "$cc was not run with $flag and -std=c++23"
    done
done

# A compile that fails fails the script, naming the configuration.
for cc_flag in -fsanitize=thread -fuse-ld=lld -fsanitize=address -fsanitize=undefined; do
    : >"$cclog"
    run_smoke PATH="$stubs:$base_path" SMOKE_CC_LOG="$cclog" SMOKE_CC_FAIL="$cc_flag" -- toolchains
    [[ $rc -ne 0 ]] || fail "toolchains passed although a compile with $cc_flag failed"
    grep -qF -e "$cc_flag" "$work/err" "$work/out" || fail "the failure does not name $cc_flag"
done
# A program that prints the wrong thing fails the script.
: >"$cclog"
run_smoke PATH="$stubs:$base_path" SMOKE_CC_LOG="$cclog" SMOKE_PROGRAM_OUT=wrong -- toolchains
[[ $rc -ne 0 ]] || fail "toolchains passed although the program printed the wrong output"
# A missing compiler fails it.
mkdir -p "$work/onlygcc"
ln -s "$stubs/g++" "$work/onlygcc/g++"
run_smoke PATH="$work/onlygcc:$base_path" SMOKE_CC_LOG="$cclog" -- toolchains
[[ $rc -ne 0 ]] || fail "toolchains passed with no clang++"

# Section: tools. Each listed tool must run and print something.
tools=(cmake ninja ccache git reuse clang-format clang-tidy clangd gdb node npm mosquitto gcovr uv
    llvm-ar ld.lld jq python3)
tooldir=$work/tools
mkdir -p "$tooldir"
for t in "${tools[@]}"; do
    printf '#!/usr/bin/env bash\necho "%s 1.2.3"\n' "$t" >"$tooldir/$t"
    chmod +x "$tooldir/$t"
done
run_smoke PATH="$tooldir:$nojq" -- tools
[[ $rc -eq 0 ]] || fail "tools with every stub: exit $rc: $(<"$work/err") $(<"$work/out")"
for t in "${tools[@]}"; do
    mkdir -p "$work/without-$t"
    for u in "${tools[@]}"; do
        [[ $u == "$t" ]] || ln -sf "$tooldir/$u" "$work/without-$t/$u"
    done
    run_smoke PATH="$work/without-$t:$nojq" -- tools
    [[ $rc -ne 0 ]] || fail "tools passed without $t"
    grep -qF "$t" "$work/err" "$work/out" || fail "the failure does not name $t"
done
# A tool that prints no version fails the section.
for t in "${tools[@]}"; do
    mkdir -p "$work/blank-$t"
    for u in "${tools[@]}"; do
        ln -sf "$tooldir/$u" "$work/blank-$t/$u"
    done
    rm "$work/blank-$t/$t"
    printf '#!/usr/bin/env bash\necho nothing useful\n' >"$work/blank-$t/$t"
    chmod +x "$work/blank-$t/$t"
    run_smoke PATH="$work/blank-$t:$nojq" -- tools
    [[ $rc -ne 0 ]] || fail "tools passed with a $t that prints no version"
done
# A tool that exits non-zero fails the section.
printf '#!/usr/bin/env bash\nexit 3\n' >"$work/without-cmake/cmake"
chmod +x "$work/without-cmake/cmake"
run_smoke PATH="$work/without-cmake:$nojq" -- tools
[[ $rc -ne 0 ]] || fail "tools passed with a failing cmake"

# Section: mounts. Every mount point is a directory of dev's, under HOME.
home=$work/home
me=$(id -un)
mkdir -p "$home"
for m in "${mounts[@]}"; do mkdir -p "$home/${m#/home/dev/}"; done
run_smoke HOME="$home" SMOKE_USER="$me" PATH="$base_path" -- mounts
[[ $rc -eq 0 ]] || fail "mounts with every point: exit $rc: $(<"$work/err") $(<"$work/out")"
for m in "${mounts[@]}"; do
    rel=${m#/home/dev/}
    mv "$home/$rel" "$home/$rel.away"
    run_smoke HOME="$home" SMOKE_USER="$me" PATH="$base_path" -- mounts
    [[ $rc -ne 0 ]] || fail "mounts passed without $rel"
    grep -qF "$rel" "$work/err" "$work/out" || fail "the failure does not name $rel"
    mv "$home/$rel.away" "$home/$rel"
done
# A directory of another user's fails; so does a symlink in its place.
run_smoke HOME="$home" SMOKE_USER=nobody PATH="$base_path" -- mounts
[[ $rc -ne 0 ]] || fail "mounts passed for directories not owned by the image user"
mv "$home/.claude" "$home/.claude.away"
ln -s "$home/.claude.away" "$home/.claude"
run_smoke HOME="$home" SMOKE_USER="$me" PATH="$base_path" -- mounts
[[ $rc -ne 0 ]] || fail "mounts passed with a symlink for .claude"
rm "$home/.claude"
mv "$home/.claude.away" "$home/.claude"

# Section: agents. No claude or opencode binary on PATH or in the image.
agentdir=$work/agents
mkdir -p "$agentdir"
run_smoke HOME="$home" PATH="$agentdir:$base_path" -- agents
[[ $rc -eq 0 ]] || fail "agents with no agent tool: exit $rc: $(<"$work/err") $(<"$work/out")"
# An editor's extension may bring a claude binary of its own once an editor has
# attached; it is not part of the image. One anywhere else under the home is.
mkdir -p "$home/.vscode-server/extensions/x"
printf '#!/bin/sh\n' >"$home/.vscode-server/extensions/x/claude"
chmod +x "$home/.vscode-server/extensions/x/claude"
run_smoke HOME="$home" PATH="$agentdir:$base_path" -- agents
[[ $rc -eq 0 ]] || fail "agents failed on the editor's extension payload: $(<"$work/err")"
rm -rf "$home/.vscode-server/extensions"
for a in claude opencode; do
    mkdir -p "$home/.local/bin"
    printf '#!/bin/sh\n' >"$home/.local/bin/$a"
    chmod +x "$home/.local/bin/$a"
    run_smoke HOME="$home" PATH="$agentdir:$base_path" -- agents
    [[ $rc -ne 0 ]] || fail "agents passed with $a in the tools folder"
    rm "$home/.local/bin/$a"
    printf '#!/bin/sh\n' >"$agentdir/$a"
    chmod +x "$agentdir/$a"
    run_smoke HOME="$home" PATH="$agentdir:$base_path" -- agents
    [[ $rc -ne 0 ]] || fail "agents passed with a $a on PATH"
    grep -qF "$a" "$work/err" "$work/out" || fail "the failure does not name $a"
    rm "$agentdir/$a"
done

# The notice of the Fedora packages: installed by both images, says how to get
# a package's source, and names nothing private.
fedora_notice=$DEVENV_ROOT/NOTICE-fedora.txt
for needle in "dnf download --source" "SOURCERPM" "https://src.fedoraproject.org/" "https://koji.fedoraproject.org/koji/" "rpm -qa"; do
    grep -qF -e "$needle" "$fedora_notice" || fail "the Fedora notice lacks $needle"
done
! grep -Eiq 'rai''cho|git''ea|nonbl''-dev\b|nonbl''-ext|nonbl''-sdk|lib''nonbl' "$fedora_notice" || fail "the Fedora notice names something private"
for s in base full; do
    awk -v s="$s" '/^FROM / { on = ($0 ~ (" AS " s "$")) } on' <<<"$lines" |
        grep -qxF 'COPY --chmod=0644 NOTICE-fedora.txt /usr/share/doc/nonbl-devenv/NOTICE-fedora' ||
        fail "the stage $s does not install the Fedora notice"
done

# The notice of the base image: installed by the base stage as the notice, names
# simdjson with the version versions.env pins, its holder, its licences, where
# the licence files are and its source archive, points at the Fedora notice and
# names nothing private.
base_notice=$DEVENV_ROOT/NOTICE-base.txt
[[ -f $base_notice ]] || fail "no NOTICE-base.txt"
simdjson_version=$(sed -n 's/^SIMDJSON_VERSION=//p' "$versions")
[[ -n $simdjson_version ]] || fail "versions.env pins no SIMDJSON_VERSION"
[[ $(sed -n 's/^SIMDJSON_SHA256=//p' "$versions") =~ ^[0-9a-f]{64}$ ]] || fail "versions.env pins no SIMDJSON_SHA256 of 64 hex digits"
for needle in simdjson "https://github.com/simdjson/simdjson" "$simdjson_version" "Daniel Lemire and contributors" \
    "Apache-2.0" "MIT" /usr/local/share/licenses/simdjson/LICENSE /usr/local/share/licenses/simdjson/LICENSE-MIT \
    "https://github.com/simdjson/simdjson/archive/refs/tags/v$simdjson_version.tar.gz" NOTICE-fedora; do
    grep -qF -e "$needle" "$base_notice" || fail "the base notice lacks $needle"
done
! grep -Eiq 'rai''cho|git''ea|nonbl''-dev\b|nonbl''-ext|nonbl''-sdk|lib''nonbl' "$base_notice" || fail "the base notice names something private"
# It is the base image's notice and the closing part of every other image's,
# so its heading names the base image, as the full notice's names the full
# image, and each piece of software it builds has an entry headed by its name.
[[ $(head -n 1 "$base_notice") == 'nonbl-devenv, the base image' ]] ||
    fail "the base notice is not headed 'nonbl-devenv, the base image': $(head -n 1 "$base_notice")"
grep -qxF simdjson "$base_notice" || fail "the base notice has no entry headed simdjson"
grep -qxF 'COPY --chmod=0644 NOTICE-base.txt /usr/share/doc/nonbl-devenv/NOTICE' <<<"$base_stage" ||
    fail "the base stage does not install the base notice"

# Section: licences. No installed package is under the AGPL.
licdir=$work/lic
mkdir -p "$licdir" "$work/doc"
cp "$DEVENV_ROOT/NOTICE-fedora.txt" "$work/doc/NOTICE-fedora"
printf '#!/bin/sh\nprintf "bash\\tGPL-3.0-or-later\\nlibgs\\t%%s\\n" "${STUB_LICENCE:-AGPL-3.0-or-later}"\n' >"$licdir/rpm"
chmod +x "$licdir/rpm"
run_smoke HOME="$home" PATH="$licdir:$base_path" SMOKE_DOC_DIR="$work/doc" -- licences
[[ $rc -ne 0 ]] || fail "licences passed with an AGPL package"
grep -qF libgs "$work/err" || fail "the failure does not name the package"
run_smoke HOME="$home" PATH="$licdir:$base_path" SMOKE_DOC_DIR="$work/doc" STUB_LICENCE=MIT -- licences
[[ $rc -eq 0 ]] || fail "licences failed with no AGPL package: $(<"$work/err")"
run_smoke HOME="$home" PATH="$licdir:$base_path" SMOKE_DOC_DIR="$work/doc" STUB_LICENCE="AGPL-3.0-only AND MIT" -- licences
[[ $rc -ne 0 ]] || fail "licences passed with a compound AGPL expression"
printf '#!/bin/sh\nexit 1\n' >"$licdir/rpm"
run_smoke HOME="$home" PATH="$licdir:$base_path" SMOKE_DOC_DIR="$work/doc" -- licences
[[ $rc -ne 0 ]] || fail "licences passed when rpm fails"
# The notice must be installed and say where the source is.
run_smoke HOME="$home" PATH="$licdir:$base_path" SMOKE_DOC_DIR="$work/none" STUB_LICENCE=MIT -- licences
[[ $rc -ne 0 ]] || fail "licences passed with no Fedora notice"
printf 'Fedora\n' >"$work/doc/NOTICE-fedora"
printf '#!/bin/sh\nprintf "bash\\tGPL-3.0-or-later\\n"\n' >"$licdir/rpm"
run_smoke HOME="$home" PATH="$licdir:$base_path" SMOKE_DOC_DIR="$work/doc" -- licences
[[ $rc -ne 0 ]] || fail "licences passed with a Fedora notice that does not say where the source is"
rm -rf "$licdir"

# Section: libraries. A CMake project finds simdjson and spdlog by their
# configs, builds, runs, and loads the shared simdjson of /usr/local; the
# simdjson config carries no development checks; the loader's cache holds the
# shared simdjson of /usr/local, for a program without CMake's RUNPATH. The
# stubs stand for cmake, which builds a program that prints SMOKE_LIBS_OUT, for
# ldd, and for ldconfig, whose cache lists STUB_LDCONFIG_PATH; the made-up
# /usr/local is $localdir.
libstubs=$work/libstubs
localdir=$work/local
mkdir -p "$libstubs"
cat >"$libstubs/cmake" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == --build ]]; then
    [[ ${SMOKE_CMAKE_FAIL:-} != build ]] || { echo "ninja: build stopped" >&2; exit 1; }
    mkdir -p "$2"
    printf '#!/usr/bin/env bash\necho "%s"\n' "${SMOKE_LIBS_OUT-devenv libraries 1}" >"$2/libraries"
    chmod +x "$2/libraries"
    exit 0
fi
[[ ${SMOKE_CMAKE_FAIL:-} != configure ]] || { echo "Could not find a package configuration file provided by simdjson" >&2; exit 1; }
exit 0
STUB
cat >"$libstubs/ldd" <<'STUB'
#!/usr/bin/env bash
printf '\tlibsimdjson.so.31 => %s (0x00007f)\n\tlibc.so.6 => /lib64/libc.so.6 (0x00007f)\n' \
    "${STUB_LDD_PATH-/usr/local/lib64/libsimdjson.so.31}"
STUB
cat >"$libstubs/ldconfig" <<'STUB'
#!/usr/bin/env bash
[[ $* == -p ]] || exit 1
[[ -z ${STUB_LDCONFIG_FAIL:-} ]] || exit 1
echo "1234 libs found in cache \`/etc/ld.so.cache'"
for i in $(seq 1 2000); do
    printf '\tlibfiller%s.so.1 (libc6,x86-64) => /usr/lib64/libfiller%s.so.1\n' "$i" "$i"
done
[[ -z ${STUB_LDCONFIG_PATH-/usr/local/lib64/libsimdjson.so.31} ]] ||
    printf '\tlibsimdjson.so.31 (libc6,x86-64) => %s\n' "${STUB_LDCONFIG_PATH-/usr/local/lib64/libsimdjson.so.31}"
STUB
chmod +x "$libstubs/cmake" "$libstubs/ldd" "$libstubs/ldconfig"
reset_local() {
    rm -rf "$localdir"
    mkdir -p "$localdir/lib64/cmake/simdjson" "$localdir/share/licenses/simdjson"
    printf 'set(simdjson_VERSION 4.6.4)\n' >"$localdir/lib64/cmake/simdjson/simdjson-config.cmake"
    printf 'licence\n' >"$localdir/share/licenses/simdjson/LICENSE"
    printf 'licence\n' >"$localdir/share/licenses/simdjson/LICENSE-MIT"
}
run_libraries() { run_smoke PATH="$libstubs:$base_path" SMOKE_LOCAL_DIR="$localdir" "$@" -- libraries; }
reset_local
run_libraries
[[ $rc -eq 0 ]] || fail "libraries with a good image: exit $rc: $(<"$work/err") $(<"$work/out")"
run_libraries SMOKE_CMAKE_FAIL=configure
[[ $rc -ne 0 ]] || fail "libraries passed although the configure failed"
grep -qF -e simdjson -e configure "$work/err" || fail "the failure does not say the configure failed"
run_libraries SMOKE_CMAKE_FAIL=build
[[ $rc -ne 0 ]] || fail "libraries passed although the build failed"
run_libraries SMOKE_LIBS_OUT=wrong
[[ $rc -ne 0 ]] || fail "libraries passed although the program printed the wrong output"
# The program must load the simdjson of /usr/local, not another.
run_libraries STUB_LDD_PATH=/usr/lib64/libsimdjson.so.31
[[ $rc -ne 0 ]] || fail "libraries passed with a simdjson that is not /usr/local's"
grep -qF /usr/local/lib64/libsimdjson.so "$work/err" || fail "the failure does not name /usr/local/lib64/libsimdjson.so"
run_libraries STUB_LDD_PATH=
[[ $rc -ne 0 ]] || fail "libraries passed with an empty ldd path"
# The loader's cache must hold the simdjson of /usr/local: a program built
# without CMake's RUNPATH finds it only there.
run_libraries STUB_LDCONFIG_PATH=/usr/lib64/libsimdjson.so.31
[[ $rc -ne 0 ]] || fail "libraries passed with a loader cache that holds another simdjson"
grep -qF "loader's cache does not hold /usr/local/lib64/libsimdjson.so" "$work/err" ||
    fail "the failure does not say the loader's cache lacks /usr/local/lib64/libsimdjson.so: $(<"$work/err")"
run_libraries STUB_LDCONFIG_PATH=
[[ $rc -ne 0 ]] || fail "libraries passed with a loader cache that holds no simdjson"
run_libraries STUB_LDCONFIG_FAIL=1
[[ $rc -ne 0 ]] || fail "libraries passed although ldconfig -p fails"
# A config that carries the development checks fails.
printf 'target_compile_definitions(simdjson INTERFACE SIMDJSON_DEVELOPMENT_CHECKS)\n' \
    >"$localdir/lib64/cmake/simdjson/simdjsonTargets.cmake"
run_libraries
[[ $rc -ne 0 ]] || fail "libraries passed with a simdjson config that sets SIMDJSON_DEVELOPMENT_CHECKS"
grep -qF SIMDJSON_DEVELOPMENT_CHECKS "$work/err" || fail "the failure does not name SIMDJSON_DEVELOPMENT_CHECKS"
# Neither a missing config folder nor a missing licence file passes.
reset_local
rm -rf "$localdir/lib64/cmake/simdjson"
run_libraries
[[ $rc -ne 0 ]] || fail "libraries passed with no simdjson config folder"
for licence in LICENSE LICENSE-MIT; do
    reset_local
    rm "$localdir/share/licenses/simdjson/$licence"
    run_libraries
    [[ $rc -ne 0 ]] || fail "libraries passed without the simdjson $licence"
    grep -qF "$licence" "$work/err" || fail "the failure does not name $licence"
done
# No cmake fails it.
reset_local
run_smoke PATH="$base_path" SMOKE_LOCAL_DIR="$localdir" -- libraries
[[ $rc -ne 0 ]] || fail "libraries passed with no cmake"

# Section: label. DEVCONTAINER_METADATA carries the image's label.
good=$(jq -c . "$metadata")
run_smoke DEVCONTAINER_METADATA="$good" PATH="$base_path" -- label
[[ $rc -eq 0 ]] || fail "label with the real label: exit $rc: $(<"$work/err") $(<"$work/out")"
run_smoke -u DEVCONTAINER_METADATA PATH="$base_path" -- label
[[ $rc -ne 0 ]] || fail "label passed with no label"
run_smoke DEVCONTAINER_METADATA="not json" PATH="$base_path" -- label
[[ $rc -ne 0 ]] || fail "label passed with a label that is not JSON"
for id in "${extensions[@]}"; do
    changed=$(jq -c --arg id "$id" '.[0].customizations.vscode.extensions -= [$id]' "$metadata")
    run_smoke DEVCONTAINER_METADATA="$changed" PATH="$base_path" -- label
    [[ $rc -ne 0 ]] || fail "label passed without $id"
    grep -qF "$id" "$work/err" "$work/out" || fail "the failure does not name $id"
done
extra=$(jq -c '.[0].customizations.vscode.extensions += ["acme.extra"]' "$metadata")
run_smoke DEVCONTAINER_METADATA="$extra" PATH="$base_path" -- label
[[ $rc -ne 0 ]] || fail "label passed with an extra extension"
other=$(jq -c '.[0].remoteUser = "root"' "$metadata")
run_smoke DEVCONTAINER_METADATA="$other" PATH="$base_path" -- label
[[ $rc -ne 0 ]] || fail "label passed with another remoteUser"

# An unknown section is refused.
run_smoke PATH="$base_path" -- nonsense
[[ $rc -ne 0 ]] || fail "an unknown section was accepted"

# --- Each image's description of its environment ---
# base copies its own to /etc/devenv/environment.md; full writes its own,
# then the base image's, there.
desc=/etc/devenv/environment.md
grep -qxF "COPY environment/base.md $desc" <<<"$base_stage" || fail "the base stage does not copy environment/base.md to $desc"
if grep -qF environment <<<"$tools_stage"; then fail "the base-tools stage holds the description, so a change of its text rebuilds every image"; fi
squeezed() { tr -s ' ' <<<"$1"; }
for s in full; do
    text=$(squeezed "$(awk -v s="$s" '/^FROM / { on = ($0 ~ (" AS " s "$")) } on' <<<"$lines")")
    [[ -n $text ]] || fail "no stage $s"
    grep -qxF "COPY environment/$s.md environment/base.md /tmp/environment/" <<<"$text" &&
        grep -qF "{ cat /tmp/environment/$s.md; echo; cat /tmp/environment/base.md; } >$desc" <<<"$text" ||
        fail "the stage $s does not write environment/$s.md, then base.md, to $desc"
    [[ -f $DEVENV_ROOT/environment/$s.md ]] || fail "no environment/$s.md"
done
# The base description says how each library is found: simdjson, in
# /usr/local, by its CMake package configuration only, since Fedora's
# pkg-config does not search /usr/local; the list found with find_package or
# pkg-config does not name it.
base_desc=$(tr -s ' \n' '  ' <"$DEVENV_ROOT/environment/base.md")
grep -qF 'simdjson is a shared library in `/usr/local`, built without development checks, and found with `find_package` only:' <<<"$base_desc" ||
    fail "environment/base.md does not say simdjson is found with find_package only"
pkgconfig_list=$(grep -o 'found with `find_package` or pkg-config[^.]*\.' <<<"$base_desc" || true)
[[ -n $pkgconfig_list ]] || fail "environment/base.md has no list of the libraries found with find_package or pkg-config"
! grep -qF simdjson <<<"$pkgconfig_list" || fail "environment/base.md lists simdjson among the libraries pkg-config finds"
