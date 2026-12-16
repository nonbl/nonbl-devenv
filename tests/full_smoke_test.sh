#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The smoke script of the full image's desktop half, smoke/full-desktop.sh,
# run without an image: each section runs against a made-up image (stub tools, a
# Qt folder with the module records, a notice and the licence text), and each
# check is shown to fail when what it checks is broken. This shows the script's
# logic and not the image; running it in the image is a by-hand step.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

images=$DEVENV_ROOT
versions=$images/versions.env
smoke=$images/smoke/full-desktop.sh
notice_in=$images/NOTICE.in
lgpl=$DEVENV_ROOT/notices/LGPL-3.0-only.txt
gpl=$DEVENV_ROOT/notices/GPL-3.0-only.txt

for f in "$versions" "$smoke" "$notice_in" "$lgpl"; do
    [[ -f $f ]] || fail "missing $f"
done
bash -n "$smoke" || fail "$smoke does not parse"

value() { sed -n "s/^$1=//p" "$versions"; }
qt=$(value QT_VERSION)
wasm=$(value QT_WASM_CONFIGURE)
emsdk=$(value EMSDK_VERSION)
fmt=$(value FMT_VERSION)
qt_commit=$(value QT_COMMIT)
modules=(qtbase qtdeclarative qtimageformats qtshadertools qtsvg qtwebsockets)

# What the script is meant to check, as text.
for needle in qt-cmake QT_QPA_PLATFORM=offscreen QT_VERSION QT_WASM_CONFIGURE xvfb-run xdotool \
    ImageGrab brotli node LGPL-3.0-only Qt-GPL-exception-1.0 NOTICE download.qt.io msgpack QuickTestUtils \
    QuickControlsTestUtils Qt/test/controls 'find_package(fmt 11.1 CONFIG REQUIRED)' fmt_DIR /usr/lib64/cmake/fmt; do
    grep -qF -e "$needle" "$smoke" || fail "the smoke script lacks $needle"
done
for m in "${modules[@]}"; do
    grep -qw "$m" "$smoke" || fail "the smoke script does not name the module $m"
done

work=$PWD/smoke
rm -rf "$work"
mkdir -p "$work"
export TMPDIR=$work

# Behind the stubs the script finds only these system tools.
sys=$work/sys
mkdir -p "$sys"
for t in bash env sh mktemp rm mkdir stat id grep sed awk head tail sort cat tr cut dirname basename \
    readlink realpath ls true false chmod ln mv cp wc printf find; do
    src=$(command -v "$t") || continue
    ln -sf "$src" "$sys/$t"
done

