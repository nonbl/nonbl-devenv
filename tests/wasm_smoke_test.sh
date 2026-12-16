#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The smoke script of the full image's WebAssembly half,
# smoke/full-wasm.sh, run without an image: each section runs against a
# made-up image (stub Emscripten and Qt tools, a Qt folder with the files the
# script reads, a notice), and each check is shown to fail when what it checks
# is broken. This shows the script's logic and not the image; running it in the
# image is a by-hand step.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

images=$DEVENV_ROOT
versions=$images/versions.env
smoke=$images/smoke/full-wasm.sh
notice_in=$images/NOTICE.in

for f in "$versions" "$smoke" "$notice_in" "$images/smoke/qt-sample/CMakeLists.txt"; do
    [[ -f $f ]] || fail "missing $f"
done
bash -n "$smoke" || fail "$smoke does not parse"

value() { sed -n "s/^$1=//p" "$versions"; }
qt=$(value QT_VERSION)
emsdk=$(value EMSDK_VERSION)
qt_commit=$(value QT_COMMIT)
wasm=$(value QT_WASM_CONFIGURE)
fmt=$(value FMT_VERSION)

# What the script is meant to check, as text.
for needle in emsdk_env.sh 'emcc --version' --stack_size=8192 qt-cmake qt-smoke.js qt-smoke.wasm 0061736d \
    mkspecs/qconfig.pri wasm-exceptions QT_VERSION EMSDK_VERSION NOTICE 'Emscripten SDK' \
    'find_package(fmt 11.1 CONFIG REQUIRED)' 'env -u QT_ADDITIONAL_PACKAGES_PREFIX_PATH' fmt_DIR fmt::format \
    fmt-smoke.wasm FMT_VERSION fmt-config-version.cmake; do
    grep -qF -e "$needle" "$smoke" || fail "the smoke script lacks $needle"
done

work=$PWD/smoke
rm -rf "$work"
mkdir -p "$work"
export TMPDIR=$work

# Behind the stubs the script finds only these system tools.
sys=$work/sys
mkdir -p "$sys"
for t in bash env sh mktemp rm mkdir id grep sed awk head tail sort cat tr cut dirname basename readlink ls true false \
    chmod ln mv cp wc printf find od test; do
    src=$(command -v "$t") || continue
    ln -sf "$src" "$sys/$t"
done

