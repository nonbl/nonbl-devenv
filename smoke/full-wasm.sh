#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The smoke check of the WebAssembly half of the full image. It runs inside the
# image, as the image's user, and needs nothing from the repos but this folder.
#
#   smoke/full-wasm.sh [section...]
#
# The sections, all of them when none is named:
#
#   emsdk   Emscripten's environment script sources, emcc reports
#           EMSDK_VERSION, Node.js has the larger stack the link of an
#           optimised build needs, Emscripten's Node.js is not on PATH of a
#           shell that has not sourced the script, and emcc builds a C program
#           to a .js and a .wasm.
#   qt      the WebAssembly Qt is of QT_VERSION and built threaded and static
#           with wasm exceptions, without Qt Test and the QML debugging
#           services, and with the SBOM of each module; and the Qt Quick
#           program of qt-sample/ (the one full-desktop.sh runs offscreen) is
#           configured with that Qt's qt-cmake under Emscripten's
#           environment and built to a .js and a .wasm, the .wasm being
#           WebAssembly. It links every module the image builds: Quick, Svg,
#           WebSockets and the shader baker.
#   fmt     fmt for WebAssembly is FMT_VERSION, with its package configuration
#           and the licence in its source, in /opt/fmt-wasm; and a project
#           that calls fmt::format and asks for
#           find_package(fmt 11.1 CONFIG REQUIRED) is configured with the
#           WebAssembly qt-cmake under Emscripten's environment, without a
#           prefix of its own and with QT_ADDITIONAL_PACKAGES_PREFIX_PATH
#           unset, finds the fmt of /opt/fmt-wasm (its fmt_DIR), and is built
#           to a .js and a .wasm, the .wasm being WebAssembly.
#   notice  the notice names the Emscripten SDK of EMSDK_VERSION, says the
#           WebAssembly Qt is in the image, and gives its source as the image
#           holds it: /opt/qt-wasm itself when the folder above the prefix is
#           Qt's build tree (it holds the git checkout, .git), else directions
#           to the source and no claim that it is in the image.
#
# The values the image was built with come in the environment: QT_VERSION,
# EMSDK_VERSION and FMT_VERSION, which are lines of versions.env, so --env-file
# passes them.
#
#   docker run --rm --env-file versions.env \
#       -v "$PWD/smoke:/smoke:ro" full:f45 bash /smoke/full-wasm.sh
#
# SMOKE_EMSDK names Emscripten's folder (default /opt/emsdk), SMOKE_QT_WASM the
# WebAssembly Qt's prefix (default /opt/qt-wasm/qtbase), SMOKE_FMT_WASM the
# prefix of fmt for WebAssembly (default /opt/fmt-wasm) and SMOKE_DOC_DIR the
# folder of the notice (default /usr/share/doc/nonbl-devenv). The exit status
# is non-zero when any check failed; every failed check is named on standard
# error.
set -uo pipefail

emsdk=${SMOKE_EMSDK:-/opt/emsdk}
qtwasm=${SMOKE_QT_WASM:-/opt/qt-wasm/qtbase}
fmtwasm=${SMOKE_FMT_WASM:-/opt/fmt-wasm}
docdir=${SMOKE_DOC_DIR:-/usr/share/doc/nonbl-devenv}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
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

# require <variable...>: each is set in the environment.
require() {
    local name
    for name in "$@"; do
        if [[ -z ${!name:-} ]]; then
            bad "$name is not set: pass the lines of versions.env as the environment"
            return 1
        fi
    done
}

# in_emsdk <command...>: the command in a shell that has sourced Emscripten's
# environment script, as a person building for WebAssembly does.
in_emsdk() {
    (
        # shellcheck disable=SC1091
        source "$emsdk/emsdk_env.sh" >/dev/null 2>&1 || exit 97
        "$@"
    )
}

# A file exists, is not empty, and starts with the bytes that make a
# WebAssembly module: 00 61 73 6d.
is_wasm() {
    [[ -s $1 && $(head -c 4 -- "$1" | od -An -tx1 | tr -d ' \n') == 0061736d ]]
}

