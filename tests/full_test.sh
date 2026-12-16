#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The desktop half of the full image without an engine: the Dockerfile's
# qt-desktop and full stages as text, with the RUN commands that download or
# install something run against stub tools (their paths redirected into a
# scratch folder), the notice the image carries, the LGPL text, and the smoke
# script smoke/full-desktop.sh, whose sections run against stand-ins.
# This shows the logic and not the image: building the image and running the
# smoke script in it is a by-hand step.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

images=$DEVENV_ROOT
dockerfile=$images/Dockerfile
versions=$images/versions.env
notice_in=$images/NOTICE.in
smoke=$images/smoke/full-desktop.sh
sample=$images/smoke/qt-sample
lgpl=$DEVENV_ROOT/notices/LGPL-3.0-only.txt
gpl=$DEVENV_ROOT/notices/GPL-3.0-only.txt

for f in "$dockerfile" "$versions" "$notice_in" "$smoke" "$lgpl" "$gpl" \
    "$sample/CMakeLists.txt" "$sample/main.cpp" "$sample/Main.qml" "$sample/fill.frag"; do
    [[ -f $f ]] || fail "missing $f"
done
bash -n "$smoke" || fail "$smoke does not parse"

# The Qt modules the image installs, and only these: the LGPL ones. The base
# package of aqtinstall also holds qttools, qttranslations, qtwayland and qtdoc,
# so the base archives are named, and the modules are named one by one.
allowed_archives=(icu qtbase qtdeclarative qtsvg)
allowed_modules=(qtimageformats qtshadertools qtwebsockets)
# The Qt modules of the image, by the name of the module repository.
qt_repos=(qtbase qtdeclarative qtimageformats qtshadertools qtsvg qtwebsockets)

# A value of versions.env.
value() { sed -n "s/^$1=//p" "$versions"; }

# --- the Dockerfile's full stage as text --------------------------------------

# Logical lines of the Dockerfile: comment lines dropped, continuations joined.
logical() {
    grep -v '^[[:space:]]*#' "$dockerfile" |
        sed -e ':a' -e '/\\$/N; s/\\\n[[:space:]]*/ /; ta'
}
lines=$(logical)
# stage_of <name>: a stage from its FROM up to the next FROM.
stage_of() { awk -v n="$1" '/^FROM / { on = ($0 ~ (" AS " n "$")) } on' <<<"$lines"; }
stage=$(stage_of full)
desk=$(stage_of qt-desktop)
[[ $(grep -c '^FROM .* AS qt-desktop$' <<<"$lines") -eq 1 ]] || fail "not exactly one stage qt-desktop"
[[ $desk == "FROM base-tools AS qt-desktop"* ]] || fail "the stage qt-desktop is not built on base-tools"
[[ $(grep '^USER ' <<<"$desk") == "USER root" ]] || fail "the qt-desktop stage does not install as root"
[[ $(grep -c '^FROM .* AS full$' <<<"$lines") -eq 1 ]] || fail "not exactly one stage full"
[[ $stage == "FROM qt-desktop AS full"* ]] || fail "the stage full is not built on qt-desktop"
! grep -q '^FROM ' <<<"$(tail -n +2 <<<"$stage")" || fail "the full stage holds another FROM"

# The stage installs as root and ends as the image's user.
[[ $(grep '^USER ' <<<"$stage" | tr '\n' ' ') == "USER root USER dev " ]] ||
    fail "the full stage does not switch to root first and end as USER dev: $(grep '^USER ' <<<"$stage")"
[[ $(grep '^USER ' <<<"$stage" | head -n 1) == "USER root" ]] || fail "the full stage does not start as root"
first_user=$(grep -n '^USER root$' <<<"$stage" | cut -d: -f1)
first_run=$(grep -n '^RUN ' <<<"$stage" | head -n 1 | cut -d: -f1)
((first_user < first_run)) || fail "a RUN comes before USER root"
last_user=$(grep -n '^USER dev$' <<<"$stage" | tail -n 1 | cut -d: -f1)
last_run=$(grep -nE '^(RUN|COPY|ENV|ARG) ' <<<"$stage" | tail -n 1 | cut -d: -f1)
((last_user > last_run)) || fail "an instruction comes after the final USER dev"

# The packages: every word of every dnf install line.
packages=$(grep -E '(^|[ &;])dnf install ' <<<"$stage" | tr ' ' '\n')
for p in xorg-x11-server-Xvfb xorg-x11-xauth xdotool brotli python3-pip python3-msgpack \
    python3-websockets python3-pillow; do
    grep -qxF "$p" <<<"$packages" || fail "the full stage installs no $p"
done
# No package that brings AGPL code with it: ImageMagick pulls in Ghostscript.
for p in ImageMagick ghostscript libgs; do
    ! grep -qxF "$p" <<<"$packages" || fail "the full stage installs $p, which brings AGPL packages"
done
# GTK 3 recommends poppler, which recommends the AGPL URW fonts; the stage that
# installs GTK 3 excludes them.
grep -qF -e "dnf install -y --exclude='urw-base35-*' " <<<"$desk" ||
    fail "the qt-desktop stage does not exclude the AGPL urw-base35 fonts"
# The GUI libraries are the qt-desktop stage's, which full is built on (the
# list is pinned in wasm_test.sh); full does not install them again.
desk_packages=$(grep -E '(^|[ &;])dnf install ' <<<"$desk" | tr ' ' '\n')
for p in libglvnd-devel mesa-libEGL-devel vulkan-headers fontconfig freetype dbus-libs libxkbcommon \
    libxkbcommon-x11 libX11-xcb xcb-util-cursor xcb-util-image xcb-util-keysyms xcb-util-renderutil \
    xcb-util-wm gtk3 mesa-dri-drivers dejavu-sans-fonts; do
    grep -qxF "$p" <<<"$desk_packages" || fail "the qt-desktop stage installs no $p"
    ! grep -qxF "$p" <<<"$packages" || fail "the full stage installs $p, which it inherits from qt-desktop"
done
# Node.js and PyYAML come from base.
! grep -Eq '^(nodejs|python3-pyyaml)$' <<<"$packages" || fail "the full stage reinstalls what base carries"

