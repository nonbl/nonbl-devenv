#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The smoke check of the base image. It runs inside the image, as the image's
# user, and needs nothing from the repos: only the compilers, the tools and the
# image's own layout.
#
#   smoke/base.sh [section...]
#
# The sections, all of them when none is named:
#
#   toolchains  GCC and Clang each compile, link and run a C++23 program, also
#               under the address, undefined and thread sanitizers and linked
#               with lld.
#   tools       the build, lint and test tools each run and report a version.
#   libraries   a CMake project finds simdjson and spdlog by their configs,
#               builds and runs, and loads the shared simdjson of /usr/local,
#               which the loader's cache holds too, whose config carries no
#               SIMDJSON_DEVELOPMENT_CHECKS and whose licence files are
#               installed.
#   user        the image's user, sudo, uv, the tools folder
#               on PATH.
#   mounts      each home path a dev container mounts onto is a directory of the image's
#               user.
#   agents      no claude or opencode binary exists.
#   licences    no installed package carries an AGPL licence, and the notice
#               of the Fedora packages is installed.
#   label       the devcontainer.metadata label parses, names remoteUser dev
#               and lists exactly the extensions the image carries. A container
#               cannot read its own image's labels, so the caller passes the
#               label in DEVCONTAINER_METADATA:
#
#   label=$(docker image inspect \
#       --format '{{index .Config.Labels "devcontainer.metadata"}}' base:f45)
#   docker run --rm -v "$PWD/smoke:/smoke:ro" \
#       -e "DEVCONTAINER_METADATA=$label" base:f45 bash /smoke/base.sh
#
# SMOKE_USER names the image's user (default dev); SMOKE_LOCAL_DIR names the
# folder simdjson is installed under (default /usr/local). The exit status is non-zero
# when any check failed; every failed check is named on standard error.
set -uo pipefail

user=${SMOKE_USER:-dev}
failures=0

ok() { echo "ok: $*"; }
bad() {
    echo "FAIL: $*" >&2
    failures=$((failures + 1))
}

work=$(mktemp -d) || {
    echo "FAIL: cannot make a scratch folder" >&2
    exit 1
}
trap 'rm -rf -- "$work"' EXIT

# The extensions the image carries, by id.
extensions=(
    ms-vscode.cmake-tools
    llvm-vs-code-extensions.vscode-clangd
    ms-vscode.cpptools
    anthropic.claude-code
    sst-dev.opencode
)

# Home paths a dev container mounts onto, relative to the home.
mounts=(
    .cache/ccache
    .claude
    .config
    .vscode-server
    .local
    .shared/login
)