# mkimage <root>: a made-up image under root. Its tools are stubs that read
# their behaviour from STUB_* variables; root/bin holds them, root/Qt the Qt
# of version $qt, root/doc the notice and the licence text.
mkimage() {
    local root=$1 m
    rm -rf "$root"
    mkdir -p "$root/bin" "$root/doc" "$root/Qt/$qt/gcc_64/bin" "$root/Qt/$qt/gcc_64/sbom" \
        "$root/Qt/$qt/gcc_64/lib/cmake/Qt6"
    : >"$root/Qt/$qt/gcc_64/lib/cmake/Qt6/Qt6Config.cmake"
    : >"$root/Qt/$qt/gcc_64/bin/qsb"
    : >"$root/Qt/$qt/gcc_64/lib/libQt6Gui.so.6"
    for m in "${modules[@]}"; do
        : >"$root/Qt/$qt/gcc_64/sbom/$m-$qt.spdx"
        : >"$root/Qt/$qt/gcc_64/sbom/$m-$qt.source.spdx"
        : >"$root/Qt/$qt/gcc_64/sbom/$m-$qt.spdx.json"
    done
    cp "$lgpl" "$root/doc/LGPL-3.0-only.txt"
    cp "$gpl" "$root/doc/GPL-3.0-only.txt"
    # The notice of the default QT_WASM_FORM, build-tree.
    sed -e '/^@IF_INSTALL@/d' -e 's|^@IF_BUILD_TREE@||' -e "s|@QT_VERSION@|$qt|g" -e "s|@QT_SERIES@|${qt%.*}|g" \
        -e "s|@QT_WASM_CONFIGURE@|$wasm|g" -e "s|@EMSDK_VERSION@|$emsdk|g" -e "s|@QT_COMMIT@|$qt_commit|g" -e "s|@FMT_VERSION@|$fmt|g" "$notice_in" >"$root/doc/NOTICE"

    # qt-cmake records its arguments; the build that follows makes the program.
    # A project that asks for fmt searches in the order the desktop Qt's
    # toolchain sets: the prefixes of a qt.toolchain.extra.cmake beside the
    # toolchain and of QT_ADDITIONAL_PACKAGES_PREFIX_PATH first, then Fedora's
    # fmt, which is there unless STUB_NO_FMT is set. The folder found is
    # fmt_DIR in the build's cache.
    cat >"$root/Qt/$qt/gcc_64/bin/qt-cmake" <<'STUB'
#!/usr/bin/env bash
[[ -z ${STUB_QTCMAKE_FAIL:-} ]] || { echo "qt-cmake: boom" >&2; exit 1; }
printf '%s\n' "$*" >>"$STUB_LOG"
build=
src=
while (($# > 0)); do
    [[ $1 == -B ]] && build=$2
    [[ $1 == -S ]] && src=$2
    shift
done
mkdir -p "$build"
grep -qF 'find_package(fmt ' "$src/CMakeLists.txt" || exit 0
hook=$(dirname "$0")/../lib/cmake/Qt6/qt.toolchain.extra.cmake
prefixes=()
[[ ! -f $hook ]] || mapfile -t prefixes < <(sed -n 's/^list(PREPEND CMAKE_PREFIX_PATH \(.*\))$/\1/p' "$hook")
IFS=':;' read -ra listed <<<"${QT_ADDITIONAL_PACKAGES_PREFIX_PATH-}"
for prefix in "${listed[@]}"; do
    prefixes+=("$prefix/lib/cmake")
done
[[ -n ${STUB_NO_FMT:-} ]] || prefixes+=(/usr/lib64/cmake)
for prefix in "${prefixes[@]}"; do
    if [[ $prefix == /usr/lib64/cmake || -f $prefix/fmt/fmt-config.cmake ]]; then
        printf 'fmt_DIR:PATH=%s\n' "$prefix/fmt" >"$build/CMakeCache.txt"
        exit 0
    fi
done
echo "Could not find a package configuration file provided by \"fmt\"" >&2
exit 1
STUB
    cat >"$root/bin/cmake" <<'STUB'
#!/usr/bin/env bash
[[ -z ${STUB_BUILD_FAIL:-} ]] || { echo "cmake: boom" >&2; exit 1; }
printf 'cmake %s\n' "$*" >>"$STUB_LOG"
[[ $1 == --build ]] || exit 0
cat >"$2/qt-smoke" <<'PROGRAM'
#!/usr/bin/env bash
[[ ${QT_QPA_PLATFORM:-} == offscreen ]] || { echo "no display" >&2; exit 1; }
[[ -z ${STUB_PROGRAM_FAIL:-} ]] || exit 1
cat <<FACTS | grep -vxF -- "${STUB_DROP:-@none@}" | sed "s/^runtime=.*/runtime=${STUB_RUNTIME:-$STUB_QT}/"
qt=$STUB_QT
runtime=$STUB_QT
scene=devenv
pixel=#336699
svg=ok
webp=ok
websockets=ok
shadertools=ok
FACTS
PROGRAM
chmod +x "$2/qt-smoke"
STUB
    chmod +x "$root/Qt/$qt/gcc_64/bin/qt-cmake" "$root/bin/cmake"

    stub() { # stub <name> <body>
        printf '#!/usr/bin/env bash\n%s\n' "$2" >"$root/bin/$1"
        chmod +x "$root/bin/$1"
    }
    stub ldd '[[ -z ${STUB_LDD_FAIL:-} ]] || { echo "not a dynamic executable" >&2; exit 1; }
printf "\tlibc.so.6 => /lib64/libc.so.6 (0x00007f)\n"
case $1 in
*"${STUB_LDD_MISSING_IN:-@none@}") printf "\t%s => not found\n" "${STUB_LDD_MISSING:-libGL.so.1}" ;;
esac'
    stub node 'echo "v${STUB_NODE:-22.23.1}"'
    stub npm 'echo 10.9.2'
    stub pip 'echo "pip 25.1 from /usr/lib/python3/site-packages/pip (python 3.14)"'
    stub brotli 'echo "brotli 1.2.1"'
    stub xdotool '[[ ${1-} == version ]] && { echo "xdotool version 3.20211022.1"; exit 0; }
[[ ${1-} == getdisplaygeometry ]] && { echo "${STUB_GEOMETRY:-640 480}"; exit 0; }
exit 1'
    stub xvfb-run '[[ -z ${STUB_XVFB_FAIL:-} ]] || exit 1
[[ ${1-} == -a ]] && shift
[[ ${1-} == -s ]] && shift 2
exec "$@"'
    stub python3 '[[ ${2-} != *ImageGrab* ]] || { [[ -z ${STUB_GRAB_FAIL:-} ]] || exit 1; echo "${STUB_GRAB:-PNG 64x48}"; exit 0; }
[[ -z ${STUB_PY_FAIL:-} ]] || { echo "ModuleNotFoundError: No module named ${STUB_PY_FAIL}" >&2; exit 1; }
[[ ${1-} == -c ]] || exit 1
for module in msgpack websockets PIL yaml; do
    [[ $2 == *"$module"* ]] || { echo "ModuleNotImported: $module" >&2; exit 1; }
done'
}

img=$work/img
mkimage "$img"
tools_dir=$img/bin
qtbin=$img/Qt/$qt/gcc_64/bin

# run_smoke <env...> -- <sections...>; sets rc, out, err. The default
# environment is the lines of versions.env that matter and a good image.
run_smoke() {
    local envs=()
    while [[ $1 != -- ]]; do
        envs+=("$1")
        shift
    done
    shift
    rc=0
    env "PATH=$qtbin:$tools_dir:$sys" "QT_VERSION=$qt" "QT_WASM_CONFIGURE=$wasm" \
        "STUB_QT=$qt" "STUB_LOG=$work/stub.log" "SMOKE_DOC_DIR=$img/doc" "SMOKE_USER=$(id -un)" \
        "${envs[@]}" bash "$smoke" "$@" >"$work/out" 2>"$work/err" || rc=$?
}
passes() { # passes <section> [env...]
    local s=$1
    shift
    : >"$work/stub.log"
    run_smoke "$@" -- "$s"
    [[ $rc -eq 0 ]] || fail "$s with a good image: exit $rc: $(<"$work/err")"
}
refuses() { # refuses <what is broken> <named in the failure> <section> [env...]
    local what=$1 named=$2 s=$3
    shift 3
    run_smoke "$@" -- "$s"
    [[ $rc -ne 0 ]] || fail "$s passed although $what"
    grep -qF -e "$named" "$work/err" || fail "the failure for '$what' does not name '$named': $(<"$work/err")"
}
# Each variable of the environment is required.
needs() { # needs <section> <variable...>
    local s=$1 v
    shift
    for v in "$@"; do
        refuses "$v is unset" "$v" "$s" "$v="
    done
}

# --- the whole script ----------------------------------------------------------

: >"$work/stub.log"
run_smoke --
[[ $rc -eq 0 ]] || fail "all sections with a good image: exit $rc: $(<"$work/err") $(<"$work/out")"
grep -qF 'smoke check passed' "$work/out" || fail "the script does not report success"
run_smoke -- nonsense
[[ $rc -ne 0 ]] || fail "an unknown section was accepted"

# --- qt ------------------------------------------------------------------------

passes qt
# The sample is configured and built by Qt's own qt-cmake, from a copy of the
# sample project, with the Ninja generator.
grep -qE -- '^-S .*qt-sample -B .* -G Ninja$' "$work/stub.log" || fail "qt-cmake is not run on the sample: $(<"$work/stub.log")"
grep -qE '^cmake --build ' "$work/stub.log" || fail "the sample is not built"
[[ -f $images/smoke/qt-sample/CMakeLists.txt ]] || fail "the sample project is not beside the smoke script"
refuses "qt-cmake is missing" qt-cmake qt PATH="$tools_dir:$sys"
mkdir -p "$work/otherqt/6.1.0/gcc_64/bin"
cp "$qtbin/qt-cmake" "$work/otherqt/6.1.0/gcc_64/bin/qt-cmake"
refuses "qt-cmake belongs to another Qt" "not of Qt $qt" qt PATH="$work/otherqt/6.1.0/gcc_64/bin:$tools_dir:$sys"
refuses "qt-cmake fails" "qt-cmake does not configure" qt STUB_QTCMAKE_FAIL=1
refuses "the build fails" "does not build" qt STUB_BUILD_FAIL=1
refuses "the program fails offscreen" "offscreen" qt STUB_PROGRAM_FAIL=1
refuses "the program runs on another Qt than the build argument" "runtime=$qt" qt STUB_RUNTIME=6.1.0
refuses "the program was built with another Qt" "qt=$qt" qt STUB_QT=6.1.0
for fact in "qt=$qt" "runtime=$qt" scene=devenv 'pixel=#336699' svg=ok webp=ok websockets=ok shadertools=ok; do
    refuses "the program does not report $fact" "$fact" qt STUB_DROP="$fact"
done
needs qt QT_VERSION

# --- fmt -----------------------------------------------------------------------

passes fmt
# A project that asks for fmt is configured by the desktop qt-cmake, with no
# prefix of its own, and finds Fedora's fmt.
grep -qE -- '^-S .*fmt-sample -B .*fmt-build -G Ninja$' "$work/stub.log" || fail "qt-cmake is not run on the fmt project: $(<"$work/stub.log")"
! grep -qE -- 'CMAKE_PREFIX_PATH|CMAKE_FIND_ROOT_PATH' "$work/stub.log" || fail "the fmt project is given a prefix of its own: $(<"$work/stub.log")"
refuses "qt-cmake is missing" qt-cmake fmt PATH="$tools_dir:$sys"
refuses "qt-cmake fails" "does not configure" fmt STUB_QTCMAKE_FAIL=1
refuses "no fmt is found" "does not configure" fmt STUB_NO_FMT=1
# The fmt built for WebAssembly, named by the variable the desktop toolchain
# reads or by a hook beside it, is found first, and fails the check.
mkdir -p "$work/fmt-wasm/lib/cmake/fmt"
: >"$work/fmt-wasm/lib/cmake/fmt/fmt-config.cmake"
refuses "QT_ADDITIONAL_PACKAGES_PREFIX_PATH names the WebAssembly fmt" "$work/fmt-wasm/lib/cmake/fmt" fmt \
    "QT_ADDITIONAL_PACKAGES_PREFIX_PATH=$work/fmt-wasm"
printf 'list(PREPEND CMAKE_PREFIX_PATH %s/lib/cmake)\n' "$work/fmt-wasm" >"$img/Qt/$qt/gcc_64/lib/cmake/Qt6/qt.toolchain.extra.cmake"
refuses "a hook beside the desktop toolchain names the WebAssembly fmt" "/usr/lib64/cmake/fmt" fmt
rm "$img/Qt/$qt/gcc_64/lib/cmake/Qt6/qt.toolchain.extra.cmake"
passes fmt QT_ADDITIONAL_PACKAGES_PREFIX_PATH=/nowhere

# --- libs ----------------------------------------------------------------------

tools_without() { # tools_without <tool>: PATH with every stub but that one
    local t=$1 d=$work/without-$1 u
    rm -rf "$d"
    mkdir -p "$d"
    for u in "$tools_dir"/*; do
        [[ ${u##*/} == "$t" ]] || ln -sf "$u" "$d/${u##*/}"
    done
    echo "$d"
}

