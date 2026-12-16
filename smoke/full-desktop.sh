#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The smoke check of the desktop half of the full image. It runs inside the
# image, as the image's user, and needs nothing from the repos but this folder.
#
#   smoke/full-desktop.sh [section...]
#
# The sections, all of them when none is named:
#
#   qt        a minimal Qt Quick program (qt-sample/) is configured with
#             qt-cmake, built, and run on the offscreen platform; it prints the
#             Qt version it was built and runs with, which must be QT_VERSION,
#             and shows that its scene loads and renders and that Svg, the
#             image formats, WebSockets and the shader baker work.
#   fmt       qt-cmake, the desktop one on PATH, finds Fedora's fmt
#             (/usr/lib64/cmake/fmt) and not the fmt built for WebAssembly: a
#             project that asks for find_package(fmt 11.1 CONFIG REQUIRED) is
#             configured, and its fmt_DIR is Fedora's.
#   libs      the libraries the Qt host tool qsb and libQt6Gui load are all
#             found (ldd reports none missing): the GUI libraries of the
#             qt-desktop stage are installed.
#   modules   the Qt modules installed are the LGPL ones and no others: the
#             set of modules is exactly the allowed one, and no library or
#             tool of a GPL-only module exists, qtdeclarative's test helpers
#             and their QML plugin among them.
#   notice    /usr/share/doc/nonbl-devenv/NOTICE names the Qt version, its
#             source, the wasm configure line and the Qt tool licence.
#   licenses  the LGPL and GPL texts are in /usr/share/doc/nonbl-devenv.
#   tools     Node.js (new enough for Astro), npm, the Python modules, brotli,
#             and xvfb-run with xdotool run, and Pillow captures the display.
#   user      the image's user.
#
# The values the image was built with come in the environment: QT_VERSION and
# QT_WASM_CONFIGURE, which are lines of versions.env, so --env-file
# passes them. The base smoke script (base.sh) checks the rest of the image and
# runs in it too.
#
#   docker run --rm --env-file versions.env \
#       -v "$PWD/smoke:/smoke:ro" full:f45 bash /smoke/full-desktop.sh
#
# SMOKE_USER names the image's user (default dev); SMOKE_DOC_DIR the folder of
# the notice and the licence text (default /usr/share/doc/nonbl-devenv). The
# exit status is non-zero when any check failed; every failed check is named on
# standard error.
set -uo pipefail

user=${SMOKE_USER:-dev}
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

# The Qt modules the image installs, by the name of the module repository.
allowed_modules=(qtbase qtdeclarative qtimageformats qtshadertools qtsvg qtwebsockets)
# Libraries and tools of modules that are not LGPL-only: Qt Quick 3D, Charts,
# Data Visualization, Graphs, 3D, Virtual Keyboard, Quick Timeline, Lottie,
# qtdeclarative's test helpers QuickTestUtils and QuickControlsTestUtils; and
# the tools of qttools. Qt.test.controls is the QML plugin of
# QuickControlsTestUtils, and carries its code.
gpl_libraries=(Quick3D Charts DataVisualization Graphs 3D VirtualKeyboard QuickTimeline Lottie
    QuickTestUtils QuickControlsTestUtils)
gpl_qml_plugins=(Qt/test/controls)
gpl_tools=(designer linguist assistant qdoc lupdate lrelease)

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

# The prefix of the Qt that qt-cmake belongs to: its bin folder's parent.
qt_prefix() {
    local qtcmake
    qtcmake=$(command -v qt-cmake) || return 1
    dirname "$(dirname "$(readlink -f "$qtcmake")")"
}