emsdk_section() {
    require EMSDK_VERSION || return
    if [[ ! -f $emsdk/emsdk_env.sh ]]; then
        bad "Emscripten's environment script $emsdk/emsdk_env.sh is missing"
        return
    fi
    local out
    if ! out=$(in_emsdk emcc --version 2>"$work/emcc.err"); then
        bad "emcc --version fails under $emsdk/emsdk_env.sh: $(tail -n 3 "$work/emcc.err")"
        return
    fi
    if [[ $(head -n 1 <<<"$out") =~ [[:space:]]"$EMSDK_VERSION"[[:space:]] ]]; then
        ok "emcc is Emscripten $EMSDK_VERSION"
    else
        bad "emcc reports '$(head -n 1 <<<"$out")', not $EMSDK_VERSION"
    fi

    if grep -qE "^NODE_JS = \[.*, '--stack_size=8192'\]\$" "$emsdk/.emscripten" 2>/dev/null; then
        ok "Emscripten's Node.js runs with a stack of 8192"
    else
        bad "$emsdk/.emscripten has no NODE_JS line with '--stack_size=8192'"
    fi

    local node
    node=$(command -v node || true)
    if [[ -n $node && $node != "$emsdk"/* ]]; then
        ok "node on PATH is $node, not Emscripten's"
    else
        bad "node on PATH is '$node': Emscripten's Node.js is on PATH without the environment script"
    fi

    # The link builds Emscripten's system libraries into its cache the first
    # time it needs them, which the user must be able to write.
    local src=$work/hello
    mkdir -p "$src"
    printf '#include <stdio.h>\nint main(void) { puts("hello"); return 0; }\n' >"$src/hello.c"
    if ! in_emsdk emcc "$src/hello.c" -o "$src/hello.js" >"$work/hello.log" 2>&1; then
        bad "emcc does not build a C program: $(tail -n 5 "$work/hello.log")"
    elif [[ -s $src/hello.js ]] && is_wasm "$src/hello.wasm"; then
        ok "emcc builds a C program to a .js and a .wasm"
    else
        bad "emcc leaves no hello.js and hello.wasm"
    fi
}

qt_section() {
    require QT_VERSION || return
    if [[ ! -x $qtwasm/bin/qt-cmake ]]; then
        bad "the WebAssembly qt-cmake $qtwasm/bin/qt-cmake is missing"
        return
    fi
    local version_file=$qtwasm/lib/cmake/Qt6/Qt6ConfigVersionImpl.cmake
    if grep -qF "set(PACKAGE_VERSION \"$QT_VERSION\")" "$version_file" 2>/dev/null; then
        ok "the WebAssembly Qt is $QT_VERSION"
    else
        bad "the WebAssembly Qt is not $QT_VERSION: $version_file does not say so"
    fi
    # The build is threaded, static and has wasm exceptions: mkspecs/qconfig.pri
    # lists the features it was configured with, and the app's link flags
    # expect all three.
    local features=$qtwasm/mkspecs/qconfig.pri feature enabled
    enabled=$(grep -E '^QT\.global\.enabled_features = ' "$features" 2>/dev/null || true)
    for feature in thread static wasm-exceptions; do
        if [[ " ${enabled#*= } " == *" $feature "* ]]; then
            ok "the WebAssembly Qt has the feature $feature"
        else
            bad "the WebAssembly Qt lacks the feature $feature: $features does not enable it"
        fi
    done

    # Qt Test, Qt Quick Test and the QML debugging services are left out: the
    # app that ships does not use them, so no library of the first two and no
    # debugging plugin is in the build.
    local lib module
    for lib in Test QuickTest; do
        if compgen -G "$qtwasm/lib/libQt6$lib*" >/dev/null; then
            bad "the WebAssembly Qt has a library of Qt $lib: libQt6$lib"
        else
            ok "the WebAssembly Qt has no library of Qt $lib"
        fi
    done

    if [[ -e $qtwasm/plugins/qmltooling ]] || compgen -G "$qtwasm/mkspecs/modules/qt_plugin_qmldbg_*.pri" >/dev/null; then
        bad "the WebAssembly Qt has the QML debugging services: plugins/qmltooling or a qmldbg plugin module exists"
    else
        ok "the WebAssembly Qt has no QML debugging services"
    fi

    # Qt's SBOM, one document per module, which a build of the app reads.
    for module in qtbase qtsvg qtimageformats qtshadertools qtdeclarative qtwebsockets; do
        if [[ -s $qtwasm/sbom/$module-$QT_VERSION.spdx ]]; then
            ok "the WebAssembly Qt has the SBOM of $module"
        else
            bad "the WebAssembly Qt has no SBOM of $module: $qtwasm/sbom/$module-$QT_VERSION.spdx is missing or empty"
        fi
    done

    if [[ ! -d $here/qt-sample ]]; then
        bad "the sample project $here/qt-sample is missing"
        return
    fi
    local src=$work/qt-sample build=$work/qt-wasm-build
    cp -r -- "$here/qt-sample" "$src"
    if ! in_emsdk "$qtwasm/bin/qt-cmake" -S "$src" -B "$build" -G Ninja >"$work/qt.log" 2>&1; then
        bad "the WebAssembly qt-cmake does not configure the sample: $(tail -n 8 "$work/qt.log")"
        return
    fi
    if ! in_emsdk cmake --build "$build" >>"$work/qt.log" 2>&1; then
        bad "the sample does not build for WebAssembly: $(tail -n 8 "$work/qt.log")"
        return
    fi
    if [[ -s $build/qt-smoke.js ]]; then
        ok "the sample builds to qt-smoke.js"
    else
        bad "the sample leaves no qt-smoke.js"
    fi
    if is_wasm "$build/qt-smoke.wasm"; then
        ok "the sample builds to qt-smoke.wasm, a WebAssembly module"
    else
        bad "the sample leaves no qt-smoke.wasm that is a WebAssembly module"
    fi
}

fmt_section() {
    require FMT_VERSION || return
    local config_dir=$fmtwasm/lib/cmake/fmt
    if [[ ! -f $config_dir/fmt-config.cmake ]]; then
        bad "fmt has no package configuration: $config_dir/fmt-config.cmake is missing"
        return
    fi
    local version_file=$config_dir/fmt-config-version.cmake
    if grep -qF "set(PACKAGE_VERSION \"$FMT_VERSION\")" "$version_file" 2>/dev/null; then
        ok "fmt for WebAssembly is $FMT_VERSION"
    else
        bad "fmt for WebAssembly is not $FMT_VERSION: $version_file does not say so"
    fi
    # The source stays with its licence: it is part of the corresponding source
    # of a program built with fmt.
    if [[ -s $fmtwasm/src/LICENSE ]]; then
        ok "the source of fmt is in $fmtwasm/src with its licence"
    else
        bad "the source of fmt has no licence: $fmtwasm/src/LICENSE is missing or empty"
    fi
    if [[ ! -x $qtwasm/bin/qt-cmake ]]; then
        bad "the WebAssembly qt-cmake $qtwasm/bin/qt-cmake is missing"
        return
    fi
    local src=$work/fmt-sample build=$work/fmt-wasm-build
    mkdir -p "$src"
    cat >"$src/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.21)
project(devenv-fmt-smoke LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(Qt6 REQUIRED COMPONENTS Core)
find_package(fmt 11.1 CONFIG REQUIRED)

qt_add_executable(fmt-smoke main.cpp)
target_link_libraries(fmt-smoke PRIVATE Qt6::Core fmt::fmt)
CMAKE
    cat >"$src/main.cpp" <<'CPP'
#include <fmt/format.h>

#include <cstdio>

int main() {
    std::puts(fmt::format("{} {}", "fmt", 12).c_str());
    return 0;
}
CPP
    # The project gives no prefix of its own, and the configure runs with
    # QT_ADDITIONAL_PACKAGES_PREFIX_PATH unset, so the hook beside the
    # WebAssembly toolchain alone leads find_package to fmt.
    if ! in_emsdk env -u QT_ADDITIONAL_PACKAGES_PREFIX_PATH "$qtwasm/bin/qt-cmake" -S "$src" -B "$build" -G Ninja \
        >"$work/fmt.log" 2>&1; then
        bad "the WebAssembly qt-cmake does not configure a project that finds fmt: $(tail -n 8 "$work/fmt.log")"
        return
    fi
    local found
    found=$(sed -n 's/^fmt_DIR:PATH=//p' "$build/CMakeCache.txt" 2>/dev/null)
    if [[ $found == "$fmtwasm/lib/cmake/fmt" ]]; then
        ok "the WebAssembly qt-cmake finds fmt in $fmtwasm/lib/cmake/fmt"
    else
        bad "the WebAssembly qt-cmake finds fmt in '$found', not in $fmtwasm/lib/cmake/fmt"
    fi
    if ! in_emsdk cmake --build "$build" >>"$work/fmt.log" 2>&1; then
        bad "the project that uses fmt does not build for WebAssembly: $(tail -n 8 "$work/fmt.log")"
        return
    fi
    if [[ -s $build/fmt-smoke.js ]]; then
        ok "the project that uses fmt builds to fmt-smoke.js"
    else
        bad "the project that uses fmt leaves no fmt-smoke.js"
    fi
    if is_wasm "$build/fmt-smoke.wasm"; then
        ok "the project that uses fmt builds to fmt-smoke.wasm, a WebAssembly module"
    else
        bad "the project that uses fmt leaves no fmt-smoke.wasm that is a WebAssembly module"
    fi
}

notice_section() {
    require EMSDK_VERSION || return
    local file=$docdir/NOTICE needle
    if [[ ! -f $file ]]; then
        bad "the notice $file is missing"
        return
    fi
    local in_tree='The complete source of this build is /opt/qt-wasm itself'
    local directions="this image holds none of Qt's source" present absent
    if [[ -e ${qtwasm%/*}/.git ]]; then
        present=$in_tree absent=$directions
    else
        present=$directions absent=$in_tree
    fi
    for needle in "Emscripten SDK $EMSDK_VERSION" "The WebAssembly build of Qt is in this image" "$present"; do
        if grep -qF -- "$needle" "$file"; then
            ok "the notice names '$needle'"
        else
            bad "the notice does not name '$needle'"
        fi
    done
    if grep -qF -- "$absent" "$file"; then
        bad "the notice says '$absent', which is not this image's form"
    else
        ok "the notice does not say '$absent'"
    fi
}

sections=("$@")
((${#sections[@]} > 0)) || sections=(emsdk qt fmt notice)
for section in "${sections[@]}"; do
    case $section in
    emsdk) emsdk_section ;;
    qt) qt_section ;;
    fmt) fmt_section ;;
    notice) notice_section ;;
    *)
        echo "full-wasm.sh: unknown section: $section" >&2
        exit 2
        ;;
    esac
done

if ((failures > 0)); then
    echo "$failures check(s) failed" >&2
    exit 1
fi
echo "full image WebAssembly smoke check passed"