# mkimage <root>: a made-up image under root. emsdk/ holds Emscripten with its
# environment script, whose tools are stubs that need that script sourced;
# qtbase/ is the WebAssembly Qt; tools/ holds a node that is not Emscripten's;
# doc/ the notice.
mkimage() {
    local root=$1
    rm -rf "$root"
    mkdir -p "$root/emsdk/upstream/emscripten" "$root/qtbase/bin" "$root/qtbase/lib/cmake/Qt6" \
        "$root/qtbase/mkspecs" "$root/tools" "$root/doc" "$root/fmt-wasm/lib/cmake/fmt" "$root/fmt-wasm/src"

    cat >"$root/emsdk/emsdk_env.sh" <<ENV
export EMSDK_SOURCED=1
export PATH="$root/emsdk/upstream/emscripten:\$PATH"
echo "Setting up EMSDK environment"
[[ -z \${STUB_ENV_FAIL:-} ]] || return 1
ENV
    cat >"$root/emsdk/.emscripten" <<'CONFIG'
import os
emsdk_path = os.path.dirname(os.getenv('EM_CONFIG')).replace('\\', '/')
NODE_JS = [emsdk_path + '/node/22.16.0_64bit/bin/node', '--stack_size=8192']
CONFIG

    cat >"$root/emsdk/upstream/emscripten/emcc" <<'STUB'
#!/usr/bin/env bash
[[ -n ${EMSDK_SOURCED:-} ]] || { echo "emcc: not in the emsdk environment" >&2; exit 1; }
if [[ ${1-} == --version ]]; then
    echo "emcc (Emscripten gcc/clang-like replacement + linker emulating GNU ld) ${STUB_EMCC_VERSION:-5.0.5} (2a1b3c4d)"
    echo "Copyright (C) 2025 the Emscripten authors (see AUTHORS.txt)"
    exit 0
fi
[[ -z ${STUB_EMCC_FAIL:-} ]] || { echo "emcc: boom" >&2; exit 1; }
out=
while (($# > 0)); do
    [[ $1 == -o ]] && out=$2
    shift
done
echo 'js' >"$out"
[[ -z ${STUB_EMCC_NOWASM:-} ]] || exit 0
printf '\000asm\001\000\000\000' >"${out%.js}.wasm"
STUB
    chmod +x "$root/emsdk/upstream/emscripten/emcc"

    # qt-cmake and cmake record what they are given and need the environment.
    # A project that asks for fmt finds it as Qt's toolchain lets it: through
    # the prefixes of qt.toolchain.extra.cmake beside the toolchain, then those
    # of QT_ADDITIONAL_PACKAGES_PREFIX_PATH, each searched only under a root
    # path, as Emscripten's toolchain asks. The folder found is fmt_DIR in the
    # build's cache.
    cat >"$root/qtbase/bin/qt-cmake" <<'STUB'
#!/usr/bin/env bash
[[ -n ${EMSDK_SOURCED:-} ]] || { echo "qt-cmake: not in the emsdk environment" >&2; exit 1; }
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
prefixes=() roots=()
if [[ -f $hook ]]; then
    mapfile -t prefixes < <(sed -n 's/^list(PREPEND CMAKE_PREFIX_PATH \(.*\))$/\1/p' "$hook")
    mapfile -t roots < <(sed -n 's/^list(PREPEND CMAKE_FIND_ROOT_PATH \(.*\))$/\1/p' "$hook")
fi
IFS=':;' read -ra listed <<<"${QT_ADDITIONAL_PACKAGES_PREFIX_PATH-}"
for prefix in "${listed[@]}"; do
    prefixes+=("$prefix/lib/cmake")
    roots+=("$prefix")
done
for prefix in "${prefixes[@]}"; do
    [[ -f $prefix/fmt/fmt-config.cmake ]] || continue
    for root in "${roots[@]}"; do
        if [[ $prefix == "$root"/* ]]; then
            printf 'fmt_DIR:PATH=%s\n' "$prefix/fmt" >"$build/CMakeCache.txt"
            exit 0
        fi
    done
done
echo "Could not find a package configuration file provided by \"fmt\"" >&2
exit 1
STUB
    cat >"$root/tools/cmake" <<'STUB'
#!/usr/bin/env bash
[[ -n ${EMSDK_SOURCED:-} ]] || { echo "cmake: not in the emsdk environment" >&2; exit 1; }
[[ -z ${STUB_BUILD_FAIL:-} ]] || { echo "cmake: boom" >&2; exit 1; }
printf 'cmake %s\n' "$*" >>"$STUB_LOG"
[[ $1 == --build ]] || exit 0
name=qt-smoke
[[ ${2##*/} != fmt-* ]] || name=fmt-smoke
[[ -n ${STUB_NO_JS:-} ]] || echo 'js' >"$2/$name.js"
case ${STUB_WASM:-good} in
good) printf '\000asm\001\000\000\000' >"$2/$name.wasm" ;;
bad) printf 'not wasm at all' >"$2/$name.wasm" ;;
empty) : >"$2/$name.wasm" ;;
none) ;;
esac
STUB
    printf '#!/usr/bin/env bash\necho "v22.23.1"\n' >"$root/tools/node"
    chmod +x "$root/qtbase/bin/qt-cmake" "$root/tools/cmake" "$root/tools/node"

    printf 'set(PACKAGE_VERSION "%s")\n' "$qt" >"$root/qtbase/lib/cmake/Qt6/Qt6ConfigVersionImpl.cmake"
    printf 'QT.global.enabled_features = version_tagging static cross_compile wasm-exceptions thread future\nQT.global.disabled_features = shared dbus wasm-simd128\n' \
        >"$root/qtbase/mkspecs/qconfig.pri"
    printf 'set(PACKAGE_VERSION "%s")\n' "$fmt" >"$root/fmt-wasm/lib/cmake/fmt/fmt-config-version.cmake"
    : >"$root/fmt-wasm/lib/cmake/fmt/fmt-config.cmake"
    printf 'MIT\n' >"$root/fmt-wasm/src/LICENSE"
    # The hook the qt-wasm stage writes beside the WebAssembly toolchain.
    printf 'list(PREPEND CMAKE_PREFIX_PATH %s/lib/cmake)\nlist(PREPEND CMAKE_FIND_ROOT_PATH %s)\n' \
        "$root/fmt-wasm" "$root/fmt-wasm" >"$root/qtbase/lib/cmake/Qt6/qt.toolchain.extra.cmake"
    mkdir -p "$root/qtbase/sbom"
    for m in qtbase qtsvg qtimageformats qtshadertools qtdeclarative qtwebsockets; do
        printf 'SPDXVersion: SPDX-2.3\n' >"$root/qtbase/sbom/$m-$qt.spdx"
    done

    # The image of the default QT_WASM_FORM: the folder above the prefix is
    # Qt's build tree, a git checkout, and the notice says so.
    mkdir -p "$root/.git"
    notice_of build-tree >"$root/doc/NOTICE"
}