qt() {
    require QT_VERSION || return
    local qtcmake
    if ! qtcmake=$(command -v qt-cmake); then
        bad "qt-cmake is not on PATH"
        return
    fi
    if [[ $(readlink -f "$qtcmake") != */"$QT_VERSION"/* ]]; then
        bad "qt-cmake is $(readlink -f "$qtcmake"), not of Qt $QT_VERSION"
        return
    fi
    if [[ ! -d $here/qt-sample ]]; then
        bad "the sample project $here/qt-sample is missing"
        return
    fi
    local src=$work/qt-sample build=$work/qt-build
    cp -r -- "$here/qt-sample" "$src"
    if ! "$qtcmake" -S "$src" -B "$build" -G Ninja >"$work/qt.log" 2>&1; then
        bad "qt-cmake does not configure the sample: $(tail -n 8 "$work/qt.log")"
        return
    fi
    if ! cmake --build "$build" >>"$work/qt.log" 2>&1; then
        bad "the sample does not build: $(tail -n 8 "$work/qt.log")"
        return
    fi
    ok "qt-cmake configures and builds the Qt Quick sample"
    local out fact
    if ! out=$(QT_QPA_PLATFORM=offscreen "$build/qt-smoke" 2>"$work/qt-run.err"); then
        bad "the sample fails on the offscreen platform: $(head -n 5 "$work/qt-run.err")"
        return
    fi
    for fact in "qt=$QT_VERSION" "runtime=$QT_VERSION" scene=devenv 'pixel=#336699' svg=ok webp=ok \
        websockets=ok shadertools=ok; do
        if grep -qxF -- "$fact" <<<"$out"; then
            ok "the sample reports $fact"
        else
            bad "the sample does not report $fact: $(tr '\n' ' ' <<<"$out")"
        fi
    done
}

# Fedora's fmt package configuration, which a desktop build finds.
fedora_fmt=/usr/lib64/cmake/fmt

fmt_section() {
    local qtcmake
    if ! qtcmake=$(command -v qt-cmake); then
        bad "qt-cmake is not on PATH"
        return
    fi
    local src=$work/fmt-sample build=$work/fmt-build found
    mkdir -p "$src"
    cat >"$src/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.21)
project(devenv-fmt-desktop LANGUAGES CXX)

find_package(fmt 11.1 CONFIG REQUIRED)
CMAKE
    if ! "$qtcmake" -S "$src" -B "$build" -G Ninja >"$work/fmt.log" 2>&1; then
        bad "qt-cmake does not configure a project that finds fmt: $(tail -n 8 "$work/fmt.log")"
        return
    fi
    found=$(sed -n 's/^fmt_DIR:PATH=//p' "$build/CMakeCache.txt" 2>/dev/null)
    if [[ $found == "$fedora_fmt" ]]; then
        ok "qt-cmake finds Fedora's fmt in $fedora_fmt"
    else
        bad "qt-cmake finds fmt in '$found', not Fedora's $fedora_fmt"
    fi
}

libs() {
    local prefix file out
    if ! prefix=$(qt_prefix); then
        bad "qt-cmake is not on PATH, so there is no Qt to check"
        return
    fi
    if ! command -v ldd >/dev/null; then
        bad "ldd is not on PATH"
        return
    fi
    for file in bin/qsb lib/libQt6Gui.so.6; do
        if [[ ! -e $prefix/$file ]]; then
            bad "$prefix/$file does not exist"
        elif ! out=$(ldd "$prefix/$file" 2>&1); then
            bad "ldd $file fails: $(head -n 3 <<<"$out")"
        elif grep -q 'not found' <<<"$out"; then
            bad "$file needs libraries the image lacks: $(grep 'not found' <<<"$out" | tr -d '\t' | tr '\n' ' ')"
        else
            ok "every library $file loads is found"
        fi
    done
}

modules() {
    require QT_VERSION || return
    local prefix
    if ! prefix=$(qt_prefix); then
        bad "qt-cmake is not on PATH, so there is no Qt to list"
        return
    fi
    local found name f
    found=$(
        for f in "$prefix"/sbom/*-"$QT_VERSION".spdx; do
            [[ -e $f ]] || continue
            name=${f##*/}
            printf '%s\n' "${name%-"$QT_VERSION".spdx}"
        done | sort
    )
    if [[ $found == "$(printf '%s\n' "${allowed_modules[@]}" | sort)" ]]; then
        ok "the installed Qt modules are exactly ${allowed_modules[*]}"
    else
        bad "the installed Qt modules are '$(tr '\n' ' ' <<<"$found")', not '${allowed_modules[*]}'"
    fi
    local lib tool
    for lib in "${gpl_libraries[@]}"; do
        if compgen -G "$prefix/lib/libQt6$lib*" >/dev/null; then
            bad "a library of a GPL-only module exists: libQt6$lib"
        fi
    done
    for tool in "${gpl_tools[@]}"; do
        if [[ -e $prefix/bin/$tool ]]; then
            bad "a tool of a GPL-only module exists: $prefix/bin/$tool"
        fi
    done
    local plugin
    for plugin in "${gpl_qml_plugins[@]}"; do
        if [[ -e $prefix/qml/$plugin ]]; then
            bad "a QML plugin of a GPL-only module exists: $prefix/qml/$plugin"
        fi
    done
}

notice() {
    require QT_VERSION QT_WASM_CONFIGURE || return
    local file=$docdir/NOTICE needle
    if [[ ! -f $file ]]; then
        bad "the notice $file is missing"
        return
    fi
    for needle in "Qt $QT_VERSION" "https://download.qt.io/official_releases/qt/" "$QT_WASM_CONFIGURE" \
        LGPL-3.0-only "GPL-3.0-only WITH Qt-GPL-exception-1.0" GPL-3.0-only.txt Apache-2.0; do
        if grep -qF -- "$needle" "$file"; then
            ok "the notice names '$needle'"
        else
            bad "the notice does not name '$needle'"
        fi
    done
    if grep -Eq '@[A-Z_]+@' "$file"; then
        bad "the notice holds a placeholder: $(grep -E '@[A-Z_]+@' "$file" | head -n 1)"
    fi
}