passes libs
for f in qsb libQt6Gui.so.6; do
    refuses "$f loads a library that is not found" libGL.so.1 libs STUB_LDD_MISSING_IN="$f"
    refuses "the failure names $f" "$f" libs STUB_LDD_MISSING_IN="$f"
done
refuses "ldd fails" "ldd" libs STUB_LDD_FAIL=1
refuses "ldd is missing" "ldd is not on PATH" libs PATH="$qtbin:$(tools_without ldd):$sys"
mv "$qtbin/qsb" "$work/qsb.away"
refuses "qsb is missing" "qsb" libs
mv "$work/qsb.away" "$qtbin/qsb"

# --- modules -------------------------------------------------------------------

passes modules
prefix=$img/Qt/$qt/gcc_64
for m in "${modules[@]}"; do
    mv "$prefix/sbom/$m-$qt.spdx" "$work/away.spdx"
    refuses "the module $m is missing" "$m" modules
    mv "$work/away.spdx" "$prefix/sbom/$m-$qt.spdx"
done
for extra in qttools qtquick3d qtcharts qtwayland qttranslations qtdoc; do
    : >"$prefix/sbom/$extra-$qt.spdx"
    refuses "the module $extra is installed" "$extra" modules
    rm "$prefix/sbom/$extra-$qt.spdx"