# No agent command-line tool in the image (the base smoke script checks the
# image itself), and nothing in the image that names a private host, forge or repo.
! grep -Eiq 'claude|opencode|anthropic' <<<"$stage" ||
    fail "the full stage mentions an agent tool: $(grep -Ei 'claude|opencode|anthropic' <<<"$stage")"
private='rai''cho|git''ea|nonbl''-dev\b|nonbl''-ext|nonbl''-sdk|libnonbl'
for f in "$dockerfile" "$versions" "$notice_in" "$smoke" "$sample"/*; do
    ! grep -Eiq "$private" "$f" || fail "$f names something private: $(grep -Eio "$private" "$f" | head -n 1)"
done

# Third-party hosts: the only hosts the Dockerfile names are the Qt sources'
# (code.qt.io), the repository's own page (the image label) and GitHub's (emsdk,
# simdjson and fmt). The desktop Qt comes from the host aqtinstall knows.
hosts=$(grep -oE '[a-z]+://[^/ "]+' "$dockerfile" | sort -u || true)
[[ $hosts == $'https://code.qt.io\nhttps://github.com' ]] || fail "the Dockerfile names other hosts: $hosts"

# fmt for WebAssembly is built in the qt-wasm stage, with its source, and
# copied to the same path. The WebAssembly qt-cmake finds it through the
# toolchain hook the qt-wasm stage writes into /opt/qt-wasm, which the full
# stage copies whole. No stage sets QT_ADDITIONAL_PACKAGES_PREFIX_PATH: the
# desktop qt-cmake reads it too, and would search the WebAssembly fmt first.
grep -qxF 'COPY --from=qt-wasm /opt/fmt-wasm /opt/fmt-wasm' <<<"$stage" ||
    fail "the full stage does not copy /opt/fmt-wasm to the same path"
grep -qxF 'COPY --from=qt-wasm /opt/qt-wasm /opt/qt-wasm' <<<"$stage" ||
    fail "the full stage does not copy /opt/qt-wasm, with the toolchain hook, to the same path"
! grep -qF QT_ADDITIONAL_PACKAGES_PREFIX_PATH <<<"$lines" ||
    fail "the Dockerfile sets QT_ADDITIONAL_PACKAGES_PREFIX_PATH, which the desktop qt-cmake reads too"
! grep -Eq 'emcmake|fmtlib|qt\.toolchain\.extra' <<<"$stage" || fail "the full stage builds, fetches or hooks fmt itself"
# The smoke scripts check both qt-cmakes: the WebAssembly one finds fmt in
# /opt/fmt-wasm with no prefix variable set, the desktop one Fedora's fmt.
for needle in 'find_package(fmt' 'env -u QT_ADDITIONAL_PACKAGES_PREFIX_PATH' fmt_DIR; do
    grep -qF -e "$needle" "$images/smoke/full-wasm.sh" || fail "smoke/full-wasm.sh does not name $needle"
done
for needle in 'find_package(fmt' fmt_DIR /usr/lib64/cmake/fmt; do
    grep -qF -e "$needle" "$images/smoke/full-desktop.sh" || fail "smoke/full-desktop.sh does not name $needle"
done
# The image's description says how each qt-cmake finds fmt.
grep -qF qt.toolchain.extra.cmake "$images/environment/full.md" ||
    fail "environment/full.md does not say the WebAssembly qt-cmake finds fmt through qt.toolchain.extra.cmake"
grep -qF "The desktop \`qt-cmake\` finds Fedora's fmt." "$images/environment/full.md" ||
    fail "environment/full.md does not say the desktop qt-cmake finds Fedora's fmt"
! grep -qF QT_ADDITIONAL_PACKAGES_PREFIX_PATH "$images/environment/full.md" ||
    fail "environment/full.md names QT_ADDITIONAL_PACKAGES_PREFIX_PATH, which the image does not set"

# Each ARG sits right before the first instruction that uses it: after the last
# package layer, and no RUN between the two.
numbered=$(grep -n '' <<<"$stage")
last_dnf=$(grep -E '(^|[ &;])dnf install ' <<<"$numbered" | tail -n 1 | cut -d: -f1)
for key in QT_VERSION EMSDK_VERSION QT_WASM_CONFIGURE QT_WASM_FORM FMT_VERSION; do
    at=$(grep -E "^[0-9]+:ARG $key(=.*)?\$" <<<"$numbered" | cut -d: -f1 || true)
    [[ -n $at ]] || fail "the full stage does not declare ARG $key"
    ((at > last_dnf)) || fail "ARG $key is declared before the last package layer"
    use=$(grep -E '^[0-9]+:(RUN|ENV) .*\$\{?'"$key"'\b' <<<"$numbered" | head -n 1 | cut -d: -f1)
    [[ -n $use ]] || fail "no RUN or ENV of the full stage uses $key"
    ((use > at)) || fail "$key is used before its ARG"
    between=$(awk -F: -v a="$at" -v u="$use" '$1 > a && $1 < u && $2 ~ /^RUN / { n++ } END { print n + 0 }' <<<"$numbered")
    ((between == 0)) || fail "a RUN lies between ARG $key and the instruction that uses it"
done

# --- Qt: the aqtinstall RUN ---------------------------------------------------

# The desktop Qt is installed in the qt-desktop stage, which full is built on.
aqt_run=$(grep -E '^RUN .*aqt install-qt' <<<"$desk")
[[ -n $aqt_run ]] || fail "no RUN of the qt-desktop stage installs Qt with aqt"
[[ $(grep -c 'aqt install-qt' <<<"$lines") -eq 1 ]] || fail "more than one aqt install"
! grep -q 'aqt install-qt' <<<"$stage" || fail "the full stage installs Qt itself"
! grep -Eiq '(curl|wget)[^|&;]*\|' <<<"$lines" || fail "the Dockerfile pipes a download into another command"
numbered_desk=$(grep -n '' <<<"$desk")
for key in QT_VERSION AQTINSTALL_VERSION; do
    at=$(grep -E "^[0-9]+:ARG $key(=.*)?\$" <<<"$numbered_desk" | cut -d: -f1)
    [[ -n $at ]] || fail "the qt-desktop stage does not declare ARG $key"
    use=$(grep -E '^[0-9]+:RUN .*\$\{?'"$key"'\b' <<<"$numbered_desk" | head -n 1 | cut -d: -f1)
    [[ -n $use ]] && ((use > at)) || fail "$key is used before its ARG in the qt-desktop stage"
    between=$(awk -F: -v a="$at" -v u="$use" '$1 > a && $1 < u && $2 ~ /^RUN / { n++ } END { print n + 0 }' <<<"$numbered_desk")
    ((between == 0)) || fail "a RUN lies between ARG $key and the instruction that uses it"
done
! grep -q 'COPY --from=qt-desktop' <<<"$stage" || fail "the full stage copies from qt-desktop, which it is built on"
grep -q 'install-qt linux desktop "\${QT_VERSION}" linux_gcc_64 ' <<<"$aqt_run" ||
    fail "the aqt install is not of the desktop Qt of QT_VERSION for linux_gcc_64"
grep -q '/opt/Qt' <<<"$aqt_run" || fail "Qt is not installed under /opt/Qt"
grep -qF '^[0-9]+\.[0-9]+\.[0-9]+$' <<<"$aqt_run" || fail "the aqt install does not check the format of the versions"
grep -qF 'aqtinstall==${AQTINSTALL_VERSION}' <<<"$aqt_run" || fail "aqtinstall is not pinned to AQTINSTALL_VERSION"
grep -q 'uname -m' <<<"$aqt_run" || fail "the aqt install does not require x86_64"
# pip compiles a dependency of aqtinstall that has no wheel for the image's
# Python, so the Python headers are installed before the aqt RUN.
devel_at=$(grep -E '^[0-9]+:RUN (.*[ &;])?dnf install .*\bpython3-devel\b' <<<"$numbered_desk" | head -n 1 | cut -d: -f1)
aqt_at=$(grep -E '^[0-9]+:RUN .*aqt install-qt' <<<"$numbered_desk" | cut -d: -f1)
[[ -n $devel_at ]] && ((devel_at < aqt_at)) || fail "the qt-desktop stage does not install python3-devel before the aqt RUN"
grep -q 'ENV PATH=/opt/Qt/\${QT_VERSION}/gcc_64/bin:' <<<"$stage" || fail "Qt's bin is not on PATH"

# The aqt RUN itself, with stubs: python3 makes a venv whose pip and aqt log
# their arguments, and aqt makes the qt-cmake the RUN looks for. The command
# text is the Dockerfile's, its paths redirected into a scratch folder.
aqtwork=$PWD/aqt
rm -rf "$aqtwork"
mkdir -p "$aqtwork/bin" "$aqtwork/stubs"
cat >"$aqtwork/stubs/python3" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == -m && $2 == venv ]]; then
    mkdir -p "$3/bin"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >>"$AQT_PIP_LOG"\n' >"$3/bin/pip"
    cat >"$3/bin/aqt" <<'AQT'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$AQT_LOG"
out=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    [[ ${args[i]} == -O ]] && out=${args[i + 1]}
done
mkdir -p "$out/$4/gcc_64/bin"
cp -r "$AQT_FIXTURE/." "$out/$4/gcc_64/"
[[ -z ${AQT_NO_QTCMAKE:-} ]] || exit 0
: >"$out/$4/gcc_64/bin/qt-cmake"
chmod +x "$out/$4/gcc_64/bin/qt-cmake"
AQT
    chmod +x "$3/bin/pip" "$3/bin/aqt"
    exit 0
fi
exit 1
STUB
cat >"$aqtwork/stubs/uname" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_ARCH:-x86_64}"
STUB
# rm does nothing for a call one of whose arguments matches STUB_RM_KEEP, a
# glob, so a deletion can be made to leave its files behind.
cat >"$aqtwork/stubs/rm" <<STUB
#!$(command -v bash)
for arg in "\$@"; do
    [[ -z \${STUB_RM_KEEP:-} || \$arg != \$STUB_RM_KEEP ]] || exit 0
done
exec $(command -v rm) "\$@"
STUB
chmod +x "$aqtwork/stubs/python3" "$aqtwork/stubs/uname" "$aqtwork/stubs/rm"
for t in bash env mkdir cat chmod printf cp find; do
    src=$(command -v "$t") && ln -sf "$src" "$aqtwork/bin/$t"
done
# What the qtdeclarative archive installs of its two GPL-3.0-only test helper
# modules, QuickTestUtils and QuickControlsTestUtils, with their QML plugin
# Qt.test.controls; and files of the LGPL modules, with names close to theirs,
# that stay.
gpl_testutils=(
    lib/libQt6QuickTestUtils.a lib/libQt6QuickTestUtils.prl
    lib/libQt6QuickControlsTestUtils.a lib/libQt6QuickControlsTestUtils.prl
    include/QtQuickTestUtils/QtQuickTestUtils
    include/QtQuickTestUtils/6.12.0/QtQuickTestUtils/private/viewtestutils_p.h
    include/QtQuickControlsTestUtils/qtquickcontrolstestutilsversion.h
    lib/cmake/Qt6QuickTestUtilsPrivate/Qt6QuickTestUtilsPrivateConfig.cmake
    lib/cmake/Qt6QuickControlsTestUtilsPrivate/Qt6QuickControlsTestUtilsPrivateTargets.cmake
    lib/cmake/Qt6Qml/QmlPlugins/Qt6QuickControlsTestUtilsPrivatepluginConfig.cmake
    metatypes/qt6quicktestutilsprivate_metatypes.json
    metatypes/qt6quickcontrolstestutilsprivate_metatypes.json
    mkspecs/modules/qt_lib_quicktestutilsprivate_private.pri
    modules/QuickTestUtilsPrivate.json modules/QuickControlsTestUtilsPrivate.json
    qml/Qt/test/controls/qmldir
    qml/Qt/test/controls/libquickcontrolstestutilsprivateplugin.so
)
lgpl_kept=(
    lib/libQt6Quick.so.6 lib/libQt6QuickTest.so.6 lib/libQt6QuickControls2.so.6
    lib/cmake/Qt6QuickTest/Qt6QuickTestConfig.cmake
    lib/cmake/Qt6Qml/QmlPlugins/Qt6qtquick2pluginConfig.cmake
    modules/QuickTest.json qml/QtTest/qmldir qml/QtQuick/Controls/qmldir
    sbom/qtdeclarative-6.12.0.spdx
)
mkdir -p "$aqtwork/fixture"
for f in "${gpl_testutils[@]}" "${lgpl_kept[@]}"; do
    mkdir -p "$aqtwork/fixture/${f%/*}"
    printf 'QuickTestUtils\n' >"$aqtwork/fixture/$f"
done
cmd=${aqt_run#RUN }
cmd=${cmd//\/tmp\/aqtenv/$aqtwork/aqtenv}
cmd=${cmd//\/opt\/Qt/$aqtwork/opt/Qt}
aqt_run_with() { # aqt_run_with <qt version> <aqtinstall version> [arch [no-qt-cmake [rm keeps]]]; sets rc
    rc=0
    rm -rf "$aqtwork/aqtenv" "$aqtwork/opt"
    : >"$aqtwork/aqt.log"
    : >"$aqtwork/pip.log"
    env -i PATH="$aqtwork/stubs:$aqtwork/bin" AQT_LOG="$aqtwork/aqt.log" AQT_PIP_LOG="$aqtwork/pip.log" \
        AQT_FIXTURE="$aqtwork/fixture" STUB_RM_KEEP="${5:-}" \
        STUB_ARCH="${3:-x86_64}" AQT_NO_QTCMAKE="${4:-}" QT_VERSION="$1" AQTINSTALL_VERSION="$2" \
        bash -o pipefail -c "$cmd" </dev/null >"$aqtwork/out" 2>&1 || rc=$?
}
# The words after a flag of the aqt command line, up to the next flag.
words_after() { # words_after <flag> <log>
    awk -v flag="$1" '{
        on = 0
        for (i = 1; i <= NF; i++) {
            if ($i == flag) { on = 1; continue }
            if ($i ~ /^-/) on = 0
            if (on) print $i
        }
    }' "$2" | sort | tr '\n' ' '
}
qt_version=$(value QT_VERSION)
aqt_version=$(value AQTINSTALL_VERSION)
aqt_run_with "$qt_version" "$aqt_version"
[[ $rc -eq 0 ]] || fail "the aqt RUN fails with good versions: $(<"$aqtwork/out")"
[[ $(wc -l <"$aqtwork/aqt.log") -eq 1 ]] || fail "aqt was run $(wc -l <"$aqtwork/aqt.log") times"
[[ $(<"$aqtwork/aqt.log") == "install-qt linux desktop $qt_version linux_gcc_64 "* ]] ||
    fail "aqt got the wrong command: $(<"$aqtwork/aqt.log")"
[[ $(<"$aqtwork/pip.log") == *"aqtinstall==$aqt_version"* ]] || fail "pip did not install the pinned aqtinstall: $(<"$aqtwork/pip.log")"
[[ ! -e $aqtwork/aqtenv ]] || fail "the aqt RUN left its virtual environment behind"
# Only the LGPL modules: the base archives and the modules are exactly the
# allowed ones, and a flag that widens either is refused.
[[ $(words_after --archives "$aqtwork/aqt.log") == "${allowed_archives[*]} " ]] ||
    fail "aqt installs the base archives '$(words_after --archives "$aqtwork/aqt.log")', not '${allowed_archives[*]}'"
[[ $(words_after -m "$aqtwork/aqt.log") == "${allowed_modules[*]} " ]] ||
    fail "aqt installs the modules '$(words_after -m "$aqtwork/aqt.log")', not '${allowed_modules[*]}'"
[[ $(words_after --modules "$aqtwork/aqt.log") == "" ]] || fail "aqt gets --modules, a second list of modules"
[[ $(tr ' ' '\n' <"$aqtwork/aqt.log" | grep '^-' | LC_ALL=C sort | tr '\n' ' ') == "--archives -O -m " ]] ||
    fail "aqt gets flags beyond --archives, -m and -O: $(<"$aqtwork/aqt.log")"
! grep -Eq 'addons|qt3d|qtcharts|qtdatavis3d|qtquick3d|qtquicktimeline|qtvirtualkeyboard|qtgraphs|qtlottie|qtwebengine|qttools|qtwayland|qttranslations|qtdoc' "$aqtwork/aqt.log" ||
    fail "aqt gets a module that is not LGPL-only: $(<"$aqtwork/aqt.log")"
[[ -x $aqtwork/opt/Qt/$qt_version/gcc_64/bin/qt-cmake ]] || fail "the RUN does not require the installed qt-cmake"
# The RUN fails for a Qt that lacks qt-cmake and for a malformed or hostile version.
for v in "" 6.12 "6.12.0;touch\${IFS}pwned" ../6.12.0 "6.12.0 x" v6.12.0 6.12.0-rc1; do
    aqt_run_with "$v" "$aqt_version"
    [[ $rc -ne 0 ]] || fail "the aqt RUN accepted the Qt version '$v'"
    [[ ! -s $aqtwork/pip.log && ! -s $aqtwork/aqt.log ]] || fail "the Qt version '$v' reached pip or aqt"
    aqt_run_with "$qt_version" "$v"
    [[ $rc -ne 0 ]] || fail "the aqt RUN accepted the aqtinstall version '$v'"
    [[ ! -s $aqtwork/pip.log && ! -s $aqtwork/aqt.log ]] || fail "the aqtinstall version '$v' reached pip or aqt"
done
aqt_run_with "$qt_version" "$aqt_version" x86_64 1
[[ $rc -ne 0 ]] || fail "the aqt RUN passed for a Qt without qt-cmake"
aqt_run_with "$qt_version" "$aqt_version" aarch64
[[ $rc -ne 0 ]] || fail "the aqt RUN installed x86_64 Qt binaries on aarch64"
[[ ! -s $aqtwork/aqt.log ]] || fail "aqt ran on aarch64"

# The two GPL-3.0-only test helper modules of qtdeclarative go in the RUN that
# installs them, so no layer holds them; every file named after them goes, the
# QML plugin Qt.test.controls with them, and the files of the LGPL modules stay.
grep -qi 'testutils' <<<"$aqt_run" || fail "the aqt RUN does not delete the TestUtils modules"
[[ $(grep -ci 'testutils' <<<"$lines") -eq 1 ]] || fail "a RUN other than the aqt install handles the TestUtils modules"
grep -qF 'qml/Qt/test' <<<"$aqt_run" || fail "the aqt RUN does not delete the QML plugin Qt.test.controls"
qtdir=$aqtwork/opt/Qt/$qt_version/gcc_64
aqt_run_with "$qt_version" "$aqt_version"
[[ $rc -eq 0 ]] || fail "the aqt RUN fails with the TestUtils modules installed: $(<"$aqtwork/out")"
for f in "${gpl_testutils[@]}"; do
    [[ ! -e $qtdir/$f ]] || fail "the aqt RUN leaves $f"
done
[[ -z $(find "$qtdir" -iname '*testutils*' -print -quit) ]] ||
    fail "the aqt RUN leaves $(find "$qtdir" -iname '*testutils*' -print -quit)"
[[ ! -e $qtdir/qml/Qt/test ]] || fail "the aqt RUN leaves the folder of Qt.test.controls"
for f in "${lgpl_kept[@]}"; do
    [[ -f $qtdir/$f ]] || fail "the aqt RUN deletes $f, a file of an LGPL module"
done
[[ -x $qtdir/bin/qt-cmake ]] || fail "the aqt RUN deletes qt-cmake"
# The build fails when a TestUtils file or the plugin's folder is left.
aqt_run_with "$qt_version" "$aqt_version" x86_64 "" '*[Tt]est[Uu]tils*'
[[ $rc -ne 0 ]] || fail "the aqt RUN passes although the TestUtils files are left"
[[ -e $qtdir/lib/libQt6QuickTestUtils.a ]] || fail "the stub rm did not keep the TestUtils files"
aqt_run_with "$qt_version" "$aqt_version" x86_64 "" '*/qml/Qt/test'
[[ $rc -ne 0 ]] || fail "the aqt RUN passes although the folder of Qt.test.controls is left"
[[ -e $qtdir/qml/Qt/test/controls/qmldir ]] || fail "the stub rm did not keep the folder of Qt.test.controls"