licenses() {
    local file=$docdir/LGPL-3.0-only.txt
    if [[ ! -r $file ]]; then
        bad "the LGPL text $file is missing or unreadable"
    elif [[ $(head -n 1 "$file") == "GNU LESSER GENERAL PUBLIC LICENSE" ]] &&
        grep -qF 'Version 3, 29 June 2007' "$file"; then
        ok "the LGPL-3.0-only text is in $docdir"
    else
        bad "$file is not the LGPL version 3 text"
    fi
    # The GPL text, for Qt for WebAssembly.
    file=$docdir/GPL-3.0-only.txt
    if [[ ! -r $file ]]; then
        bad "the GPL text $file is missing or unreadable"
    elif [[ $(sed -n '1s/^[[:space:]]*//p' "$file") == "GNU GENERAL PUBLIC LICENSE" ]] &&
        grep -qF 'Version 3, 29 June 2007' "$file"; then
        ok "the GPL-3.0-only text is in $docdir"
    else
        bad "$file is not the GPL version 3 text"
    fi
}

# A tool runs with the given arguments and prints a version number.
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

# Saves the display as the PNG named by its argument, reads it back, and prints
# the format and the size.
grab_program='
import sys
from PIL import Image, ImageGrab
ImageGrab.grab().save(sys.argv[1])
with Image.open(sys.argv[1]) as image:
    print(image.format, "%dx%d" % image.size)
'

tools() {
    # Astro 6 needs Node.js 22.12 or newer.
    local node
    if ! command -v node >/dev/null; then
        bad "node is not on PATH"
    else
        node=$(node --version 2>&1) || node=
        node=${node#v}
        if [[ $node =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && printf '%s\n' 22.12.0 "$node" | sort -V -C; then
            ok "node $node runs, and Astro can use it"
        else
            bad "node reports '$node', not 22.12.0 or newer"
        fi
    fi
    version_of npm --version
    version_of pip --version
    version_of brotli --version
    if python3 -c 'import msgpack, websockets, PIL, yaml' 2>"$work/py.err"; then
        ok "the Python modules msgpack, websockets, PIL and yaml import"
    else
        bad "a Python module does not import: $(tail -n 1 "$work/py.err")"
    fi

    # A display, and the tools that drive and capture it.
    local geometry
    if ! command -v xvfb-run >/dev/null; then
        bad "xvfb-run is not on PATH"
    elif geometry=$(xvfb-run -a xdotool getdisplaygeometry 2>"$work/xvfb.err") &&
        [[ $geometry =~ ^[0-9]+\ [0-9]+$ ]]; then
        ok "xdotool reads the geometry $geometry of an Xvfb display"
    else
        bad "xdotool does not run on an Xvfb display: $(tail -n 3 "$work/xvfb.err")"
    fi
    # Pillow captures the display, writes a PNG and reads it back.
    local grabbed
    if grabbed=$(xvfb-run -a -s "-screen 0 64x48x24" python3 -c "$grab_program" "$work/probe.png" 2>"$work/grab.err") &&
        [[ $grabbed == "PNG 64x48" ]]; then
        ok "Pillow captures an Xvfb display as a PNG"
    else
        bad "Pillow does not capture an Xvfb display as a PNG: ${grabbed:-$(tail -n 3 "$work/grab.err" 2>/dev/null)}"
    fi
}

user_section() {
    [[ $(id -un) == "$user" ]] && ok "runs as $user" || bad "runs as $(id -un), not $user"
    local prefix
    if prefix=$(qt_prefix) && [[ -r $prefix/lib/cmake/Qt6/Qt6Config.cmake ]]; then
        ok "Qt is readable by $user"
    else
        bad "Qt is not readable by $user"
    fi
}

sections=("$@")
((${#sections[@]} > 0)) || sections=(qt fmt libs modules notice licenses tools user)
for section in "${sections[@]}"; do
    case $section in
    qt) qt ;;
    fmt) fmt_section ;;
    libs) libs ;;
    modules) modules ;;
    notice) notice ;;
    licenses) licenses ;;
    tools) tools ;;
    user) user_section ;;
    *)
        echo "full-desktop.sh: unknown section: $section" >&2
        exit 2
        ;;
    esac
done

if ((failures > 0)); then
    echo "$failures check(s) failed" >&2
    exit 1
fi
echo "full image desktop smoke check passed"