done
for lib in Quick3D Charts DataVisualization Graphs 3D VirtualKeyboard QuickTimeline Lottie; do
    : >"$prefix/lib/libQt6${lib}Extra.so.6"
    refuses "a library of $lib exists" "libQt6$lib" modules
    rm "$prefix/lib/libQt6${lib}Extra.so.6"
done
# qtdeclarative's two GPL-3.0-only test helper libraries, as the release ships
# them, and the QML plugin of the second.
for lib in QuickTestUtils QuickControlsTestUtils; do
    for f in "libQt6$lib.a" "libQt6$lib.prl"; do
        : >"$prefix/lib/$f"
        refuses "$f exists" "libQt6$lib" modules
        rm "$prefix/lib/$f"
    done
done
mkdir -p "$prefix/qml/Qt/test/controls"
: >"$prefix/qml/Qt/test/controls/libquickcontrolstestutilsprivateplugin.so"
refuses "the QML plugin Qt.test.controls exists" "qml/Qt/test/controls" modules
rm -r "$prefix/qml/Qt/test"
passes modules
for tool in designer linguist assistant qdoc lupdate lrelease; do
    : >"$prefix/bin/$tool"
    refuses "the tool $tool exists" "$tool" modules
    rm "$prefix/bin/$tool"
done
mv "$prefix/sbom" "$work/sbom.away"
refuses "no module records exist" "installed Qt modules" modules
mv "$work/sbom.away" "$prefix/sbom"
needs modules QT_VERSION