toolchains() {
    cat >"$work/smoke.cpp" <<'CPP'
#include <atomic>
#include <expected>
#include <format>
#include <iostream>
#include <string>
#include <thread>
#include <utility>

enum class Step : int { Add = 40, Extra = 2 };

static std::expected<int, std::string> checked(int value) {
    if (value < 0) {
        return std::unexpected("negative");
    }
    return value;
}

int main() {
    std::atomic<int> sum{0};
    std::thread first([&] { sum += std::to_underlying(Step::Add); });
    std::thread second([&] { sum += std::to_underlying(Step::Extra); });
    first.join();
    second.join();
    const auto result = checked(sum.load());
    if (!result) {
        return 1;
    }
    std::cout << std::format("devenv smoke {}", *result) << '\n';
    return 0;
}
CPP

    local compilers=(g++ clang++)
    # One entry per configuration: the flag, or "plain" for none.
    local configs=(plain -fsanitize=address -fsanitize=undefined -fsanitize=thread -fuse-ld=lld)
    local cc config flags exe out
    for cc in "${compilers[@]}"; do
        if ! command -v "$cc" >/dev/null; then
            bad "$cc is not on PATH"
            continue
        fi
        for config in "${configs[@]}"; do
            flags=()
            [[ $config == plain ]] || flags=("$config")
            exe=$work/smoke-${cc//[^a-z]/_}-${config//[^a-z]/_}
            if ! "$cc" -std=c++23 -O1 -g -Wall -Wextra -pthread "${flags[@]}" \
                "$work/smoke.cpp" -o "$exe" 2>"$work/compile.err"; then
                bad "$cc $config: the C++23 program does not compile and link: $(head -n 5 "$work/compile.err")"
                continue
            fi
            if ! out=$("$exe" 2>"$work/run.err"); then
                bad "$cc $config: the program fails: $(head -n 5 "$work/run.err")"
                continue
            fi
            if [[ $out != "devenv smoke 42" ]]; then
                bad "$cc $config: the program printed '$out'"
                continue
            fi
            ok "$cc $config compiles, links and runs a C++23 program"
        done
    done

    # The image carries one release of each compiler: the versioned names that
    # exist on PATH all carry one version.
    local family names
    for family in 'gcc' 'g\+\+' 'clang' 'clang\+\+'; do
        names=$(compgen -c | grep -E "^$family-[0-9]+\$" | sort -u || true)
        if [[ $(wc -l <<<"$names") -gt 1 ]]; then
            bad "more than one release of $family: $(tr '\n' ' ' <<<"$names")"
        fi
    done
}

# A tool runs with --version and prints a version number.
version_of() {
    local tool=$1 out
    shift
    if ! command -v "$tool" >/dev/null; then
        bad "$tool is not on PATH"
        return
    fi
    if ! out=$("$tool" "$@" 2>&1); then
        bad "$tool $*: exits non-zero"
        return
    fi
    if [[ ! $out =~ [0-9]+\.[0-9]+ ]]; then
        bad "$tool $*: prints no version: $out"
        return
    fi
    ok "$tool: $(grep -m 1 -E '[0-9]+\.[0-9]+' <<<"$out")"
}

tools() {
    local t
    for t in cmake ninja ccache git reuse clang-format clang-tidy clangd gdb node npm gcovr uv \
        llvm-ar ld.lld jq python3; do
        version_of "$t" --version
    done
    # The broker prints its version with -h and exits with a status of its own.
    if ! command -v mosquitto >/dev/null; then
        bad "mosquitto is not on PATH"
    elif [[ $(mosquitto -h 2>&1) =~ [0-9]+\.[0-9]+ ]]; then
        ok "mosquitto reports a version"
    else
        bad "mosquitto -h prints no version"
    fi
}

libraries() {
    local dir=$work/libraries local_dir=${SMOKE_LOCAL_DIR:-/usr/local}
    local cmake_dir=$local_dir/lib64/cmake/simdjson licences=$local_dir/share/licenses/simdjson
    local loaded=/usr/local/lib64/libsimdjson.so out file
    mkdir -p "$dir"
    cat >"$dir/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.25)
project(devenv_libraries CXX)
find_package(simdjson CONFIG REQUIRED)
find_package(spdlog CONFIG REQUIRED)
add_executable(libraries main.cpp)
target_compile_features(libraries PRIVATE cxx_std_23)
target_link_libraries(libraries PRIVATE simdjson::simdjson spdlog::spdlog)
CMAKE
    cat >"$dir/main.cpp" <<'CPP'
#include <simdjson.h>
#include <spdlog/spdlog.h>

#include <cstdint>
#include <string_view>

int main() {
    simdjson::ondemand::parser parser;
    const simdjson::padded_string json{std::string_view{R"({"a":1})"}};
    auto doc = parser.iterate(json);
    const std::int64_t a = doc["a"].get_int64().value();
    spdlog::set_pattern("%v");
    spdlog::info("devenv libraries {}", a);
    return 0;
}
CPP
    if ! command -v cmake >/dev/null; then
        bad "cmake is not on PATH"
        return
    fi
    if ! cmake -S "$dir" -B "$dir/build" -DCMAKE_BUILD_TYPE=Release >"$dir/configure.log" 2>&1; then
        bad "libraries: the CMake project does not find simdjson and spdlog: $(tail -n 5 "$dir/configure.log")"
        return
    fi
    if ! cmake --build "$dir/build" >"$dir/build.log" 2>&1; then
        bad "libraries: the CMake project does not build: $(tail -n 5 "$dir/build.log")"
        return
    fi
    if ! out=$("$dir/build/libraries" 2>"$dir/run.err"); then
        bad "libraries: the program fails: $(head -n 5 "$dir/run.err")"
    elif [[ $out != "devenv libraries 1" ]]; then
        bad "libraries: the program printed '$out'"
    else
        ok "a CMake project finds simdjson and spdlog, builds, and parses {\"a\":1}"
    fi
    if ldd "$dir/build/libraries" | grep -qF "$loaded"; then
        ok "the program loads $loaded"
    else
        bad "the program does not load $loaded: $(ldd "$dir/build/libraries" | grep simdjson || echo 'no simdjson')"
    fi
    # The program above finds simdjson through the RUNPATH CMake gives a build
    # tree; a program without one finds it through the loader's cache, to which
    # the image's /etc/ld.so.conf.d entry adds /usr/local/lib64. The cache is
    # read whole before it is searched, so that grep stopping at the first
    # match cannot fail the listing.
    local cache
    if ! cache=$(ldconfig -p 2>&1); then
        bad "ldconfig -p fails: $(head -n 3 <<<"$cache")"
    elif grep -qF "$loaded" <<<"$cache"; then
        ok "the loader's cache holds $loaded"
    else
        bad "the loader's cache does not hold $loaded: /usr/local/lib64 is not among the loader's folders"
    fi
    # Fedora's simdjson-devel would export the checks to every consumer.
    if [[ ! -d $cmake_dir ]]; then
        bad "the simdjson config folder is missing: $cmake_dir"
    elif grep -rqF SIMDJSON_DEVELOPMENT_CHECKS "$cmake_dir"; then
        bad "the simdjson config in $cmake_dir sets SIMDJSON_DEVELOPMENT_CHECKS"
    else
        ok "the simdjson config carries no SIMDJSON_DEVELOPMENT_CHECKS"
    fi
    for file in LICENSE LICENSE-MIT; do
        if [[ -s $licences/$file ]]; then
            ok "the simdjson $file is installed"
        else
            bad "the simdjson $file is missing: $licences/$file"
        fi
    done
}

user_section() {
    [[ $(id -un) == "$user" ]] && ok "runs as $user" || bad "runs as $(id -un), not $user"
    [[ $(id -u) -eq 1000 ]] && ok "uid 1000" || bad "uid is $(id -u), not 1000"
    sudo -n true 2>/dev/null && ok "passwordless sudo" || bad "sudo needs a password or is missing"
    [[ $(command -v uv || true) == /usr/bin/uv ]] && ok "uv is /usr/bin/uv" ||
        bad "uv is $(command -v uv || echo missing), not /usr/bin/uv"
    [[ :$PATH: == *":$HOME/.local/bin:"* ]] && ok "the tools folder is on PATH" ||
        bad "$HOME/.local/bin is not on PATH"
}

mounts_section() {
    local m path owner
    for m in "${mounts[@]}"; do
        path=$HOME/$m
        if [[ -L $path || ! -d $path ]]; then
            bad "$m is not a directory of the image: $path"
            continue
        fi
        owner=$(stat -c %U "$path")
        if [[ $owner != "$user" ]]; then
            bad "$m belongs to $owner, not $user"
            continue
        fi
        ok "$m exists and belongs to $user"
    done
}

agents() {
    local name found
    for name in claude opencode; do
        if command -v "$name" >/dev/null; then
            bad "$name is on PATH: $(command -v "$name")"
            continue
        fi
        # ~/.vscode-server holds the editor's extensions, installed when an
        # editor attaches; the image's own contents are everything else.
        found=$(find /usr /opt "$HOME" -path "$HOME/.vscode-server" -prune -o \
            \( -type f -o -type l \) -name "$name" -print 2>/dev/null | head -n 1)
        if [[ -n $found ]]; then
            bad "$name exists in the image: $found"
            continue
        fi
        ok "no $name binary"
    done
}

licences() {
    local agpl
    if ! agpl=$(rpm -qa --qf '%{NAME}\t%{LICENSE}\n' 2>"$work/rpm.err"); then
        bad "rpm cannot list the packages: $(tail -n 1 "$work/rpm.err")"
        return
    fi
    agpl=$(grep -i 'agpl' <<<"$agpl" | cut -f1 | sort | tr '\n' ' ')
    local notice=${SMOKE_DOC_DIR:-/usr/share/doc/nonbl-devenv}/NOTICE-fedora
    if [[ -s $notice ]] && grep -qF 'dnf download --source' "$notice"; then
        ok "the notice of the Fedora packages is installed"
    else
        bad "the notice of the Fedora packages is missing or does not say where the source is: $notice"
    fi
    if [[ -n $agpl ]]; then
        bad "packages under the AGPL are installed: $agpl"
    else
        ok "no package carries an AGPL licence"
    fi
}

label() {
    if [[ -z ${DEVCONTAINER_METADATA:-} ]]; then
        bad "DEVCONTAINER_METADATA is not set: pass the image's devcontainer.metadata label"
        return
    fi
    if ! jq -e . >/dev/null 2>&1 <<<"$DEVCONTAINER_METADATA"; then
        bad "the devcontainer.metadata label is not JSON"
        return
    fi
    # The label is an array of configurations, or one configuration.
    local configs='if type == "array" then . else [.] end'
    local users have id
    users=$(jq -r "$configs | map(.remoteUser // empty) | unique | join(\",\")" <<<"$DEVCONTAINER_METADATA")
    if [[ $users == dev ]]; then
        ok "remoteUser is dev"
    else
        bad "remoteUser is '$users', not dev"
    fi
    have=$(jq -r "$configs | map(.customizations.vscode.extensions // []) | add | sort | .[]" \
        <<<"$DEVCONTAINER_METADATA")
    for id in "${extensions[@]}"; do
        if grep -qxF -- "$id" <<<"$have"; then
            ok "the label lists $id"
        else
            bad "the label lacks the extension $id"
        fi
    done
    for id in $have; do
        grep -qxF -- "$id" <<<"$(printf '%s\n' "${extensions[@]}")" ||
            bad "the label lists the extension $id, which the image does not carry"
    done
}

sections=("$@")
((${#sections[@]} > 0)) || sections=(toolchains tools libraries user mounts agents licences label)
for section in "${sections[@]}"; do
    case $section in
    toolchains) toolchains ;;
    tools) tools ;;
    libraries) libraries ;;
    user) user_section ;;
    mounts) mounts_section ;;
    agents) agents ;;
    licences) licences ;;
    label) label ;;
    *)
        echo "base.sh: unknown section: $section" >&2
        exit 2
        ;;
    esac
done

if ((failures > 0)); then
    echo "$failures check(s) failed" >&2
    exit 1
fi
echo "base image smoke check passed"