# notice_of <form>: the notice the image's RUN writes for that QT_WASM_FORM.
notice_of() {
    local keep=@IF_BUILD_TREE@ drop=@IF_INSTALL@
    [[ $1 == build-tree ]] || { keep=@IF_INSTALL@ drop=@IF_BUILD_TREE@; }
    sed -e "/^$drop/d" -e "s|^$keep||" -e "s|@QT_VERSION@|$qt|g" -e "s|@QT_SERIES@|${qt%.*}|g" \
        -e "s|@QT_WASM_CONFIGURE@|$wasm|g" -e "s|@EMSDK_VERSION@|$emsdk|g" -e "s|@QT_COMMIT@|$qt_commit|g" -e "s|@FMT_VERSION@|$fmt|g" "$notice_in"
}

img=$work/img
mkimage "$img"

# run_smoke <env...> -- <sections...>; sets rc. The default environment is the
# lines of versions.env that matter and a good image.
run_smoke() {
    local envs=()
    while [[ $1 != -- ]]; do
        envs+=("$1")
        shift
    done
    shift
    rc=0
    env "PATH=$img/tools:$sys" "QT_VERSION=$qt" "EMSDK_VERSION=$emsdk" "FMT_VERSION=$fmt" "STUB_LOG=$work/stub.log" \
        "SMOKE_EMSDK=$img/emsdk" "SMOKE_QT_WASM=$img/qtbase" "SMOKE_FMT_WASM=$img/fmt-wasm" "SMOKE_DOC_DIR=$img/doc" \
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

# --- emsdk ---------------------------------------------------------------------

passes emsdk
refuses "emcc is another release" "5.0.4" emsdk STUB_EMCC_VERSION=5.0.4
refuses "emcc is a longer release number" "5.0.50" emsdk STUB_EMCC_VERSION=5.0.50
refuses "emcc reports no release" "emcc reports" emsdk STUB_EMCC_VERSION=nothing
refuses "the environment script fails" "emcc --version fails" emsdk STUB_ENV_FAIL=1
refuses "emcc fails to build a C program" "does not build a C program" emsdk STUB_EMCC_FAIL=1
refuses "emcc leaves no .wasm" "hello.wasm" emsdk STUB_EMCC_NOWASM=1
mv "$img/emsdk/emsdk_env.sh" "$work/env.away"
refuses "the environment script is missing" "emsdk_env.sh" emsdk
mv "$work/env.away" "$img/emsdk/emsdk_env.sh"
cp "$img/emsdk/.emscripten" "$work/emscripten.keep"
sed "s|, '--stack_size=8192'||" "$work/emscripten.keep" >"$img/emsdk/.emscripten"
refuses "Node.js has the default stack" "--stack_size=8192" emsdk
sed "s|8192|984|" "$work/emscripten.keep" >"$img/emsdk/.emscripten"
refuses "Node.js has the stack of another size" "--stack_size=8192" emsdk
rm "$img/emsdk/.emscripten"
refuses "the configuration is missing" "--stack_size=8192" emsdk
cp "$work/emscripten.keep" "$img/emsdk/.emscripten"
mkdir -p "$img/emsdk/node/bin"
cp "$img/tools/node" "$img/emsdk/node/bin/node"
refuses "Emscripten's Node.js is first on PATH" "Emscripten's Node.js is on PATH" emsdk "PATH=$img/emsdk/node/bin:$img/tools:$sys"
rm -r "$img/emsdk/node"
refuses "no node is on PATH" "node on PATH" emsdk "PATH=$sys"
needs emsdk EMSDK_VERSION

# --- qt ------------------------------------------------------------------------

passes qt
# The sample is configured by the WebAssembly qt-cmake, under Emscripten's
# environment, from a copy of the sample project, with the Ninja generator, and
# built.
grep -qE -- '^-S .*qt-sample -B .* -G Ninja$' "$work/stub.log" || fail "qt-cmake is not run on the sample: $(<"$work/stub.log")"
grep -qE '^cmake --build ' "$work/stub.log" || fail "the sample is not built"
refuses "qt-cmake is missing" "qt-cmake" qt "SMOKE_QT_WASM=$work/nowhere"
refuses "qt-cmake fails" "does not configure" qt STUB_QTCMAKE_FAIL=1
refuses "the environment script fails" "does not configure" qt STUB_ENV_FAIL=1
refuses "the build fails" "does not build" qt STUB_BUILD_FAIL=1
refuses "the build leaves no .js" "qt-smoke.js" qt STUB_NO_JS=1
refuses "the build leaves no .wasm" "qt-smoke.wasm" qt STUB_WASM=none
refuses "the .wasm is empty" "qt-smoke.wasm" qt STUB_WASM=empty
refuses "the .wasm is not WebAssembly" "qt-smoke.wasm" qt STUB_WASM=bad
refuses "the Qt is another release" "is not 6.1.0" qt QT_VERSION=6.1.0
printf 'set(PACKAGE_VERSION "6.12.00")\n' >"$img/qtbase/lib/cmake/Qt6/Qt6ConfigVersionImpl.cmake"
refuses "the Qt is a longer release number" "is not $qt" qt
printf 'set(PACKAGE_VERSION "%s")\n' "$qt" >"$img/qtbase/lib/cmake/Qt6/Qt6ConfigVersionImpl.cmake"
rm "$img/qtbase/lib/cmake/Qt6/Qt6ConfigVersionImpl.cmake"
refuses "the Qt records no version" "is not $qt" qt
printf 'set(PACKAGE_VERSION "%s")\n' "$qt" >"$img/qtbase/lib/cmake/Qt6/Qt6ConfigVersionImpl.cmake"
features=$img/qtbase/mkspecs/qconfig.pri
for feature in thread static wasm-exceptions; do
    cp "$features" "$work/qconfig.keep"
    # Disabled rather than enabled: the word moves to the other line.
    sed -e "s/ $feature\b//" -e "s/^\(QT.global.disabled_features = .*\)\$/\1 $feature/" "$work/qconfig.keep" >"$features"
    refuses "the Qt is built without $feature" "feature $feature" qt
    grep -v '^QT.global.enabled_features' "$work/qconfig.keep" >"$features"
    refuses "the Qt records no enabled features ($feature)" "feature $feature" qt
    cp "$work/qconfig.keep" "$features"
done
# Qt Test, Qt Quick Test and the QML debugging services are left out: a library
# of the first two, a debugging plugin folder or a debugging plugin module in the
# build fails.
mkdir -p "$img/qtbase/lib"
for lib in Test QuickTest; do
    : >"$img/qtbase/lib/libQt6$lib.a"
    refuses "the Qt has libQt6$lib" "libQt6$lib" qt
    rm "$img/qtbase/lib/libQt6$lib.a"
done
mkdir -p "$img/qtbase/plugins/qmltooling"
refuses "the Qt has the QML debugging plugins" "QML debugging services" qt
rmdir "$img/qtbase/plugins/qmltooling"
mkdir -p "$img/qtbase/mkspecs/modules"
: >"$img/qtbase/mkspecs/modules/qt_plugin_qmldbg_server.pri"
refuses "the Qt has a debugging plugin module" "QML debugging services" qt
rm "$img/qtbase/mkspecs/modules/qt_plugin_qmldbg_server.pri"
for module in qtbase qtsvg qtimageformats qtshadertools qtdeclarative qtwebsockets; do
    mv "$img/qtbase/sbom/$module-$qt.spdx" "$work/sbom.away"
    refuses "the Qt has no SBOM of $module" "SBOM of $module" qt
    : >"$img/qtbase/sbom/$module-$qt.spdx"
    refuses "the SBOM of $module is empty" "SBOM of $module" qt
    mv "$work/sbom.away" "$img/qtbase/sbom/$module-$qt.spdx"
done
# A feature that only contains the word, or is listed as disabled, is not enabled.
sed "s/ thread / threads /" "$features" >"$work/qconfig.other"
cp "$features" "$work/qconfig.keep"
cp "$work/qconfig.other" "$features"
refuses "the Qt lists threads, not thread" "feature thread" qt
cp "$work/qconfig.keep" "$features"
needs qt QT_VERSION

# --- fmt -----------------------------------------------------------------------

passes fmt
# A project that finds fmt with find_package and calls fmt::format is
# configured by the WebAssembly qt-cmake, under Emscripten's environment, with
# no prefix of its own and QT_ADDITIONAL_PACKAGES_PREFIX_PATH unset, so that
# the toolchain hook alone finds fmt; and built.
grep -qE -- '^-S .*fmt-sample -B .*fmt-wasm-build -G Ninja$' "$work/stub.log" || fail "qt-cmake is not run on the fmt project: $(<"$work/stub.log")"
! grep -qE -- 'CMAKE_PREFIX_PATH|CMAKE_FIND_ROOT_PATH' "$work/stub.log" || fail "the fmt project is given a prefix of its own: $(<"$work/stub.log")"
grep -qE '^cmake --build .*fmt-wasm-build' "$work/stub.log" || fail "the fmt project is not built"
refuses "qt-cmake is missing" "qt-cmake" fmt "SMOKE_QT_WASM=$work/nowhere"
refuses "qt-cmake fails" "does not configure" fmt STUB_QTCMAKE_FAIL=1
refuses "the environment script fails" "does not configure" fmt STUB_ENV_FAIL=1
refuses "the build fails" "does not build" fmt STUB_BUILD_FAIL=1
refuses "the build leaves no .js" "fmt-smoke.js" fmt STUB_NO_JS=1
refuses "the build leaves no .wasm" "fmt-smoke.wasm" fmt STUB_WASM=none
refuses "the .wasm is empty" "fmt-smoke.wasm" fmt STUB_WASM=empty
refuses "the .wasm is not WebAssembly" "fmt-smoke.wasm" fmt STUB_WASM=bad
# The toolchain hook finds fmt, and nothing else does it for the script: an
# image without the hook fails, whatever QT_ADDITIONAL_PACKAGES_PREFIX_PATH of
# the caller names.
hook=$img/qtbase/lib/cmake/Qt6/qt.toolchain.extra.cmake
mv "$hook" "$work/hook.away"
refuses "the toolchain hook is missing" "does not configure" fmt
refuses "the toolchain hook is missing and the caller names fmt's prefix" "does not configure" fmt \
    "QT_ADDITIONAL_PACKAGES_PREFIX_PATH=$img/fmt-wasm"
grep -F CMAKE_PREFIX_PATH "$work/hook.away" >"$hook"
refuses "the toolchain hook gives no root path" "does not configure" fmt
# fmt is the one in the image's prefix, as fmt_DIR in the build's cache says.
mkdir -p "$work/otherfmt/lib/cmake/fmt"
: >"$work/otherfmt/lib/cmake/fmt/fmt-config.cmake"
printf 'list(PREPEND CMAKE_PREFIX_PATH %s/lib/cmake)\nlist(PREPEND CMAKE_FIND_ROOT_PATH %s)\n' \
    "$work/otherfmt" "$work/otherfmt" >"$hook"
refuses "the toolchain hook finds another fmt" "$img/fmt-wasm/lib/cmake/fmt" fmt
mv "$work/hook.away" "$hook"
passes fmt "QT_ADDITIONAL_PACKAGES_PREFIX_PATH=$work/otherfmt"
passes fmt "QT_ADDITIONAL_PACKAGES_PREFIX_PATH=/nowhere"
# fmt is of FMT_VERSION, as its package version file says, with its licence and
# its configuration in the image.
refuses "fmt is another release" "is not 11.0.0" fmt FMT_VERSION=11.0.0
printf 'set(PACKAGE_VERSION "%s0")\n' "$fmt" >"$img/fmt-wasm/lib/cmake/fmt/fmt-config-version.cmake"
refuses "fmt is a longer release number" "is not $fmt" fmt
rm "$img/fmt-wasm/lib/cmake/fmt/fmt-config-version.cmake"
refuses "fmt records no version" "fmt-config-version.cmake" fmt
printf 'set(PACKAGE_VERSION "%s")\n' "$fmt" >"$img/fmt-wasm/lib/cmake/fmt/fmt-config-version.cmake"
mv "$img/fmt-wasm/lib/cmake/fmt/fmt-config.cmake" "$work/fmt-config.away"
refuses "fmt has no package configuration" "fmt-config.cmake" fmt
mv "$work/fmt-config.away" "$img/fmt-wasm/lib/cmake/fmt/fmt-config.cmake"
mv "$img/fmt-wasm/src/LICENSE" "$work/fmt-licence.away"
refuses "the source of fmt has no licence" "/src/LICENSE" fmt
: >"$img/fmt-wasm/src/LICENSE"
refuses "the licence of fmt is empty" "/src/LICENSE" fmt
mv "$work/fmt-licence.away" "$img/fmt-wasm/src/LICENSE"
needs fmt FMT_VERSION
passes fmt

# --- notice --------------------------------------------------------------------

passes notice
for needle in "Emscripten SDK $emsdk" "The WebAssembly build of Qt is in this image"; do
    cp "$img/doc/NOTICE" "$work/NOTICE.keep"
    grep -vF -- "$needle" "$work/NOTICE.keep" >"$img/doc/NOTICE" || true
    refuses "the notice lacks '$needle'" "$needle" notice
    cp "$work/NOTICE.keep" "$img/doc/NOTICE"
done
sed "s|Emscripten SDK $emsdk|Emscripten SDK 4.0.0|" "$img/doc/NOTICE" >"$work/NOTICE.other"
cp "$img/doc/NOTICE" "$work/NOTICE.keep"
cp "$work/NOTICE.other" "$img/doc/NOTICE"
refuses "the notice names another Emscripten release" "Emscripten SDK $emsdk" notice
cp "$work/NOTICE.keep" "$img/doc/NOTICE"
mv "$img/doc/NOTICE" "$work/NOTICE.away"
refuses "the notice is missing" NOTICE notice
mv "$work/NOTICE.away" "$img/doc/NOTICE"
needs notice EMSDK_VERSION
# The notice gives the source as the image holds it: /opt/qt-wasm itself when
# it is Qt's build tree, directions when it is an installation.
grep -qF 'The complete source of this build is /opt/qt-wasm itself' "$img/doc/NOTICE" ||
    fail "the build-tree notice does not say the source is /opt/qt-wasm"
cp "$img/doc/NOTICE" "$work/NOTICE.keep"
notice_of install >"$img/doc/NOTICE"
grep -qF "this image holds none of Qt's source" "$img/doc/NOTICE" || fail "the install notice gives no directions"
refuses "an image that keeps the build tree has the install notice" "The complete source of this build is /opt/qt-wasm itself" notice
mv "$img/.git" "$work/git.away"
passes notice
cp "$work/NOTICE.keep" "$img/doc/NOTICE"
refuses "an installed image has the build-tree notice" "this image holds none of Qt's source" notice
mv "$work/git.away" "$img/.git"
passes notice
# A notice that holds the lines of both forms is refused in either image.
{ cat "$work/NOTICE.keep"; notice_of install | grep -F "none of Qt's source"; } >"$img/doc/NOTICE"
refuses "the notice of an image that keeps the build tree also gives directions" "which is not this image's form" notice
mv "$img/.git" "$work/git.away"
{ notice_of install; grep -F 'The complete source of this build is /opt/qt-wasm itself' "$work/NOTICE.keep"; } >"$img/doc/NOTICE"
refuses "the notice of an installed image also says the source is /opt/qt-wasm" "which is not this image's form" notice
mv "$work/git.away" "$img/.git"
cp "$work/NOTICE.keep" "$img/doc/NOTICE"
passes notice

echo "wasm smoke test passed"