# --- notice --------------------------------------------------------------------

passes notice
for needle in "Qt $qt" "https://download.qt.io/official_releases/qt/" "$wasm" LGPL-3.0-only \
    "GPL-3.0-only WITH Qt-GPL-exception-1.0" GPL-3.0-only.txt Apache-2.0; do
    cp "$img/doc/NOTICE" "$work/NOTICE.keep"
    grep -vF -- "$needle" "$work/NOTICE.keep" >"$img/doc/NOTICE" || true
    refuses "the notice lacks '$needle'" "$needle" notice
    cp "$work/NOTICE.keep" "$img/doc/NOTICE"
done
# A notice for another build: the version the build argument set is not in it.
sed "s|Qt $qt|Qt 6.1.0|g" "$img/doc/NOTICE" >"$work/NOTICE.other"
cp "$img/doc/NOTICE" "$work/NOTICE.keep"
cp "$work/NOTICE.other" "$img/doc/NOTICE"
refuses "the notice names another Qt version" "Qt $qt" notice
cp "$work/NOTICE.keep" "$img/doc/NOTICE"
printf '@QT_VERSION@\n' >>"$img/doc/NOTICE"
refuses "the notice holds a placeholder" placeholder notice
cp "$work/NOTICE.keep" "$img/doc/NOTICE"
mv "$img/doc/NOTICE" "$work/NOTICE.away"
refuses "the notice is missing" NOTICE notice
mv "$work/NOTICE.away" "$img/doc/NOTICE"
needs notice QT_VERSION QT_WASM_CONFIGURE