[[ $(value AQTINSTALL_VERSION) =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "AQTINSTALL_VERSION is not three numbers"
[[ $qt_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "QT_VERSION is not three numbers"

# --- the notice ---------------------------------------------------------------

# The template names its placeholders, and nothing it states about a version is
# written into it. The two markers of a QT_WASM_FORM start a line, and only
# there.
placeholders=$(grep -oE '@[A-Z_]+@' "$notice_in" | sort -u | tr '\n' ' ')
[[ $placeholders == "@EMSDK_VERSION@ @FMT_VERSION@ @IF_BUILD_TREE@ @IF_INSTALL@ @QT_COMMIT@ @QT_SERIES@ @QT_VERSION@ @QT_WASM_CONFIGURE@ " ]] ||
    fail "the notice template has the placeholders '$placeholders'"
! grep -Eq '.@IF_(BUILD_TREE|INSTALL)@' "$notice_in" || fail "a form marker of the notice template does not start its line"
! grep -Eq "$(value QT_VERSION | sed 's/\./\\./g')|$(value EMSDK_VERSION | sed 's/\./\\./g')|$(value FMT_VERSION | sed 's/\./\\./g')" "$notice_in" ||
    fail "the notice template holds a version that comes from versions.env"
grep -qF 'COPY NOTICE.in /tmp/NOTICE.in' <<<"$stage" || fail "the template is not copied to /tmp/NOTICE.in"
grep -qF 'COPY NOTICE-base.txt /tmp/NOTICE-base.txt' <<<"$stage" || fail "the base image's notice is not copied to /tmp/NOTICE-base.txt"
grep -qF 'COPY notices/LGPL-3.0-only.txt /usr/share/doc/nonbl-devenv/LGPL-3.0-only.txt' <<<"$stage" ||
    fail "the LGPL text is not copied to /usr/share/doc/nonbl-devenv"
grep -qF 'COPY notices/GPL-3.0-only.txt /usr/share/doc/nonbl-devenv/GPL-3.0-only.txt' <<<"$stage" ||
    fail "the GPL text is not copied to /usr/share/doc/nonbl-devenv"
# The GPL text is the Free Software Foundation's, as gnu.org publishes it.
[[ $(sha256sum <"$gpl" | cut -d' ' -f1) == 3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986 ]] ||
    fail "notices/GPL-3.0-only.txt is not the GPL version 3 text of gnu.org"

notice_run=$(grep -E '^RUN .*/usr/share/doc/nonbl-devenv/NOTICE' <<<"$stage")
[[ -n $notice_run ]] || fail "no RUN writes /usr/share/doc/nonbl-devenv/NOTICE"
nwork=$PWD/notice
rm -rf "$nwork"
mkdir -p "$nwork/bin" "$nwork/doc"
for t in bash env rm chmod printf cat grep; do
    src=$(command -v "$t") && ln -sf "$src" "$nwork/bin/$t"
done
ncmd=${notice_run#RUN }
ncmd=${ncmd//\/tmp\/NOTICE.in/$nwork/NOTICE.in}
ncmd=${ncmd//\/tmp\/NOTICE-base.txt/$nwork/NOTICE-base.txt}
ncmd=${ncmd//\/usr\/share\/doc\/nonbl-devenv/$nwork/doc}
notice_commit=$(value QT_COMMIT)
fmt_version=$(value FMT_VERSION)
notice_run_with() { # notice_run_with <qt> <wasm configure> <emsdk> [form [fmt]]; sets rc; the notice is in $nwork/doc/NOTICE
    rc=0
    rm -f "$nwork/doc/NOTICE"
    cp "$notice_in" "$nwork/NOTICE.in"
    cp "$images/NOTICE-base.txt" "$nwork/NOTICE-base.txt"
    cp "$lgpl" "$nwork/doc/LGPL-3.0-only.txt"
    cp "$gpl" "$nwork/doc/GPL-3.0-only.txt"
    chmod 600 "$nwork/doc/LGPL-3.0-only.txt" "$nwork/doc/GPL-3.0-only.txt"
    env -i PATH="$nwork/bin" QT_VERSION="$1" QT_WASM_CONFIGURE="$2" EMSDK_VERSION="$3" QT_WASM_FORM="${4-build-tree}" \
        FMT_VERSION="${5-$fmt_version}" QT_COMMIT="${notice_commit-}" \
        bash -o pipefail -c "$ncmd" </dev/null >"$nwork/out" 2>&1 || rc=$?
}
wasm_line=$(value QT_WASM_CONFIGURE)
emsdk_version=$(value EMSDK_VERSION)
notice_run_with "$qt_version" "$wasm_line" "$emsdk_version"
[[ $rc -eq 0 ]] || fail "the notice RUN fails: $(<"$nwork/out")"
notice=$nwork/doc/NOTICE
[[ ! -e $nwork/NOTICE.in && ! -e $nwork/NOTICE-base.txt ]] || fail "the notice RUN left the template or the base notice behind"
! grep -Eq '@[A-Z_]+@' "$notice" || fail "a placeholder is left in the notice"
grep -qF "Qt $qt_version" "$notice" || fail "the notice does not name Qt $qt_version"
series=${qt_version%.*}
grep -qF "https://download.qt.io/official_releases/qt/$series/$qt_version/submodules/" "$notice" ||
    fail "the notice does not give the Qt source at download.qt.io"
grep -qF -- "$wasm_line" "$notice" || fail "the notice does not quote the wasm configure line"
grep -qF -- "-platform wasm-emscripten" "$notice" || fail "the notice does not name the wasm platform"
grep -qF -- 'for m in qtbase qtsvg qtimageformats qtshadertools qtdeclarative qtwebsockets; do cmake --install $m --component sbom; done' "$notice" ||
    fail "the notice does not give the install of Qt's SBOM"
grep -qF 'LGPL-3.0-only' "$notice" || fail "the notice does not name the LGPL"
grep -qF '/usr/share/doc/nonbl-devenv/LGPL-3.0-only.txt' "$notice" || fail "the notice does not point at the LGPL text"
for m in "${qt_repos[@]}"; do
    grep -qw "$m" "$notice" || fail "the notice does not name the module $m"
done
grep -qF 'Apache-2.0' "$notice" || fail "the notice does not name Apache-2.0"
! grep -qi 'unmodified' <(sed -n '/^Qt /,/^Emscripten SDK /p' "$notice") || fail "the notice calls the Qt installation unmodified"
# The Qt libraries are used under the LGPL, the Qt tools are under the Qt tool
# licence, and the notice says nothing that claims every Qt file is LGPL.
grep -qF 'The desktop Qt libraries in this image are used under the GNU Lesser General' "$notice" ||
    fail "the notice does not say the desktop Qt libraries are used under the LGPL"
# Qt for WebAssembly is GPL-3.0-only or commercial: the notice says so, points
# at the GPL text, and says nothing of the LGPL about it.
wasm_part=$(sed -n '/^  The WebAssembly build of Qt/,/^Emscripten SDK /p' "$notice")
grep -qF 'is used here under the GNU General Public License, version 3' <<<"$wasm_part" ||
    fail "the notice does not say Qt for WebAssembly is used under the GPL"
grep -qF '/usr/share/doc/nonbl-devenv/GPL-3.0-only.txt' <<<"$wasm_part" || fail "the notice does not point at the GPL text"
grep -qF 'The complete source of this build is /opt/qt-wasm itself, the source' <<<"$wasm_part" ||
    fail "the notice of the build-tree form does not say the WebAssembly source is /opt/qt-wasm"
! grep -qF "none of Qt's source" <<<"$wasm_part" || fail "the notice of the build-tree form gives the install form's lines"
grep -qxF "  ./init-repository -f --module-subset=qtbase,qtdeclarative,qtwebsockets,qtshadertools,qtsvg,qtimageformats" <<<"$wasm_part" ||
    fail "the notice does not give the init-repository command that fetches the six modules"
grep -qF "https://code.qt.io/qt/qt5.git at the tag v$qt_version" <<<"$wasm_part" || fail "the notice does not link the WebAssembly Qt's source repository at its tag"
grep -qF "https://download.qt.io/official_releases/qt/$series/$qt_version/single/qt-everywhere-src-$qt_version.tar.xz" <<<"$wasm_part" ||
    fail "the notice does not link the source archive of the release"
! grep -Eq 'Lesser|LGPL' <<<"$wasm_part" || fail "the notice speaks of the LGPL for Qt for WebAssembly: $(grep -E 'Lesser|LGPL' <<<"$wasm_part")"
grep -qF 'are under the Qt tool licence,' "$notice" || fail "the notice does not name the Qt tool licence"
grep -qxF '  GPL-3.0-only WITH Qt-GPL-exception-1.0: the GNU General Public License,' "$notice" ||
    fail "the notice does not give the Qt tool licence as GPL-3.0-only WITH Qt-GPL-exception-1.0"
for tool in moc rcc qmlcachegen; do
    grep -qw "$tool" <(sed -n '/^  The Qt tools/,/^$/p' "$notice") || fail "the notice does not name the tool $tool"
done
grep -qF 'LICENSES folder of the Qt source' "$notice" || fail "the notice does not say where the tool licence's text is"
! grep -Eqi 'only (the )?LGPL|LGPL (modules|set)' "$notice" || fail "the notice claims Qt is LGPL only: $(grep -Eio 'only (the )?LGPL|LGPL (modules|set)' "$notice")"
for lib in QuickTestUtils QuickControlsTestUtils Qt.test.controls; do
    grep -qF "$lib" "$notice" || fail "the notice does not name $lib, which the image deletes from the release"
done
grep -qF 'rewrites the install prefix' "$notice" || fail "the notice does not say what aqtinstall changes in Qt"
# fmt for WebAssembly: its version, release archive, licence (MIT, with the
# exception for code embedded in a binary), where the licence file and the
# source are, and how it was built.
grep -qxF "fmt $fmt_version" "$notice" || fail "the notice has no entry for fmt $fmt_version"
fmt_part=$(sed -n '/^fmt /,/^The packages installed from the Fedora/p' "$notice")
for needle in "https://github.com/fmtlib/fmt/releases/download/$fmt_version/fmt-$fmt_version.zip" 'MIT' 'exception' \
    '/opt/fmt-wasm/src/LICENSE' '/opt/fmt-wasm' 'Victor Zverovich' 'static' \
    '-fwasm-exceptions -sSUPPORT_LONGJMP=wasm -pthread' '-DFMT_INSTALL=ON' 'emcmake cmake'; do
    grep -qF -e "$needle" <<<"$fmt_part" || fail "the notice's entry for fmt does not say '$needle'"
done
# The source of Qt and Emscripten, and the Fedora source packages, are
# published with each image tag.
grep -qF 'ghcr.io/nonbl/nonbl-devenv/source:<tag>' "$notice" || fail "the notice does not say where the complete source is published"
grep -qF 'Fedora source RPM' "$notice" || fail "the notice does not say the Fedora source RPMs are published"
# It names what the artifact holds, and what it leaves out: the prebuilt parts
# of the Emscripten SDK and the desktop Qt's ICU, which are under permissive
# licences. The sentences are read with their lines joined.
joined=$(tr -s ' \n' '  ' <"$notice")
for needle in 'The source of Qt, of Emscripten and of emsdk, with every Fedora source RPM of this image, is published with each image tag at ghcr.io/nonbl/nonbl-devenv/source:<tag>.' \
    'LLVM, Binaryen and Node.js, which emsdk installs prebuilt, and the ICU that the desktop Qt release bundles are under permissive licences, and their source is not carried there.'; do
    grep -qF -e "$needle" <<<"$joined" || fail "the notice does not say: $needle"
done
! grep -qF 'source of Qt and of the Emscripten SDK' <<<"$joined" ||
    fail "the notice says the source of the whole Emscripten SDK is published"
# The notice ends with the base image's notice, which the base stage installs
# as its own, set off by a blank line.
base_lines=$(wc -l <"$images/NOTICE-base.txt")
[[ $(tail -n "$base_lines" "$notice") == "$(<"$images/NOTICE-base.txt")" ]] || fail "the notice does not end with NOTICE-base.txt"
[[ -z $(tail -n "$((base_lines + 1))" "$notice" | head -n 1) ]] || fail "no blank line sets off the base image's notice"
grep -qxF 'simdjson' "$notice" || fail "the notice does not name simdjson"
for f in "$notice" "$nwork/doc/LGPL-3.0-only.txt" "$nwork/doc/GPL-3.0-only.txt"; do
    [[ $(stat -c %a "$f") == 644 ]] || fail "$f is mode $(stat -c %a "$f"), not 644"
done
build_tree_notice=$(<"$notice")

# The install form: the same notice up to the WebAssembly Qt's source, which
# the image does not hold. Its lines lead to that source (the repository at the
# tag and its commit, the init-repository command, the archive, and the
# configure, build and install commands verbatim) and none says it is in
# /opt/qt-wasm.
notice_run_with "$qt_version" "$wasm_line" "$emsdk_version" install
[[ $rc -eq 0 ]] || fail "the notice RUN fails for the install form: $(<"$nwork/out")"
! grep -Eq '@[A-Z_]+@' "$notice" || fail "a placeholder is left in the install form's notice"
[[ $(stat -c %a "$notice") == 644 ]] || fail "the install form's notice is mode $(stat -c %a "$notice"), not 644"
diff <(grep -v -e '^  The complete source' -e '^  tree it was built from\.$' <<<"$build_tree_notice") \
    <(sed -e '/^  cmake --install \.$/d' -e '/^  It was built in a folder of its own/,/^  above build and install it from that source\.$/d' "$notice") >/dev/null ||
    fail "the two forms' notices differ beyond the source of the WebAssembly Qt: $(diff <(echo "$build_tree_notice") "$notice")"
wasm_part=$(sed -n '/^  The WebAssembly build of Qt/,/^Emscripten SDK /p' "$notice")
flat=$(tr '\n' ' ' <<<"$wasm_part" | tr -s ' ')
for needle in "The WebAssembly build of Qt is in this image, in /opt/qt-wasm" \
    "https://code.qt.io/qt/qt5.git at the tag v$qt_version" \
    "./init-repository -f --module-subset=qtbase,qtdeclarative,qtwebsockets,qtshadertools,qtsvg,qtimageformats" \
    "https://download.qt.io/official_releases/qt/$series/$qt_version/single/qt-everywhere-src-$qt_version.tar.xz" \
    "(the commit $notice_commit)" \
    "./configure -qt-host-path /opt/Qt/$qt_version/gcc_64 $wasm_line -prefix /opt/qt-wasm/qtbase" \
    "cmake --build . --parallel -t qtbase -t qtdeclarative -t qtwebsockets -t qtshadertools -t qtsvg -t qtimageformats" \
    "cmake --install ." "installed into /opt/qt-wasm" "this image holds none of Qt's source" \
    "The complete source of this build is the repository above at that commit" "or the archive above" \
    "the commands above build and install it from that source"; do
    grep -qF -- "$needle" <<<"$flat" || fail "the install form's notice does not say '$needle'"
done
! grep -Eiq 'source[^.]*(is|in) /opt/qt-wasm' <<<"$flat" ||
    fail "the install form's notice says the source is in /opt/qt-wasm: $(grep -Eio 'source[^.]*(is|in) /opt/qt-wasm' <<<"$flat")"
! grep -qF '/opt/qt-wasm itself' <<<"$flat" || fail "the install form's notice gives the build-tree form's line"
# Each form's lines of the notice are within 79 columns.
for form in build-tree install; do
    notice_run_with "$qt_version" "$wasm_line" "$emsdk_version" "$form"
    ! sed -n '/^  It is built from the source/,/^Emscripten SDK /p' "$notice" |
        grep -v -e '^  \./configure -qt-host-path ' -e '^  cmake --build ' -e '^  for m in ' -e '^  \./init-repository ' -e '^  https://' |
        grep -Eq '^.{80,}$' ||
        fail "the $form form's notice has a prose line over 79 columns in the WebAssembly part"
done
# A form that is neither build-tree nor install fails the RUN.
for v in "" tree Install install\  build-tree,install; do
    notice_run_with "$qt_version" "$wasm_line" "$emsdk_version" "$v"
    [[ $rc -ne 0 ]] || fail "the notice RUN accepts the form '$v'"
done

# Other values land in the notice verbatim, an ampersand and a backslash included.
notice_run_with 7.1.2 '-a & -b \ -c' 8.7.6 build-tree 9.8.7
[[ $rc -eq 0 ]] || fail "the notice RUN fails for other values: $(<"$nwork/out")"
grep -qxF 'fmt 9.8.7' "$notice" || fail "the notice's fmt entry does not follow FMT_VERSION"
grep -qF 'releases/download/9.8.7/fmt-9.8.7.zip' "$notice" || fail "the notice's fmt archive does not follow FMT_VERSION"
grep -qF 'Qt 7.1.2' "$notice" || fail "the notice does not follow QT_VERSION"
grep -qF 'qt/7.1/7.1.2/submodules/' "$notice" || fail "the notice's source does not follow QT_VERSION"
grep -qF -- '-a & -b \ -c' "$notice" || fail "the notice does not quote the configure line verbatim"
grep -qF 'Emscripten SDK 8.7.6' "$notice" || fail "the notice does not follow EMSDK_VERSION"
grep -qF 'v7.1.2' "$notice" || fail "the notice's WebAssembly source tag does not follow QT_VERSION"
grep -qF 'qt/7.1/7.1.2/single/qt-everywhere-src-7.1.2.tar.xz' "$notice" || fail "the notice's source archive does not follow QT_VERSION"
notice_run_with 7.1.2 '-a & -b \ -c' 8.7.6 install 9.8.7
grep -qF 'at the tag v7.1.2 (the commit' "$notice" || fail "the install form's source tag does not follow QT_VERSION"
grep -qF '8.7.6) and Emscripten' "$notice" || fail "the notice's emsdk tag does not follow EMSDK_VERSION"
! grep -qF "$qt_version" "$notice" || fail "the notice still holds the Qt version of versions.env"
! grep -qF "$emsdk_version" "$notice" || fail "the notice still holds the Emscripten version of versions.env"
! grep -qF "$fmt_version" "$notice" || fail "the notice still holds the fmt version of versions.env"
# The template's lines pass through as they are: backslashes and surrounding
# blanks included.
printf '  keeps \\n and a \\\\ pair  \n\ttab\n' >"$nwork/odd.txt"
cp "$notice_in" "$nwork/NOTICE.in"
cp "$images/NOTICE-base.txt" "$nwork/NOTICE-base.txt"
cat "$nwork/odd.txt" >>"$nwork/NOTICE.in"
rc=0
env -i PATH="$nwork/bin" QT_VERSION=1.2.3 QT_WASM_CONFIGURE=x EMSDK_VERSION=1.2.3 FMT_VERSION=1.2.3 QT_WASM_FORM=build-tree \
    bash -o pipefail -c "$ncmd" </dev/null >"$nwork/out" 2>&1 || rc=$?
[[ $rc -eq 0 ]] || fail "the notice RUN fails for a template with backslashes: $(<"$nwork/out")"
[[ $(head -n "-$((base_lines + 1))" "$nwork/doc/NOTICE" | tail -n 2) == "$(cat "$nwork/odd.txt")" ]] ||
    fail "the notice RUN alters a template line with backslashes or blanks: $(head -n "-$((base_lines + 1))" "$nwork/doc/NOTICE" | tail -n 2)"
# A placeholder the RUN does not know fails the build, and so does a form
# marker that does not start its line, for either form.
for odd in '@UNKNOWN@' '  x @IF_INSTALL@ y' '  x @IF_BUILD_TREE@ y'; do
    for form in build-tree install; do
        cp "$notice_in" "$nwork/NOTICE.in"
        cp "$images/NOTICE-base.txt" "$nwork/NOTICE-base.txt"
        printf '%s\n' "$odd" >>"$nwork/NOTICE.in"
        rc=0
        env -i PATH="$nwork/bin" QT_VERSION=1.2.3 QT_WASM_CONFIGURE=x EMSDK_VERSION=1.2.3 FMT_VERSION=1.2.3 QT_WASM_FORM="$form" \
            bash -o pipefail -c "$ncmd" </dev/null >"$nwork/out" 2>&1 || rc=$?
        [[ $rc -ne 0 ]] || fail "the notice RUN of the $form form accepted a template line '$odd'"
    done
done
# A placeholder in the base image's notice, which is appended, fails the build
# as well: the check covers the whole notice.
cp "$notice_in" "$nwork/NOTICE.in"
cp "$images/NOTICE-base.txt" "$nwork/NOTICE-base.txt"
printf '@UNKNOWN@\n' >>"$nwork/NOTICE-base.txt"
rc=0
env -i PATH="$nwork/bin" QT_VERSION=1.2.3 QT_WASM_CONFIGURE=x EMSDK_VERSION=1.2.3 FMT_VERSION=1.2.3 QT_WASM_FORM=build-tree \
    bash -o pipefail -c "$ncmd" </dev/null >"$nwork/out" 2>&1 || rc=$?
[[ $rc -ne 0 ]] || fail "the notice RUN accepted a placeholder in NOTICE-base.txt"
# A missing base notice fails the build.
cp "$notice_in" "$nwork/NOTICE.in"
rm -f "$nwork/NOTICE-base.txt"
rc=0
env -i PATH="$nwork/bin" QT_VERSION=1.2.3 QT_WASM_CONFIGURE=x EMSDK_VERSION=1.2.3 FMT_VERSION=1.2.3 QT_WASM_FORM=build-tree \
    bash -o pipefail -c "$ncmd" </dev/null >"$nwork/out" 2>&1 || rc=$?
[[ $rc -ne 0 ]] || fail "the notice RUN passes without NOTICE-base.txt"

# --- the LGPL text -------------------------------------------------------------

[[ $(head -n 1 "$lgpl") == "GNU LESSER GENERAL PUBLIC LICENSE" ]] || fail "the LGPL text does not start as the licence does"
grep -qF 'Version 3, 29 June 2007' "$lgpl" || fail "the LGPL text is not version 3"
grep -qF 'END OF TERMS AND CONDITIONS' "$lgpl" || fail "the LGPL text is cut short"
grep -qF 'Preamble' "$lgpl" || fail "the LGPL text lacks its preamble"
# The image's copy is the text as the GNU licence text is published, verbatim.
[[ $(sha256sum "$lgpl" | cut -d' ' -f1) == 996af0513df21f7496288951c41428a03c174e9e4a9d63665c57d670f845ccb1 ]] ||
    fail "the LGPL text differs from the published text"

# --- the Qt sample ------------------------------------------------------------

grep -qE '^[[:space:]]*qt_add_qml_module\(' "$sample/CMakeLists.txt" || fail "the sample builds no QML module"
grep -qE '^[[:space:]]*qt_add_shaders\(' "$sample/CMakeLists.txt" || fail "the sample does not bake a shader"
for needle in QQuickView QT_VERSION_STR qVersion QSvgRenderer QWebSocket '"webp"' 'webp=%s' setGraphicsApi; do
    grep -qF "$needle" "$sample/main.cpp" || fail "the sample program lacks $needle"
done