# --- licenses ------------------------------------------------------------------

passes licenses
mv "$img/doc/LGPL-3.0-only.txt" "$work/lgpl.away"
refuses "the LGPL text is missing" LGPL-3.0-only.txt licenses
printf 'GNU GENERAL PUBLIC LICENSE\nVersion 3, 29 June 2007\n' >"$img/doc/LGPL-3.0-only.txt"
refuses "the text is the GPL" "not the LGPL" licenses
printf 'GNU LESSER GENERAL PUBLIC LICENSE\nVersion 2.1, February 1999\n' >"$img/doc/LGPL-3.0-only.txt"
refuses "the text is the LGPL 2.1" "not the LGPL" licenses
rm "$img/doc/LGPL-3.0-only.txt"
mv "$work/lgpl.away" "$img/doc/LGPL-3.0-only.txt"
if [[ $(id -u) -ne 0 ]]; then
    chmod 000 "$img/doc/LGPL-3.0-only.txt"
    refuses "the LGPL text is unreadable" LGPL-3.0-only.txt licenses
    chmod 644 "$img/doc/LGPL-3.0-only.txt"
fi
mv "$img/doc/GPL-3.0-only.txt" "$work/gpl.away"
refuses "the GPL text is missing" GPL-3.0-only.txt licenses
printf 'GNU LESSER GENERAL PUBLIC LICENSE\nVersion 3, 29 June 2007\n' >"$img/doc/GPL-3.0-only.txt"
refuses "the GPL text is the LGPL" "not the GPL" licenses
printf 'GNU GENERAL PUBLIC LICENSE\nVersion 2, June 1991\n' >"$img/doc/GPL-3.0-only.txt"
refuses "the GPL text is the GPL 2" "not the GPL" licenses
rm "$img/doc/GPL-3.0-only.txt"
mv "$work/gpl.away" "$img/doc/GPL-3.0-only.txt"
passes licenses

# --- tools ---------------------------------------------------------------------

passes tools
passes tools STUB_NODE=22.12.0
passes tools STUB_NODE=24.1.0
refuses "node is older than Astro needs" "22.11.9" tools STUB_NODE=22.11.9
refuses "node is old" "20.19.0" tools STUB_NODE=20.19.0
refuses "node reports no version" "node" tools STUB_NODE=latest
for t in node npm pip brotli xdotool xvfb-run; do
    refuses "$t is missing" "$t" tools PATH="$qtbin:$(tools_without "$t"):$sys"
done
refuses "the Python modules do not import" "msgpack" tools STUB_PY_FAIL=msgpack
refuses "xvfb-run fails" "Xvfb display" tools STUB_XVFB_FAIL=1
refuses "the display has no geometry" "xdotool" tools STUB_GEOMETRY=nonsense
refuses "Pillow cannot capture the display" "Pillow" tools STUB_GRAB_FAIL=1
refuses "the capture is another image" "Pillow" tools STUB_GRAB=JPEG
refuses "the capture has another size" "Pillow" tools STUB_GRAB="PNG 8x8"
# A tool that prints no version, or fails, fails the section.
for t in npm pip brotli xdotool; do
    d=$work/blank-$t
    rm -rf "$d"
    mkdir -p "$d"
    for u in "$tools_dir"/*; do ln -sf "$u" "$d/${u##*/}"; done
    rm "$d/$t"
    printf '#!/usr/bin/env bash\necho nothing useful\n' >"$d/$t"
    chmod +x "$d/$t"
    refuses "$t prints no version" "$t" tools PATH="$qtbin:$d:$sys"
done

# --- user ----------------------------------------------------------------------

passes user
refuses "another user runs the script" "not nobody" user SMOKE_USER=nobody
rm "$prefix/lib/cmake/Qt6/Qt6Config.cmake"
refuses "Qt's configuration is missing" "readable" user
: >"$prefix/lib/cmake/Qt6/Qt6Config.cmake"
