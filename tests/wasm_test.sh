#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The WebAssembly half of the full image without an engine: the Dockerfile's
# qt-wasm stage and the lines of the full stage that copy it, as text, and each
# RUN of the stage that fetches or builds something run against stub tools
# (their paths redirected into a scratch folder). Every check is shown to fail
# on a Dockerfile broken in the way it guards against. This shows the logic and
# not the image: building the image and running smoke/full-wasm.sh in it
# is a by-hand step.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

images=$DEVENV_ROOT
dockerfile=$images/Dockerfile
versions=$images/versions.env
notice_in=$images/NOTICE.in

for f in "$dockerfile" "$versions" "$notice_in"; do
    [[ -f $f ]] || fail "missing $f"
done

value() { sed -n "s/^$1=//p" "$versions"; }
qt_version=$(value QT_VERSION)
qt_commit=$(value QT_COMMIT)
emsdk_version=$(value EMSDK_VERSION)
emsdk_commit=$(value EMSDK_COMMIT)
wasm_line=$(value QT_WASM_CONFIGURE)
fmt_version=$(value FMT_VERSION)
# init-repository also fetches qtlanguageserver, qtdeclarative's optional
# dependency, which the six targets do not build; configure skips it, or the
# install form's cmake --install . fails on its missing libraries.
[[ " $wasm_line " == *" -skip qtlanguageserver "* ]] ||
    fail "QT_WASM_CONFIGURE does not skip qtlanguageserver, which the build does not build"
modules=(qtbase qtdeclarative qtimageformats qtshadertools qtsvg qtwebsockets)

[[ $emsdk_commit =~ ^[0-9a-f]{40}$ ]] || fail "EMSDK_COMMIT is not 40 lower-case hex digits: '$emsdk_commit'"
[[ $qt_commit =~ ^[0-9a-f]{40}$ ]] || fail "QT_COMMIT is not 40 lower-case hex digits: '$qt_commit'"
[[ $fmt_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "FMT_VERSION is not three numbers: '$fmt_version'"
[[ $(value FMT_SHA256) =~ ^[0-9a-f]{64}$ ]] || fail "FMT_SHA256 is not 64 lower-case hex digits"

# stage_text <Dockerfile> <stage>: the stage's logical lines (comment lines
# dropped, continuations joined), from its FROM up to the next FROM.
stage_text() {
    grep -v '^[[:space:]]*#' "$1" |
        sed -e ':a' -e '/\\$/N; s/\\\n[[:space:]]*/ /; ta' |
        awk -v n="$2" '/^FROM / { on = ($0 ~ (" AS " n "$")) } on'
}

# The libraries the host Qt's tools and libQt6Gui load (OpenGL, EGL, X11,
# fontconfig, freetype, xkbcommon, D-Bus), by the package that provides them:
# the qt-desktop stage installs them, so the stage the WebAssembly Qt is built
# in (qt-wasm, on qt-desktop) and full (also on qt-desktop) have them.
gui_libs=(libglvnd-devel mesa-libEGL-devel mesa-dri-drivers vulkan-headers fontconfig freetype dejavu-sans-fonts
    dbus-libs libxkbcommon libxkbcommon-x11 libX11-xcb xcb-util-cursor xcb-util-image xcb-util-keysyms
    xcb-util-renderutil xcb-util-wm gtk3)

# --- the structure -------------------------------------------------------------

# check_structure <Dockerfile>: sets why and fails when the stage or its copy
# into full is not as it should be.
check_structure() {
    local df=$1 wasm full desk numbered at use between key pair lib packages
    wasm=$(stage_text "$df" qt-wasm)
    full=$(stage_text "$df" full)
    desk=$(stage_text "$df" qt-desktop)
    packages=$(grep -E '(^|[ &;])dnf install ' <<<"$desk" | tr ' ' '\n')
    for lib in "${gui_libs[@]}"; do
        grep -qxF "$lib" <<<"$packages" ||
            { why="the qt-desktop stage, which qt-wasm builds on, installs no $lib, which the host Qt's tools load"; return 1; }
    done
    ! grep -Eq '(^|[ &;])dnf install .*\blibglvnd' <<<"$full" ||
        { why="full installs the GUI libraries itself instead of inheriting them from qt-desktop"; return 1; }
    [[ $(grep -c '^FROM .* AS qt-wasm$' "$df") -eq 1 ]] || { why="not exactly one stage qt-wasm"; return 1; }
    [[ $wasm == "FROM qt-desktop AS qt-wasm"* ]] || { why="qt-wasm is not built on qt-desktop"; return 1; }
    [[ $(grep -n '^FROM .* AS qt-wasm$' "$df" | cut -d: -f1) -lt $(grep -n '^FROM .* AS full$' "$df" | cut -d: -f1) ]] ||
        { why="the stage qt-wasm comes after full"; return 1; }
    grep -qxF 'COPY --from=qt-wasm --chown=dev:dev /opt/emsdk /opt/emsdk' <<<"$full" ||
        { why="full does not copy /opt/emsdk, owned by dev, to the same path"; return 1; }
    grep -qxF 'COPY --from=qt-wasm /opt/qt-wasm /opt/qt-wasm' <<<"$full" ||
        { why="full does not copy /opt/qt-wasm to the same path"; return 1; }
    # The desktop qt-cmake reads QT_ADDITIONAL_PACKAGES_PREFIX_PATH too, so no
    # stage sets it: a desktop build would search the WebAssembly fmt first.
    ! grep -v '^[[:space:]]*#' "$df" | grep -qF QT_ADDITIONAL_PACKAGES_PREFIX_PATH ||
        { why="the Dockerfile sets QT_ADDITIONAL_PACKAGES_PREFIX_PATH, which the desktop qt-cmake reads too"; return 1; }
    ! grep -Eq 'emsdk install|init-repository|\./configure' <<<"$full" ||
        { why="full builds what the qt-wasm stage builds"; return 1; }
    grep -Eq '(^|[ &;])dnf install -y perl( |$)' <<<"$wasm" ||
        { why="the qt-wasm stage does not install perl, which init-repository is written in"; return 1; }
    ! grep -q '^USER dev$' <<<"$wasm" || { why="the qt-wasm stage drops to dev"; return 1; }
    ! grep -Eiq '(curl|wget)[^|&;]*\|' <<<"$wasm" || { why="the qt-wasm stage pipes a download into another command"; return 1; }
    ! grep -Eiq 'claude|opencode|anthropic' <<<"$wasm" || { why="the qt-wasm stage mentions an agent tool"; return 1; }
    # QT_WASM_FORM has one default, build-tree, declared before the first FROM;
    # the stages that use it declare it without a value.
    [[ $(grep -v '^[[:space:]]*#' "$df" | awk '/^FROM / { exit } /^ARG QT_WASM_FORM/') == 'ARG QT_WASM_FORM=build-tree' ]] ||
        { why="QT_WASM_FORM is not declared before the first FROM with the default build-tree"; return 1; }
    [[ $(grep -c '^ARG QT_WASM_FORM=' "$df") -eq 1 ]] || { why="a stage gives QT_WASM_FORM a value of its own"; return 1; }
    grep -qxF 'ARG QT_WASM_FORM' <<<"$full" || { why="the full stage does not declare ARG QT_WASM_FORM"; return 1; }
    # Each ARG right before the first RUN that uses it, with no RUN between.
    numbered=$(grep -n '' <<<"$wasm")
    for pair in EMSDK_VERSION:emsdk\ install EMSDK_COMMIT:emsdk\ install QT_VERSION:init-repository QT_COMMIT:init-repository \
        QT_WASM_FORM:init-repository QT_WASM_CONFIGURE:./configure FMT_VERSION:emcmake FMT_SHA256:emcmake; do
        key=${pair%%:*}
        at=$(grep -E "^[0-9]+:ARG $key(=.*)?\$" <<<"$numbered" | cut -d: -f1)
        [[ -n $at ]] || { why="the qt-wasm stage does not declare ARG $key"; return 1; }
        use=$(grep -E '^[0-9]+:RUN .*\$\{?'"$key"'\b' <<<"$numbered" | head -n 1 | cut -d: -f1)
        [[ -n $use ]] || { why="no RUN of the qt-wasm stage uses $key"; return 1; }
        ((use > at)) || { why="$key is used before its ARG"; return 1; }
        between=$(awk -F: -v a="$at" -v u="$use" '$1 > a && $1 < u && $2 ~ /^RUN / { n++ } END { print n + 0 }' <<<"$numbered")
        ((between == 0)) || { why="a RUN lies between ARG $key and the RUN that uses it"; return 1; }
        grep -E '^[0-9]+:RUN ' <<<"$numbered" | grep -F -e "${pair#*:}" >/dev/null ||
            { why="no RUN of the qt-wasm stage runs ${pair#*:}"; return 1; }
    done
    return 0
}

why=
check_structure "$dockerfile" || fail "$why"

# --- the RUNs against stubs ----------------------------------------------------

w=$PWD/wasm
bin=$w/bin
mkdir -p "$w"
rm -rf "${w:?}/bin"
mkdir -p "$bin" "$w/stubs"
for t in bash env sh rm cat cp printf echo mkdir grep sed cut tr head tail wc touch chmod dirname ls awk sort true find; do
    src=$(command -v "$t") && ln -sf "$src" "$bin/$t"
done

# git: logs each call; clone makes the folder with the tool the repository
# holds (emsdk's script, or init-repository and configure for qt5); the tags
# at HEAD and the submodule status come from the environment.
cat >"$w/stubs/git" <<'STUB'
#!/usr/bin/env bash
printf 'git %s\n' "$*" >>"$STUB_LOG"
dir=
if [[ ${1-} == -C ]]; then
    dir=$2
    shift 2
fi
case ${1-} in
clone)
    shift
    positional=()
    for a in "$@"; do [[ $a == -* ]] || positional+=("$a"); done
    dest=${positional[1]}
    mkdir -p "$dest"
    if [[ ${positional[0]} == */emsdk.git ]]; then
        cat >"$dest/emsdk" <<'EMSDK'
#!/usr/bin/env bash
printf 'emsdk %s\n' "$*" >>"$STUB_LOG"
case $1 in
install) mkdir -p "$(dirname "$0")/downloads" && : >"$(dirname "$0")/downloads/archive" ;;
activate) printf '%s' "${STUB_EMSCRIPTEN_CONFIG-}" >"$(dirname "$0")/.emscripten" ;;
esac
EMSDK
        chmod +x "$dest/emsdk"
    else
        printf '#!/usr/bin/env bash\nprintf "init-repository %%s\\n" "$*" >>"$STUB_LOG"\n' >"$dest/init-repository"
        chmod +x "$dest/init-repository"
    fi
    ;;
checkout) ;;
tag) printf '%s' "${STUB_TAGS-}" ;;
submodule)
    printf ' 0123 qtbase (%s)\n 4567 qtdeclarative (%s)\n' "${STUB_SUBMODULE_TAG:-v6.12.0}" "${STUB_SUBMODULE_TAG2:-${STUB_SUBMODULE_TAG:-v6.12.0}}"
    ;;
esac
exit "${STUB_GIT_EXIT:-0}"
STUB
chmod +x "$w/stubs/git"

# The RUN of the stage that holds a word, with the image's paths moved into the
# scratch folder.
run_text() { # run_text <Dockerfile> <word>
    local text
    text=$(stage_text "$1" qt-wasm | grep -E '^RUN ' | grep -F -e "$2" | head -n 1)
    [[ -n $text ]] || return 1
    text=${text#RUN }
    text=${text//\/opt\/emsdk/$w/emsdk}
    text=${text//\/opt\/qt-wasm/$w/qt-wasm}
    text=${text//\/opt\/Qt/$w/Qt}
    printf '%s' "$text"
}

# run_in_stubs <command> <env...>: sets rc; output in $w/out. QT_WASM_FORM is
# build-tree unless the environment given names another.
run_in_stubs() {
    local cmd=$1
    shift
    rc=0
    : >"$w/stub.log"
    env -i PATH="$w/stubs:$bin" STUB_LOG="$w/stub.log" QT_WASM_FORM=build-tree "$@" bash -o pipefail -c "$cmd" \
        </dev/null >"$w/out" 2>&1 || rc=$?
}

good_config="import os
emsdk_path = os.path.dirname(os.getenv('EM_CONFIG')).replace('\\\\', '/')
NODE_JS = emsdk_path + '/node/22.16.0_64bit/bin/node'
LLVM_ROOT = emsdk_path + '/upstream/bin'
"

# check_emsdk <Dockerfile>: the Emscripten RUN fetches the tag's commit, checks
# the tag, installs and activates the version, empties downloads.
check_emsdk() {
    local df=$1 cmd v c
    cmd=$(run_text "$df" 'emsdk install') || { why="no RUN installs emsdk"; return 1; }
    rm -rf "$w/emsdk"
    run_in_stubs "$cmd" EMSDK_VERSION="$emsdk_version" EMSDK_COMMIT="$emsdk_commit" STUB_TAGS="$emsdk_version" \
        STUB_EMSCRIPTEN_CONFIG="$good_config"
    [[ $rc -eq 0 ]] || { why="the emsdk RUN fails with good values: $(<"$w/out")"; return 1; }
    grep -qxF "git clone --quiet https://github.com/emscripten-core/emsdk.git $w/emsdk" "$w/stub.log" ||
        { why="emsdk is not cloned from its GitHub repository: $(<"$w/stub.log")"; return 1; }
    grep -qxF "git -C $w/emsdk checkout --quiet $emsdk_commit" "$w/stub.log" ||
        { why="emsdk is not checked out at EMSDK_COMMIT: $(<"$w/stub.log")"; return 1; }
    grep -qxF "git -C $w/emsdk tag --points-at HEAD" "$w/stub.log" || { why="the tag at the commit is not read"; return 1; }
    [[ $(grep '^emsdk ' "$w/stub.log" | tr '\n' '|') == "emsdk install $emsdk_version|emsdk activate $emsdk_version|" ]] ||
        { why="emsdk is not installed then activated at EMSDK_VERSION: $(<"$w/stub.log")"; return 1; }
    [[ ! -e $w/emsdk/downloads ]] || { why="the downloads folder is left behind"; return 1; }
    [[ -f $w/emsdk/.emscripten ]] || { why="activate did not run"; return 1; }
    # A value that is not three numbers, or a commit that is not 40 lower-case
    # hex digits, never reaches git.
    for v in "" 5.0 "5.0.5;touch\${IFS}pwned" ../5.0.5 "5.0.5 x" v5.0.5 5.0.5-rc1; do
        rm -rf "$w/emsdk"
        run_in_stubs "$cmd" EMSDK_VERSION="$v" EMSDK_COMMIT="$emsdk_commit" STUB_TAGS="$v"
        [[ $rc -ne 0 ]] || { why="the emsdk RUN accepts the version '$v'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the version '$v' reached git"; return 1; }
    done
    for c in "" "${emsdk_commit:0:39}" "${emsdk_commit}0" "${emsdk_commit^^}" 5.0.5 "${emsdk_commit:0:39}g"; do
        rm -rf "$w/emsdk"
        run_in_stubs "$cmd" EMSDK_VERSION="$emsdk_version" EMSDK_COMMIT="$c" STUB_TAGS="$emsdk_version"
        [[ $rc -ne 0 ]] || { why="the emsdk RUN accepts the commit '$c'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the commit '$c' reached git"; return 1; }
    done
    # A commit that no tag of the version names stops the build before emsdk runs.
    for t in "" 5.0.4 "5.0.50"; do
        rm -rf "$w/emsdk"
        run_in_stubs "$cmd" EMSDK_VERSION="$emsdk_version" EMSDK_COMMIT="$emsdk_commit" STUB_TAGS="$t"
        [[ $rc -ne 0 ]] || { why="the emsdk RUN accepts a commit tagged '$t'"; return 1; }
        ! grep -q '^emsdk ' "$w/stub.log" || { why="emsdk ran for a commit tagged '$t'"; return 1; }
    done
    # Another tag beside the version's is fine.
    rm -rf "$w/emsdk"
    run_in_stubs "$cmd" EMSDK_VERSION="$emsdk_version" EMSDK_COMMIT="$emsdk_commit" STUB_TAGS=$'latest\n'"$emsdk_version" \
        STUB_EMSCRIPTEN_CONFIG="$good_config"
    [[ $rc -eq 0 ]] || { why="the emsdk RUN refuses a commit that carries another tag too"; return 1; }
    # A failing git, or emsdk, fails the RUN.
    rm -rf "$w/emsdk"
    run_in_stubs "$cmd" EMSDK_VERSION="$emsdk_version" EMSDK_COMMIT="$emsdk_commit" STUB_TAGS="$emsdk_version" STUB_GIT_EXIT=1
    [[ $rc -ne 0 ]] || { why="the emsdk RUN passes although git fails"; return 1; }
    return 0
}

# check_node <Dockerfile>: the stack flag is added to the Node line that
# activate wrote, keeping its path, once.
check_node() {
    local df=$1 cmd config
    cmd=$(run_text "$df" 'NODE_JS') || { why="no RUN patches NODE_JS"; return 1; }
    mkdir -p "$w/emsdk"
    printf '%s' "$good_config" >"$w/emsdk/.emscripten"
    run_in_stubs "$cmd"
    [[ $rc -eq 0 ]] || { why="the Node RUN fails on a configuration activate wrote: $(<"$w/out")"; return 1; }
    config=$(<"$w/emsdk/.emscripten")
    grep -qxF "NODE_JS = [emsdk_path + '/node/22.16.0_64bit/bin/node', '--stack_size=8192']" <<<"$config" ||
        { why="the NODE_JS line is not the activated path plus the stack flag: $(grep NODE_JS <<<"$config")"; return 1; }
    [[ $(grep -c . <<<"$config") -eq $(grep -c . <<<"$good_config") ]] || { why="the Node RUN changes the number of lines"; return 1; }
    grep -qxF "LLVM_ROOT = emsdk_path + '/upstream/bin'" <<<"$config" || { why="the Node RUN changes another line"; return 1; }
    # Run twice, the line is the same.
    run_in_stubs "$cmd"
    [[ $rc -eq 0 && $(grep -o 'stack_size' "$w/emsdk/.emscripten" | wc -l) -eq 1 ]] ||
        { why="a second run adds the flag again or fails: $(grep NODE_JS "$w/emsdk/.emscripten")"; return 1; }
    # An absolute path, as an older emsdk wrote it, keeps its path.
    printf "NODE_JS = '/x/node'\nOTHER = 1\n" >"$w/emsdk/.emscripten"
    run_in_stubs "$cmd"
    grep -qxF "NODE_JS = ['/x/node', '--stack_size=8192']" "$w/emsdk/.emscripten" ||
        { why="a quoted path does not keep its path: $(<"$w/emsdk/.emscripten")"; return 1; }
    # A list without the flag is not rewritten, and the RUN fails rather than
    # leave the stack at its default.
    printf "NODE_JS = ['/x/node']\n" >"$w/emsdk/.emscripten"
    run_in_stubs "$cmd"
    [[ $rc -ne 0 ]] || { why="the Node RUN passes although the flag is not there"; return 1; }
    # No line, or two, is a failure rather than a silent pass.
    printf 'OTHER = 1\n' >"$w/emsdk/.emscripten"
    run_in_stubs "$cmd"
    [[ $rc -ne 0 ]] || { why="the Node RUN passes without a NODE_JS line"; return 1; }
    printf "NODE_JS = '/a'\nNODE_JS = '/b'\n" >"$w/emsdk/.emscripten"
    run_in_stubs "$cmd"
    [[ $rc -ne 0 ]] || { why="the Node RUN passes with two NODE_JS lines"; return 1; }
    rm -f "$w/emsdk/.emscripten"
    run_in_stubs "$cmd"
    [[ $rc -ne 0 ]] || { why="the Node RUN passes without a configuration"; return 1; }
    return 0
}

# check_sources <Dockerfile>: Qt's sources at the release's commit, the six
# modules.
check_sources() {
    local df=$1 cmd v c got
    cmd=$(run_text "$df" 'init-repository') || { why="no RUN fetches the Qt sources"; return 1; }
    rm -rf "$w/qt-wasm"
    run_in_stubs "$cmd" QT_VERSION="$qt_version" QT_COMMIT="$qt_commit" STUB_TAGS="v$qt_version"
    [[ $rc -eq 0 ]] || { why="the sources RUN fails with good values: $(<"$w/out")"; return 1; }
    grep -qxF "git clone --quiet https://code.qt.io/qt/qt5.git $w/qt-wasm" "$w/stub.log" ||
        { why="qt5 is not cloned from code.qt.io: $(<"$w/stub.log")"; return 1; }
    grep -qxF "git -C $w/qt-wasm checkout --quiet $qt_commit" "$w/stub.log" ||
        { why="qt5 is not checked out at QT_COMMIT: $(<"$w/stub.log")"; return 1; }
    got=$(sed -n 's/^init-repository //p' "$w/stub.log")
    [[ $got == "-f --module-subset="* ]] || { why="init-repository is not run with -f and --module-subset: '$got'"; return 1; }
    [[ $(tr ',' '\n' <<<"${got#-f --module-subset=}" | sort | tr '\n' ' ') == "$(printf '%s\n' "${modules[@]}" | sort | tr '\n' ' ')" ]] ||
        { why="init-repository fetches '${got#-f --module-subset=}', not exactly ${modules[*]}"; return 1; }
    # The module that follows the tag is the one the superproject records.
    grep -qF "submodule status qtbase qtdeclarative" "$w/stub.log" || { why="the submodules' tags are not read"; return 1; }
    for v in "" 6.12 "6.12.0;touch\${IFS}pwned" ../6.12.0 "6.12.0 x" v6.12.0 6.12.0-rc1; do
        rm -rf "$w/qt-wasm"
        run_in_stubs "$cmd" QT_VERSION="$v" QT_COMMIT="$qt_commit" STUB_TAGS="v$v"
        [[ $rc -ne 0 ]] || { why="the sources RUN accepts the Qt version '$v'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the Qt version '$v' reached git"; return 1; }
    done
    for c in "" "${qt_commit:0:39}" "${qt_commit}0" "${qt_commit^^}" v6.12.0 "${qt_commit:0:39}g"; do
        rm -rf "$w/qt-wasm"
        run_in_stubs "$cmd" QT_VERSION="$qt_version" QT_COMMIT="$c" STUB_TAGS="v$qt_version"
        [[ $rc -ne 0 ]] || { why="the sources RUN accepts the commit '$c'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the commit '$c' reached git"; return 1; }
    done
    for t in "" "v6.12.1" "6.12.0" "v6.12.00"; do
        rm -rf "$w/qt-wasm"
        run_in_stubs "$cmd" QT_VERSION="$qt_version" QT_COMMIT="$qt_commit" STUB_TAGS="$t"
        [[ $rc -ne 0 ]] || { why="the sources RUN accepts a commit tagged '$t'"; return 1; }
        ! grep -q '^init-repository' "$w/stub.log" || { why="init-repository ran for a commit tagged '$t'"; return 1; }
    done
    # Submodules that are not at the release fail the RUN.
    rm -rf "$w/qt-wasm"
    run_in_stubs "$cmd" QT_VERSION="$qt_version" QT_COMMIT="$qt_commit" STUB_TAGS="v$qt_version" STUB_SUBMODULE_TAG=v6.1.0
    [[ $rc -ne 0 ]] || { why="the sources RUN passes for submodules of another release"; return 1; }
    rm -rf "$w/qt-wasm"
    run_in_stubs "$cmd" QT_VERSION="$qt_version" QT_COMMIT="$qt_commit" STUB_TAGS="v$qt_version" STUB_SUBMODULE_TAG2=v6.1.0
    [[ $rc -ne 0 ]] || { why="the sources RUN passes for a qtdeclarative of another release"; return 1; }
    # The install form fetches the same sources into /opt/qt-wasm-build and
    # leaves /opt/qt-wasm to the installation.
    rm -rf "$w/qt-wasm" "$w/qt-wasm-build"
    run_in_stubs "$cmd" QT_VERSION="$qt_version" QT_COMMIT="$qt_commit" STUB_TAGS="v$qt_version" QT_WASM_FORM=install
    [[ $rc -eq 0 ]] || { why="the sources RUN fails for the install form: $(<"$w/out")"; return 1; }
    grep -qxF "git clone --quiet https://code.qt.io/qt/qt5.git $w/qt-wasm-build" "$w/stub.log" ||
        { why="the install form does not clone qt5 into /opt/qt-wasm-build: $(<"$w/stub.log")"; return 1; }
    grep -qxF "git -C $w/qt-wasm-build checkout --quiet $qt_commit" "$w/stub.log" ||
        { why="the install form does not check out QT_COMMIT in /opt/qt-wasm-build: $(<"$w/stub.log")"; return 1; }
    [[ $(sed -n 's/^init-repository //p' "$w/stub.log") == "$got" ]] ||
        { why="the install form runs init-repository otherwise: $(<"$w/stub.log")"; return 1; }
    [[ ! -e $w/qt-wasm ]] || { why="the install form fetches into /opt/qt-wasm"; return 1; }
    # A form that is neither build-tree nor install never reaches git.
    for v in "" tree Install build-tree\  "install;touch\${IFS}pwned" ../install; do
        rm -rf "$w/qt-wasm" "$w/qt-wasm-build"
        run_in_stubs "$cmd" QT_VERSION="$qt_version" QT_COMMIT="$qt_commit" STUB_TAGS="v$qt_version" QT_WASM_FORM="$v"
        [[ $rc -ne 0 ]] || { why="the sources RUN accepts the form '$v'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the form '$v' reached git"; return 1; }
    done
    return 0
}

# check_configure <Dockerfile>: Qt is configured with Emscripten's environment
# sourced, the host Qt, the given options and the prefix, then built for the
# six modules.
check_configure() {
    local df=$1 cmd v args targets
    cmd=$(run_text "$df" './configure') || { why="no RUN configures Qt"; return 1; }
    # cmake: the build makes qt-cmake in the build tree, the working
    # directory; the install copies it to the prefix, and with
    # STUB_INSTALL_EXTRA also leaves a file beside the prefix.
    cat >"$w/stubs/cmake" <<'STUB'
#!/usr/bin/env bash
printf 'cmake %s\n' "$*" >>"$STUB_LOG"
[[ -z ${STUB_CMAKE_FAIL-} ]] || exit 1
case $1 in
--build)
    [[ -n ${STUB_NO_QTCMAKE-} ]] || {
        mkdir -p qtbase/bin
        : >qtbase/bin/qt-cmake
        chmod +x qtbase/bin/qt-cmake
    }
    ;;
--install)
    [[ -z ${STUB_INSTALL_FAIL-} ]] || exit 1
    mkdir -p "$STUB_PREFIX/bin"
    cp qtbase/bin/qt-cmake "$STUB_PREFIX/bin/qt-cmake"
    [[ -z ${STUB_INSTALL_EXTRA-} ]] || : >"$STUB_PREFIX/../stray"
    ;;
esac
STUB
    chmod +x "$w/stubs/cmake"
    setup() { # setup [form]: the sources of that form (default build-tree)
        local src=$w/qt-wasm
        [[ ${1:-build-tree} == build-tree ]] || src=$w/qt-wasm-build
        rm -rf "$w/qt-wasm" "$w/qt-wasm-build" "$w/emsdk" "$w/pwned"
        mkdir -p "$src" "$w/emsdk"
        printf 'export EMSDK_ENV_SOURCED=1\n' >"$w/emsdk/emsdk_env.sh"
        cat >"$src/configure" <<'STUB'
#!/usr/bin/env bash
{
    printf 'configure sourced=%s\n' "${EMSDK_ENV_SOURCED-}"
    for a in "$@"; do printf 'arg %s\n' "$a"; done
} >>"$STUB_LOG"
[[ -z ${STUB_CONFIGURE_FAIL-} ]] || exit 1
STUB
        chmod +x "$src/configure"
    }
    local env_common=(QT_VERSION="$qt_version" STUB_PREFIX="$w/qt-wasm/qtbase")
    setup
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line"
    [[ $rc -eq 0 ]] || { why="the configure RUN fails with good values: $(<"$w/out")"; return 1; }
    grep -qxF 'configure sourced=1' "$w/stub.log" || { why="Emscripten's environment is not sourced before configure"; return 1; }
    args=$(sed -n 's/^arg //p' "$w/stub.log" | tr '\n' ' ')
    [[ $args == "-qt-host-path $w/Qt/$qt_version/gcc_64 $wasm_line -prefix $w/qt-wasm/qtbase " ]] ||
        { why="configure got '$args', not -qt-host-path, the options of QT_WASM_CONFIGURE and -prefix at the build tree"; return 1; }
    ! grep -q '^arg .* ' "$w/stub.log" || { why="configure gets an option with a space in it, so the options are one word"; return 1; }
    targets=$(grep '^cmake ' "$w/stub.log" | tr ' ' '\n' | sed -n '/^-t$/{n;p}' | sort | tr '\n' ' ')
    [[ $targets == "$(printf '%s\n' "${modules[@]}" | sort | tr '\n' ' ')" ]] ||
        { why="cmake builds the targets '$targets', not exactly ${modules[*]}"; return 1; }
    grep -qxF 'cmake --build . --parallel -t qtbase -t qtdeclarative -t qtwebsockets -t qtshadertools -t qtsvg -t qtimageformats' "$w/stub.log" ||
        { why="cmake is not asked to build the tree in place in parallel: $(grep '^cmake ' "$w/stub.log")"; return 1; }
    # The build-tree form installs Qt's SBOM, module by module in the order of
    # their dependencies, and nothing else: the tree, sources included, stays.
    local sboms
    sboms=$(printf 'cmake --install %s --component sbom\n' qtbase qtsvg qtimageformats qtshadertools qtdeclarative qtwebsockets)
    [[ $(grep '^cmake --install' "$w/stub.log") == "$sboms" ]] ||
        { why="the build-tree form does not install the SBOM of each module, in order, and nothing else: $(grep '^cmake --install' "$w/stub.log")"; return 1; }
    [[ -x $w/qt-wasm/configure && -x $w/qt-wasm/qtbase/bin/qt-cmake ]] ||
        { why="the build-tree form does not keep the build tree as the installation"; return 1; }
    # The install form configures the same way in /opt/qt-wasm-build, builds
    # the same targets, installs into the prefix and deletes the build folder:
    # /opt/qt-wasm holds the installation alone.
    local builds
    builds=$(grep '^cmake --build' "$w/stub.log")
    setup install
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" QT_WASM_FORM=install
    [[ $rc -eq 0 ]] || { why="the configure RUN fails for the install form: $(<"$w/out")"; return 1; }
    [[ $(sed -n 's/^arg //p' "$w/stub.log" | tr '\n' ' ') == "$args" ]] ||
        { why="the install form configures otherwise: $(sed -n 's/^arg //p' "$w/stub.log" | tr '\n' ' ')"; return 1; }
    [[ $(grep '^cmake ' "$w/stub.log") == "$builds"$'\ncmake --install .\n'"$sboms" ]] ||
        { why="the install form does not build as the build-tree form does, run cmake --install ., then install the SBOMs: $(grep '^cmake ' "$w/stub.log")"; return 1; }
    [[ ! -e $w/qt-wasm-build ]] || { why="the install form leaves the build folder"; return 1; }
    [[ $(ls -A "$w/qt-wasm") == qtbase && -x $w/qt-wasm/qtbase/bin/qt-cmake && ! -e $w/qt-wasm/qtbase/configure ]] ||
        { why="the install form does not leave the installation alone in /opt/qt-wasm: $(ls -A "$w/qt-wasm" 2>&1)"; return 1; }
    setup install
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" QT_WASM_FORM=install STUB_INSTALL_FAIL=1
    [[ $rc -ne 0 ]] || { why="the configure RUN passes although cmake --install fails"; return 1; }
    setup install
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" QT_WASM_FORM=install STUB_INSTALL_EXTRA=1
    [[ $rc -ne 0 ]] || { why="the configure RUN passes although /opt/qt-wasm holds more than the installation"; return 1; }
    setup install
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" QT_WASM_FORM=install STUB_NO_QTCMAKE=1
    [[ $rc -ne 0 ]] || { why="the configure RUN passes for the install form without a qt-cmake"; return 1; }
    for v in "" tree Install "install;touch\${IFS}pwned"; do
        setup install
        run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" QT_WASM_FORM="$v"
        [[ $rc -ne 0 ]] || { why="the configure RUN accepts the form '$v'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the form '$v' reached configure"; return 1; }
    done
    # Only options: any other character in the line is refused before configure.
    for v in "" "-static; touch $w/pwned" '$(touch pwned)' '-static && touch pwned' '-static | cat' '`touch pwned`' \
        "-static
-release" '-static >x' "-static 'x'" '-static "x"' '-static\x' '-static*' '-static$HOME'; do
        setup
        run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$v"
        [[ $rc -ne 0 ]] || { why="the configure RUN accepts the options '$v'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the options '$v' reached configure"; return 1; }
        [[ ! -e $w/pwned && ! -e $w/qt-wasm/pwned ]] || { why="the options '$v' ran a command"; return 1; }
    done
    # A failing configure stops the build, and a build without qt-cmake fails.
    setup
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" STUB_CONFIGURE_FAIL=1
    [[ $rc -ne 0 ]] || { why="the configure RUN passes although configure fails"; return 1; }
    ! grep -q '^cmake ' "$w/stub.log" || { why="cmake ran after a failed configure"; return 1; }
    setup
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" STUB_CMAKE_FAIL=1
    [[ $rc -ne 0 ]] || { why="the configure RUN passes although the build fails"; return 1; }
    setup
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line" STUB_NO_QTCMAKE=1
    [[ $rc -ne 0 ]] || { why="the configure RUN passes without a qt-cmake"; return 1; }
    # Without Emscripten's environment script the RUN fails.
    setup
    rm "$w/emsdk/emsdk_env.sh"
    run_in_stubs "$cmd" "${env_common[@]}" QT_WASM_CONFIGURE="$wasm_line"
    [[ $rc -ne 0 ]] || { why="the configure RUN passes without Emscripten's environment"; return 1; }
    return 0
}

# check_prune <Dockerfile>: the RUN after the build deletes Qt's precompiled
# headers and nothing else.
check_prune() {
    local df=$1 cmd f kept
    cmd=$(run_text "$df" 'cmake_pch') || { why="no RUN prunes the precompiled headers"; return 1; }
    [[ $(stage_text "$df" qt-wasm | grep -nE '^RUN ' | grep -F -e './configure' | cut -d: -f1) -lt \
        $(stage_text "$df" qt-wasm | grep -nE '^RUN ' | grep -F -e 'cmake_pch' | cut -d: -f1) ]] ||
        { why="the pruning comes before the build"; return 1; }
    # What stays: sources, objects, libraries, the generated headers and the
    # CMake package files qt-cmake reads, the git history, a precompiled header
    # that is not one of Qt's own targets, and the tools.
    kept=(
        qtbase/bin/qt-cmake
        qtbase/lib/libQt6Core.a
        qtbase/lib/cmake/Qt6/Qt6Config.cmake
        qtbase/lib/objects-Release/Core_resources_1/x.o
        qtbase/include/QtCore/qconfig.h
        qtbase/mkspecs/qconfig.pri
        qtbase/src/corelib/global/qglobal.cpp
        qtbase/src/corelib/CMakeFiles/Core.dir/global/qglobal.cpp.o
        qtbase/src/corelib/CMakeFiles/Core.dir/cmake_pch.hxx
        qtbase/src/corelib/CMakeFiles/Core.dir/cmake_pch.hxx.d
        qtdeclarative/src/qml/CMakeFiles/Qml.dir/build.make
        qtdeclarative/.git/HEAD
        .git/HEAD
        qtbase/doc/precompiled/header.pch
        qtbase/src/corelib/CMakeFiles/Core.dir/other.pch
        qtbase/build.ninja
        qtbase/.ninja_deps
    )
    local removed=(
        qtbase/src/corelib/CMakeFiles/Core.dir/cmake_pch.hxx.pch
        qtdeclarative/src/qml/CMakeFiles/Qml.dir/cmake_pch.hxx.pch
        qtdeclarative/src/quick/CMakeFiles/Quick.dir/cmake_pch.cxx.pch
        qtsvg/src/svg/CMakeFiles/Svg.dir/cmake_pch.hxx.pch
    )
    prune_tree() {
        rm -rf "$w/qt-wasm"
        for f in "${kept[@]}" "${removed[@]}"; do
            mkdir -p "$w/qt-wasm/$(dirname "$f")"
            printf 'x\n' >"$w/qt-wasm/$f"
        done
        chmod +x "$w/qt-wasm/qtbase/bin/qt-cmake"
    }
    prune_tree
    run_in_stubs "$cmd"
    [[ $rc -eq 0 ]] || { why="the prune RUN fails: $(<"$w/out")"; return 1; }
    for f in "${removed[@]}"; do
        [[ ! -e $w/qt-wasm/$f ]] || { why="the prune RUN leaves $f"; return 1; }
    done
    for f in "${kept[@]}"; do
        [[ -e $w/qt-wasm/$f ]] || { why="the prune RUN deletes $f"; return 1; }
    done
    run_in_stubs "$cmd"
    [[ $rc -eq 0 ]] || { why="a second prune fails: $(<"$w/out")"; return 1; }
    # A tree without qt-cmake fails the RUN.
    rm "$w/qt-wasm/qtbase/bin/qt-cmake"
    run_in_stubs "$cmd"
    [[ $rc -ne 0 ]] || { why="the prune RUN passes without a qt-cmake"; return 1; }
    # A precompiled header the pruning does not reach fails the RUN rather than
    # stay in the image unnoticed.
    prune_tree
    mkdir -p "$w/qt-wasm/qtbase/odd"
    : >"$w/qt-wasm/qtbase/odd/cmake_pch.hxx.pch"
    run_in_stubs "$cmd"
    [[ $rc -ne 0 ]] || { why="the prune RUN passes although a precompiled header is left"; return 1; }
    # An installation, the install form's /opt/qt-wasm, passes as it is.
    rm -rf "$w/qt-wasm"
    for f in qtbase/bin/qt-cmake qtbase/lib/libQt6Core.a qtbase/lib/cmake/Qt6/Qt6Config.cmake qtbase/include/QtCore/qconfig.h; do
        mkdir -p "$w/qt-wasm/$(dirname "$f")"
        printf 'x\n' >"$w/qt-wasm/$f"
    done
    chmod +x "$w/qt-wasm/qtbase/bin/qt-cmake"
    run_in_stubs "$cmd" QT_WASM_FORM=install
    [[ $rc -eq 0 && $(find "$w/qt-wasm" -type f | wc -l) -eq 4 ]] || { why="the prune RUN does not leave an installation as it is: $(<"$w/out")"; return 1; }
    return 0
}

# check_fmt <Dockerfile>: fmt for WebAssembly. One RUN, after the pruning of the
# precompiled headers, checks the format of FMT_VERSION and FMT_SHA256,
# downloads the release archive of FMT_VERSION, checks it against FMT_SHA256
# before unpacking it into /opt/fmt-wasm/src, which stays, configures it with
# Emscripten's environment sourced (emcmake), in Release, with the exception,
# longjmp and thread flags of the Qt build, installs it into /opt/fmt-wasm and
# leaves neither the download nor the build folder. The same RUN writes
# qt.toolchain.extra.cmake beside the WebAssembly Qt's toolchain, which must be
# there: exactly the two lines that put /opt/fmt-wasm first among the prefixes
# and the roots find_package searches. Nothing is written beside the desktop
# Qt's toolchain.
check_fmt() {
    local df=$1 cmd v s a f got flags url text
    text=$(stage_text "$df" qt-wasm)
    [[ $(grep -cE '^RUN .*FMT_VERSION' <<<"$text") -eq 1 ]] || { why="the qt-wasm stage has not exactly one RUN that uses FMT_VERSION"; return 1; }
    [[ $(grep -nE '^RUN ' <<<"$text" | grep -F -e 'cmake_pch' | cut -d: -f1) -lt \
        $(grep -nE '^RUN ' <<<"$text" | grep -F -e 'FMT_VERSION' | cut -d: -f1) ]] ||
        { why="the fmt RUN comes before the pruning of the precompiled headers"; return 1; }
    cmd=$(run_text "$df" 'FMT_VERSION') || { why="no RUN builds fmt"; return 1; }
    cmd=${cmd//\/opt\/fmt-wasm/$w/fmt-wasm}
    # The work folder may itself lie under /tmp (a runner's TMPDIR): it is
    # held aside while the Dockerfile's /tmp/ moves into the scratch folder.
    cmd=${cmd//"$w"/@WORK@}
    cmd=${cmd//\/tmp\//@WORK@/scratch/}
    cmd=${cmd//@WORK@/$w}
    url="https://github.com/fmtlib/fmt/releases/download/$fmt_version/fmt-$fmt_version.zip"
    # curl writes the archive to the file after -o; sha256sum -c compares the
    # sum on its line with the sum of the archive; bsdtar unpacks a tree whose
    # top folder --strip-components=1 removes into the folder after -C; emcmake
    # needs Emscripten's environment and records its arguments, the prefix
    # among them; cmake --install writes fmt's config into that prefix.
    cat >"$w/stubs/curl" <<'STUB'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >>"$STUB_LOG"
[[ -z ${STUB_CURL_FAIL-} ]] || exit 22
out=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    [[ ${args[i]} == -o ]] && out=${args[i + 1]}
done
printf 'the fmt archive' >"$out"
STUB
    cat >"$w/stubs/sha256sum" <<STUB
#!$(command -v bash)
printf 'sha256sum %s\\n' "\$*" >>"\$STUB_LOG"
read -r sum file
[[ \$sum == "\$(printf '%s' 'the fmt archive' | $(command -v sha256sum) | cut -d' ' -f1)" ]] || { echo "\$file: FAILED" >&2; exit 1; }
[[ -f \$file ]]
STUB
    cat >"$w/stubs/bsdtar" <<'STUB'
#!/usr/bin/env bash
printf 'bsdtar %s\n' "$*" >>"$STUB_LOG"
dest=
strip=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
    [[ ${args[i]} == -C ]] && dest=${args[i + 1]}
    [[ ${args[i]} == --strip-components=* ]] && strip=${args[i]#*=}
done
[[ -n $dest && $strip == 1 && -z ${STUB_BSDTAR_FAIL-} ]] || exit 1
mkdir -p "$dest"
: >"$dest/CMakeLists.txt"
[[ -n ${STUB_NO_LICENSE-} ]] || printf 'MIT\n' >"$dest/LICENSE"
STUB
    cat >"$w/stubs/emcmake" <<'STUB'
#!/usr/bin/env bash
printf 'emcmake sourced=%s\n' "${EMSDK_ENV_SOURCED-}" >>"$STUB_LOG"
[[ -n ${EMSDK_ENV_SOURCED-} && -z ${STUB_EMCMAKE_FAIL-} ]] || exit 1
prev=
for a in "$@"; do
    printf 'arg %s\n' "$a" >>"$STUB_LOG"
    [[ $a != -DCMAKE_INSTALL_PREFIX=* ]] || printf '%s' "${a#*=}" >"$STUB_STATE"
    [[ $prev != -B ]] || mkdir -p "$a"
    prev=$a
done
[[ -f $STUB_STATE ]]
STUB
    cat >"$w/stubs/cmake" <<'STUB'
#!/usr/bin/env bash
printf 'cmake %s\n' "$*" >>"$STUB_LOG"
[[ -z ${STUB_CMAKE_FAIL-} ]] || exit 1
if [[ $1 == --install && -z ${STUB_NO_FMT_CONFIG-} ]]; then
    prefix=$(<"$STUB_STATE")
    mkdir -p "$prefix/lib/cmake/fmt"
    : >"$prefix/lib/cmake/fmt/fmt-config.cmake"
fi
STUB
    chmod +x "$w/stubs/curl" "$w/stubs/sha256sum" "$w/stubs/bsdtar" "$w/stubs/emcmake" "$w/stubs/cmake"
    s=$(printf '%s' 'the fmt archive' | sha256sum | cut -d' ' -f1)
    local toolchain_dir=$w/qt-wasm/qtbase/lib/cmake/Qt6 hook
    hook=$toolchain_dir/qt.toolchain.extra.cmake
    fresh() {
        rm -rf "$w/fmt-wasm" "$w/scratch" "$w/fmt-state" "$w/emsdk" "$w/qt-wasm" "$w/Qt"
        mkdir -p "$w/scratch" "$w/emsdk" "$toolchain_dir" "$w/Qt/$qt_version/gcc_64/lib/cmake/Qt6"
        printf 'export EMSDK_ENV_SOURCED=1\n' >"$w/emsdk/emsdk_env.sh"
        : >"$toolchain_dir/qt.toolchain.cmake"
        : >"$w/Qt/$qt_version/gcc_64/lib/cmake/Qt6/qt.toolchain.cmake"
    }
    fresh
    run_in_stubs "$cmd" QT_VERSION="$qt_version" FMT_VERSION="$fmt_version" FMT_SHA256="$s" STUB_STATE="$w/fmt-state"
    [[ $rc -eq 0 ]] || { why="the fmt RUN fails with good values: $(<"$w/out") $(<"$w/stub.log")"; return 1; }
    [[ $(grep -c '^curl ' "$w/stub.log") -eq 1 ]] && grep -qF -e " $url" "$w/stub.log" ||
        { why="fmt is not downloaded once from $url: $(grep '^curl' "$w/stub.log")"; return 1; }
    grep -qE '^curl -[a-zA-Z]*f[a-zA-Z]* ' "$w/stub.log" || { why="curl does not fail on an HTTP error: $(grep '^curl' "$w/stub.log")"; return 1; }
    grep -q '^sha256sum -c' "$w/stub.log" || { why="the download is not checked with sha256sum -c"; return 1; }
    [[ $(grep -n '^sha256sum' "$w/stub.log" | cut -d: -f1) -lt $(grep -n '^bsdtar' "$w/stub.log" | cut -d: -f1) ]] ||
        { why="the archive is unpacked before its checksum is checked"; return 1; }
    grep -qxF "bsdtar -xf $w/scratch/fmt.zip -C $w/fmt-wasm/src --strip-components=1" "$w/stub.log" ||
        { why="the archive is not unpacked into /opt/fmt-wasm/src without its top folder: $(grep '^bsdtar' "$w/stub.log")"; return 1; }
    grep -qxF 'emcmake sourced=1' "$w/stub.log" || { why="Emscripten's environment is not sourced before emcmake"; return 1; }
    got=$(grep '^arg ' "$w/stub.log" | tr '\n' '|')
    [[ $got == "arg cmake|"* ]] || { why="emcmake does not run cmake: $got"; return 1; }
    [[ $(sed -n '/^arg -S$/{n;p}' "$w/stub.log") == "arg $w/fmt-wasm/src" ]] ||
        { why="emcmake does not configure the source kept in /opt/fmt-wasm/src: $got"; return 1; }
    for a in -DCMAKE_BUILD_TYPE=Release -DFMT_TEST=OFF -DFMT_DOC=OFF -DFMT_INSTALL=ON "-DCMAKE_INSTALL_PREFIX=$w/fmt-wasm"; do
        grep -qxF "arg $a" "$w/stub.log" || { why="emcmake is not given $a: $got"; return 1; }
    done
    [[ $(grep -c '^arg -DCMAKE_CXX_FLAGS=' "$w/stub.log") -eq 1 ]] || { why="emcmake is not given exactly one -DCMAKE_CXX_FLAGS: $got"; return 1; }
    flags=$(sed -n 's/^arg -DCMAKE_CXX_FLAGS=//p' "$w/stub.log")
    for f in -fwasm-exceptions -sSUPPORT_LONGJMP=wasm -pthread; do
        [[ " $flags " == *" $f "* ]] || { why="CMAKE_CXX_FLAGS lacks $f: '$flags'"; return 1; }
    done
    build=$(sed -n '/^arg -B$/{n;s/^arg //;p}' "$w/stub.log")
    [[ -n $build && $(grep '^cmake ' "$w/stub.log") == $'cmake --build '"$build"$'\ncmake --install '"$build" ]] ||
        { why="the configured build folder is not built then installed: $(grep -e '^cmake' "$w/stub.log")"; return 1; }
    [[ -f $w/fmt-wasm/lib/cmake/fmt/fmt-config.cmake ]] || { why="fmt is not installed into /opt/fmt-wasm"; return 1; }
    [[ -f $w/fmt-wasm/src/LICENSE && -f $w/fmt-wasm/src/CMakeLists.txt ]] || { why="the source is not kept in /opt/fmt-wasm/src"; return 1; }
    [[ -z $(find "$w/scratch" -mindepth 1 -print -quit) ]] || { why="the download or the build folder is left behind: $(ls "$w/scratch")"; return 1; }
    [[ -f $hook ]] || { why="no qt.toolchain.extra.cmake is written beside the WebAssembly toolchain"; return 1; }
    printf 'list(PREPEND CMAKE_PREFIX_PATH %s/lib/cmake)\nlist(PREPEND CMAKE_FIND_ROOT_PATH %s)\n' \
        "$w/fmt-wasm" "$w/fmt-wasm" >"$w/hook.want"
    cmp -s "$hook" "$w/hook.want" ||
        { why="qt.toolchain.extra.cmake does not hold exactly the two lines that prepend /opt/fmt-wasm: $(<"$hook")"; return 1; }
    [[ -z $(find "$w/Qt" -name qt.toolchain.extra.cmake -print -quit) ]] ||
        { why="a qt.toolchain.extra.cmake is written beside the desktop toolchain"; return 1; }
    # A version that is not three numbers, or a checksum that is not 64
    # lower-case hex digits, reaches no tool.
    for v in "" 12.1 "12.1.0;touch\${IFS}pwned" ../12.1.0 "12.1.0 x" v12.1.0 12.1.0-rc1; do
        fresh
        run_in_stubs "$cmd" FMT_VERSION="$v" FMT_SHA256="$s" STUB_STATE="$w/fmt-state"
        [[ $rc -ne 0 ]] || { why="the fmt RUN accepts the version '$v'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the fmt version '$v' reached a tool: $(<"$w/stub.log")"; return 1; }
    done
    for v in "" "${s:0:63}" "${s}0" "${s^^}" "${s:0:63}g" "$s x"; do
        fresh
        run_in_stubs "$cmd" FMT_VERSION="$fmt_version" FMT_SHA256="$v" STUB_STATE="$w/fmt-state"
        [[ $rc -ne 0 ]] || { why="the fmt RUN accepts the checksum '$v'"; return 1; }
        [[ ! -s $w/stub.log ]] || { why="the fmt checksum '$v' reached a tool: $(<"$w/stub.log")"; return 1; }
    done
    # An archive that does not match its checksum is never unpacked.
    fresh
    run_in_stubs "$cmd" FMT_VERSION="$fmt_version" FMT_SHA256="${s:0:63}0" STUB_STATE="$w/fmt-state"
    [[ $rc -ne 0 ]] || { why="the fmt RUN passes for an archive that does not match its checksum"; return 1; }
    ! grep -qE '^(bsdtar|emcmake)' "$w/stub.log" || { why="an archive that does not match its checksum is unpacked or built"; return 1; }
    # A failing step, a source without its licence and an installation without
    # fmt's config each fail the RUN.
    for f in STUB_CURL_FAIL STUB_BSDTAR_FAIL STUB_EMCMAKE_FAIL STUB_CMAKE_FAIL STUB_NO_LICENSE STUB_NO_FMT_CONFIG; do
        fresh
        run_in_stubs "$cmd" FMT_VERSION="$fmt_version" FMT_SHA256="$s" STUB_STATE="$w/fmt-state" "$f=1"
        [[ $rc -ne 0 ]] || { why="the fmt RUN passes although $f"; return 1; }
    done
    # Without Emscripten's environment script the RUN fails.
    fresh
    rm "$w/emsdk/emsdk_env.sh"
    run_in_stubs "$cmd" FMT_VERSION="$fmt_version" FMT_SHA256="$s" STUB_STATE="$w/fmt-state"
    [[ $rc -ne 0 ]] || { why="the fmt RUN passes without Emscripten's environment"; return 1; }
    # Without the WebAssembly toolchain beside it, the hook would be included by
    # nothing: the RUN fails.
    fresh
    rm "$toolchain_dir/qt.toolchain.cmake"
    run_in_stubs "$cmd" FMT_VERSION="$fmt_version" FMT_SHA256="$s" STUB_STATE="$w/fmt-state"
    [[ $rc -ne 0 ]] || { why="the fmt RUN passes without the WebAssembly toolchain"; return 1; }
    return 0
}

check_all() { # check_all <Dockerfile>: sets why
    check_structure "$1" && check_emsdk "$1" && check_node "$1" && check_sources "$1" && check_configure "$1" &&
        check_prune "$1" && check_fmt "$1"
}

why=
check_all "$dockerfile" || fail "$why"

# --- every check fails on a Dockerfile broken the way it guards against ---------

mutant=$PWD/Dockerfile.mutant
# mutates <description> <sed expression>: the Dockerfile with that change must
# differ from the original and fail the checks.
mutates() {
    local what=$1 expr=$2
    sed -E "$expr" "$dockerfile" >"$mutant"
    cmp -s "$dockerfile" "$mutant" && fail "the mutation '$what' changes nothing"
    why=
    if check_all "$mutant"; then
        fail "the checks pass although $what"
    fi
    [[ -n $why ]] || fail "the checks fail without a reason for: $what"
}

mutates "full does not copy the Emscripten tree" '/^COPY --from=qt-wasm --chown=dev:dev/d'
mutates "full copies the Emscripten tree to another path" 's|^(COPY --from=qt-wasm --chown=dev:dev /opt/emsdk) /opt/emsdk$|\1 /usr/local/emsdk|'
mutates "full copies the Emscripten tree owned by root" 's|^COPY --from=qt-wasm --chown=dev:dev |COPY --from=qt-wasm |'
mutates "full does not copy the Qt tree" '/^COPY --from=qt-wasm \/opt\/qt-wasm/d'
mutates "full copies the Qt tree to another path" 's|^(COPY --from=qt-wasm /opt/qt-wasm) /opt/qt-wasm$|\1 /opt/qt/wasm|'
mutates "full builds Qt itself" 's|^(FROM qt-desktop AS full)$|\1\nRUN ./configure -static|'
mutates "the qt-desktop stage lacks libglvnd" 's|^( *)libglvnd-devel \\$|\1libglvnd-nothing \\|'
mutates "the qt-desktop stage lacks fontconfig" 's|^( *)fontconfig \\$|\1fontconfig-nothing \\|'
mutates "the qt-desktop stage lacks libxkbcommon" 's|^( *)libxkbcommon \\$|\1libxkbcommon-nothing \\|'
mutates "full installs the libraries again" 's|^(FROM qt-desktop AS full)$|\1\nRUN dnf install -y libglvnd-devel|'
mutates "the stage is built on base" 's|^FROM qt-desktop AS qt-wasm$|FROM base-tools AS qt-wasm|'
mutates "the stage is renamed" 's|^FROM qt-desktop AS qt-wasm$|FROM qt-desktop AS wasm|'
mutates "perl is not installed" 's|dnf install -y perl|dnf install -y python3|'
mutates "the stage drops to dev" 's|^(FROM qt-desktop AS qt-wasm)$|\1\nUSER dev|'
mutates "a download is piped into a shell" 's|^(RUN dnf install -y perl .*)$|\1\nRUN curl -fsSL https://x/y \| sh|'
mutates "an ARG is declared early" 's|^ARG EMSDK_COMMIT$|ARG EMSDK_COMMIT\nRUN true|'
mutates "ARG QT_COMMIT is missing" '/^ARG QT_COMMIT$/d'
mutates "ARG QT_WASM_CONFIGURE is missing" '/^ARG QT_WASM_CONFIGURE$/{x;s/^/x/;/^xx$/{x;d};x}'
mutates "emsdk is not checked out at its commit" 's|checkout --quiet "\$\{EMSDK_COMMIT\}"|checkout --quiet "${EMSDK_VERSION}"|'
mutates "the emsdk commit format is not checked" 's|\[\[ "\$\{EMSDK_COMMIT\}" =~ [^ ]+ \]\]|true|'
mutates "the emsdk version format is not checked" 's|\[\[ "\$\{EMSDK_VERSION\}" =~ [^ ]+ \]\]|true|'
mutates "the emsdk tag is not checked" 's|&& git -C /opt/emsdk tag --points-at HEAD \| grep -qxF "\$\{EMSDK_VERSION\}"||'
mutates "the emsdk tag is matched as a prefix" 's|(tag --points-at HEAD \| grep -q)xF "\$\{EMSDK_VERSION\}"|\1F "${EMSDK_VERSION}"|'
mutates "emsdk is installed at another version" 's|emsdk install "\$\{EMSDK_VERSION\}"|emsdk install latest|'
mutates "emsdk is not activated" 's|&& /opt/emsdk/emsdk activate "\$\{EMSDK_VERSION\}"||'
mutates "the downloads stay" 's|&& rm -rf /opt/emsdk/downloads||'
mutates "emsdk is cloned from another host" 's|https://github.com/emscripten-core/emsdk.git|https://example.invalid/emsdk.git|'
mutates "the Node stack flag is missing" 's|--stack_size=8192|--stack_size=984|g'
mutates "the Node line is not checked to be one" 's|\[\[ "\$\(grep -c [^)]*\)" -eq 1 \]\]|true|'
mutates "the Node line is wrapped twice" 's|\(\[\^\[\]\.\*\)|(.*)|'
mutates "the Node RUN does not check its result" 's|&& grep -qE "\^NODE_JS = [^"]*" /opt/emsdk/.emscripten$||'
mutates "qt5 is not checked out at its commit" 's|checkout --quiet "\$\{QT_COMMIT\}"|checkout --quiet "v${QT_VERSION}"|'
mutates "the Qt commit format is not checked" 's|\[\[ "\$\{QT_COMMIT\}" =~ [^ ]+ \]\]|true|'
mutates "the Qt version format is not checked" '/AS qt-wasm$/,/AS full$/ s|\[\[ "\$\{QT_VERSION\}" =~ [^ ]+ \]\]|true|'
mutates "the Qt tag is not checked" 's|&& git -C /opt/qt-wasm tag --points-at HEAD \| grep -qxF "v\$\{QT_VERSION\}"||'
mutates "the Qt tag is matched as a prefix" 's|(tag --points-at HEAD \| grep -q)xF "v|\1F "v|'
mutates "qt5 is cloned from another host" 's|https://code.qt.io/qt/qt5.git|https://example.invalid/qt5.git|'
mutates "a module is dropped from the subset" 's|,qtimageformats||'
mutates "a module is added to the subset" 's|--module-subset=qtbase,|--module-subset=qtbase,qttools,|'
mutates "init-repository is not forced" 's| -f --module-subset| --module-subset|'
mutates "the submodules are not checked" 's|&& git submodule status qtbase qtdeclarative \| grep -c "\(v\$\{QT_VERSION\}\)" \| grep -qx 2||'
mutates "only one submodule is checked" 's|grep -qx 2$|grep -qx 1|'
mutates "the configure options are not checked" 's|\[\[ "\$\{QT_WASM_CONFIGURE\}" =~ [^ ]+ \]\]|true|'
mutates "the pattern of the options admits a semicolon" 's|\^\[-A-Za-z0-9_\[:blank:\]\]\+\$|^[-A-Za-z0-9_;[:blank:]]+$|'
mutates "Emscripten's environment is not sourced" 's|&& source /opt/emsdk/emsdk_env.sh||'
mutates "the host Qt is not named" 's|-qt-host-path "/opt/Qt/\$\{QT_VERSION\}/gcc_64" ||'
mutates "the prefix is not the build tree" 's|-prefix /opt/qt-wasm/qtbase|-prefix /usr/local|'
mutates "the options are quoted into one word" 's|\$\{QT_WASM_CONFIGURE\} -prefix|"${QT_WASM_CONFIGURE}" -prefix|'
mutates "a module is not built" 's| -t qtimageformats||'
mutates "a module is built that was not asked for" 's|-t qtsvg|-t qtsvg -t qttools|'
mutates "the build is not parallel" 's|cmake --build \. --parallel|cmake --build .|'
mutates "qt-cmake is not required" 's|&& test -x /opt/qt-wasm/qtbase/bin/qt-cmake$||'
mutates "QT_WASM_FORM has no default" 's|^ARG QT_WASM_FORM=build-tree$|ARG QT_WASM_FORM|'
mutates "the default form is install" 's|^ARG QT_WASM_FORM=build-tree$|ARG QT_WASM_FORM=install|'
mutates "a stage gives QT_WASM_FORM a value" 's|^ARG QT_WASM_FORM$|ARG QT_WASM_FORM=build-tree|'
mutates "the qt-wasm stage does not declare QT_WASM_FORM" '0,/^ARG QT_WASM_FORM$/{/^ARG QT_WASM_FORM$/d}'
mutates "the full stage does not declare QT_WASM_FORM" '/^ARG QT_WASM_FORM$/{x;s/^/x/;/^xx$/{x;d};x}'
mutates "the form is not checked" 's/\*\) false ;; esac/*) src=\/opt\/qt-wasm ;; esac/'
mutates "the install form builds in /opt/qt-wasm" 's|install\) src=/opt/qt-wasm-build|install) src=/opt/qt-wasm|'
mutates "the two RUNs of the install form use different folders" '0,/src=\/opt\/qt-wasm-build/s|src=/opt/qt-wasm-build|src=/opt/qt-wasm-src|'
mutates "the install form configures in another folder than it fetched into" '/QT_WASM_CONFIGURE\}" =~/{n;s|install\) src=/opt/qt-wasm-build|install) src=/opt/qt-wasm-src|}'
mutates "the install form does not install" 's|then cmake --install \.; fi|then true; fi|'
mutates "the SBOM is not installed" '/^    && for m in qtbase /,/^    done \\$/d'
mutates "the SBOM modules are installed out of order" 's|for m in qtbase qtsvg qtimageformats qtshadertools qtdeclarative|for m in qtbase qtdeclarative qtimageformats qtshadertools qtsvg|'
mutates "the install form keeps the build folder" 's|cd / && rm -rf -- "\$src" && ||'
mutates "the installation is not checked to be alone" 's| && "\$\(ls -A /opt/qt-wasm\)" == qtbase||'
mutates "the build-tree form installs too" 's|if \[\[ "\$\{QT_WASM_FORM\}" == install \]\]; then|if true; then|'

mutates "the precompiled headers are not pruned" '/^RUN find \/opt\/qt-wasm -type f -name .cmake_pch/,/test -x \/opt\/qt-wasm\/qtbase\/bin\/qt-cmake$/d'
mutates "the pruning deletes the objects" "s|-name 'cmake_pch\*\.pch'( -path '\*/CMakeFiles/\*' -delete)|-name '*.o'\1|"
mutates "the pruning deletes every .pch" "s|-name 'cmake_pch\*\.pch'( -path '\*/CMakeFiles/\*' -delete)|-name '*.pch'\1|"
mutates "the pruning deletes the CMakeFiles folders" "s|find /opt/qt-wasm -type f -name 'cmake_pch\*\.pch' -path '\*/CMakeFiles/\*' -delete|find /opt/qt-wasm -type d -name CMakeFiles -prune -exec rm -rf {} +|"
mutates "the pruning deletes the git history" "s|-name 'cmake_pch\*\.pch' -path '\*/CMakeFiles/\*' -delete|-name 'cmake_pch*.pch' -path '*/CMakeFiles/*' -delete -o -name .git -prune -exec rm -rf {} +|"
mutates "the pruning does not check what is left" '/-print -quit/d'
mutates "the pruning does not require qt-cmake" '/^RUN find \/opt\/qt-wasm -type f/,/^$/{/&& test -x/d}'

mutates "the fmt RUN is missing" '/^RUN \[\[ "\$\{FMT_VERSION\}"/,/rm -rf \/tmp\/fmt\.zip/d'
mutates "ARG FMT_VERSION is missing" '/^FROM qt-desktop AS qt-wasm$/,/^FROM qt-desktop AS full$/{/^ARG FMT_VERSION$/d}'
mutates "ARG FMT_SHA256 is missing" '/^FROM qt-desktop AS qt-wasm$/,/^FROM qt-desktop AS full$/{/^ARG FMT_SHA256$/d}'
mutates "a RUN lies between ARG FMT_SHA256 and the fmt RUN" 's|^ARG FMT_SHA256$|ARG FMT_SHA256\nRUN true|'
mutates "fmt is downloaded from another host" 's|https://github.com/fmtlib/fmt/releases/download|https://example.invalid/fmt/releases/download|'
mutates "another fmt version is downloaded" 's|download/\$\{FMT_VERSION\}/fmt-\$\{FMT_VERSION\}\.zip|download/12.0.0/fmt-12.0.0.zip|'
mutates "the fmt download does not fail on an HTTP error" 's|curl -fsSL -o /tmp/fmt\.zip|curl -sSL -o /tmp/fmt.zip|'
mutates "the fmt checksum is not checked" 's/^( *)&& echo "\$\{FMT_SHA256\}.*$/\1\&\& true \\/'
mutates "the fmt archive is unpacked before its checksum is checked" '/^ *&& echo "\$\{FMT_SHA256\}/d; s/^( *&& bsdtar -xf \/tmp\/fmt\.zip .*)$/\1\n    \&\& echo "${FMT_SHA256}  \/tmp\/fmt.zip" | sha256sum -c - \\/'
mutates "the fmt checksum format is not checked" 's|\[\[ "\$\{FMT_SHA256\}" =~ [^ ]+ \]\]|true|'
mutates "the fmt version format is not checked" 's|\[\[ "\$\{FMT_VERSION\}" =~ [^ ]+ \]\]|true|'
mutates "Emscripten's environment is not sourced for fmt" '/^FROM qt-desktop AS qt-wasm$/,/^FROM qt-desktop AS full$/{/^ARG FMT_SHA256$/,/^$/ s|&& source /opt/emsdk/emsdk_env\.sh||}'
mutates "fmt is not configured with emcmake" 's|&& emcmake cmake |\&\& cmake |'
mutates "fmt is built in Debug" '/^FROM qt-desktop AS qt-wasm$/,/^FROM qt-desktop AS full$/ s|-DCMAKE_BUILD_TYPE=Release|-DCMAKE_BUILD_TYPE=Debug|'
mutates "fmt is built without wasm exceptions" 's|-fwasm-exceptions ||'
mutates "fmt is built without wasm longjmp" 's|-sSUPPORT_LONGJMP=wasm ||'
mutates "fmt is built without threads" 's|wasm -pthread"|wasm"|'
mutates "fmt builds its tests" 's|-DFMT_TEST=OFF|-DFMT_TEST=ON|'
mutates "fmt builds its documentation" 's|-DFMT_DOC=OFF|-DFMT_DOC=ON|'
mutates "fmt is not installed" 's|-DFMT_INSTALL=ON|-DFMT_INSTALL=OFF|'
mutates "fmt is installed into another prefix" 's|-DCMAKE_INSTALL_PREFIX=/opt/fmt-wasm|-DCMAKE_INSTALL_PREFIX=/usr/local|'
mutates "fmt is installed into Emscripten's cache" 's|-DCMAKE_INSTALL_PREFIX=/opt/fmt-wasm|-DCMAKE_INSTALL_PREFIX=/opt/emsdk/upstream/emscripten/cache/sysroot|'
mutates "the fmt source is not kept" 's|/opt/fmt-wasm/src|/tmp/fmt-src|g'
mutates "the fmt archive's top folder is kept" '/^FROM qt-desktop AS qt-wasm$/,/^FROM qt-desktop AS full$/ s| --strip-components=1||'
mutates "fmt is not installed by cmake" 's|&& cmake --install /tmp/fmt-build|\&\& true|'
mutates "fmt's config is not required" '/&& test -f \/opt\/fmt-wasm\/lib\/cmake\/fmt\/fmt-config\.cmake/d'
mutates "fmt's licence is not required" '/&& test -f \/opt\/fmt-wasm\/src\/LICENSE/d'
mutates "the fmt download is left behind" 's|rm -rf /tmp/fmt\.zip /tmp/fmt-build|rm -rf /tmp/fmt-build|'
mutates "the fmt build folder is left behind" 's|rm -rf /tmp/fmt\.zip /tmp/fmt-build|rm -rf /tmp/fmt.zip|'
mutates "full sets QT_ADDITIONAL_PACKAGES_PREFIX_PATH" 's|^(COPY --from=qt-wasm /opt/fmt-wasm /opt/fmt-wasm)$|\1\nENV QT_ADDITIONAL_PACKAGES_PREFIX_PATH=/opt/fmt-wasm|'
mutates "the toolchain hook is not written" '/^ *>\/opt\/qt-wasm\/qtbase\/lib\/cmake\/Qt6\/qt\.toolchain\.extra\.cmake \\$/d'
mutates "the toolchain hook is written beside the desktop toolchain" 's|>/opt/qt-wasm/qtbase/lib/cmake/Qt6/qt\.toolchain\.extra\.cmake|>/opt/Qt/${QT_VERSION}/gcc_64/lib/cmake/Qt6/qt.toolchain.extra.cmake|'
mutates "the toolchain hook lacks the root path" "/^ *'list\(PREPEND CMAKE_FIND_ROOT_PATH \/opt\/fmt-wasm\)' \\\\\$/d"
mutates "the toolchain hook lacks the prefix path" "s|'list\(PREPEND CMAKE_PREFIX_PATH /opt/fmt-wasm/lib/cmake\)' ||"
mutates "the toolchain hook names another prefix" 's|CMAKE_PREFIX_PATH /opt/fmt-wasm/lib/cmake|CMAKE_PREFIX_PATH /usr/local/lib/cmake|'
mutates "the toolchain hook appends" 's|list\(PREPEND CMAKE_FIND_ROOT_PATH|list(APPEND CMAKE_FIND_ROOT_PATH|'
mutates "the toolchain hook holds a third line" "s|'list\(PREPEND CMAKE_FIND_ROOT_PATH /opt/fmt-wasm\)'|& 'set(CMAKE_FIND_DEBUG_MODE ON)'|"
mutates "the WebAssembly toolchain is not required" '/^ *&& test -f \/opt\/qt-wasm\/qtbase\/lib\/cmake\/Qt6\/qt\.toolchain\.cmake \\$/d'

# --- nothing private -----------------------------------------------------------

private='rai''cho|git''ea|nonbl''-dev\b|nonbl''-ext|nonbl''-sdk|lib''nonbl|nonbl''-ui|nonbl''-web|nonbl''-docs'
for f in "$dockerfile" "$versions" "$notice_in" "$images/smoke/full-wasm.sh" "$DEVENV_ROOT/tests/wasm_test.sh" \
    "$DEVENV_ROOT/tests/wasm_smoke_test.sh"; do
    ! grep -Eiq "$private" "$f" || fail "$f names something private: $(grep -Eio "$private" "$f" | head -n 1)"
done

# --- the notice ----------------------------------------------------------------

grep -qF 'The WebAssembly build of Qt is in this image' "$notice_in" || fail "the notice does not say the WebAssembly Qt is in the image"
grep -qF -- '-qt-host-path /opt/Qt/@QT_VERSION@/gcc_64' "$notice_in" || fail "the notice does not give the host Qt of the WebAssembly build"
grep -qF -- '-prefix /opt/qt-wasm/qtbase' "$notice_in" || fail "the notice does not give the prefix of the WebAssembly build"
grep -qF 'init-repository' "$notice_in" || fail "the notice does not say how the sources are fetched"
grep -qF 'static' "$notice_in" || fail "the notice does not say the WebAssembly libraries are static"
grep -qF 'GPL-3.0-only.txt' "$notice_in" || fail "the notice does not give the WebAssembly Qt's licence text"
grep -qxF '@IF_BUILD_TREE@  The complete source of this build is /opt/qt-wasm itself, the source' "$notice_in" ||
    fail "the notice does not say, for the build-tree form, that the WebAssembly Qt's source is /opt/qt-wasm"
grep -qF -- '--module-subset=qtbase,qtdeclarative,qtwebsockets,qtshadertools,qtsvg,qtimageformats' "$notice_in" ||
    fail "the notice does not give the module subset init-repository fetches"
# The install form: its lines say the image holds no source and lead to it,
# and none of them, nor a line both forms share, says the source is in
# /opt/qt-wasm.
install_lines=$(sed -n 's/^@IF_INSTALL@//p' "$notice_in")
for needle in "this image holds none of Qt's source" 'the repository above at that commit' 'or the archive above' \
    'the commands above build and install it from that source' 'cmake --install .'; do
    grep -qF -- "$needle" <<<"$(tr '\n' ' ' <<<"$install_lines" | tr -s ' ')" ||
        fail "the install form's lines of the notice do not say '$needle'"
done
! grep -Eiq 'source[^.]*(is|in) /opt/qt-wasm' <<<"$install_lines$(grep -v '^@IF_' "$notice_in")" ||
    fail "a line of the install form's notice says the source is in /opt/qt-wasm"
! grep -qi 'relink' "$notice_in" || fail "the notice speaks of relinking a static build"
grep -qF 'Emscripten SDK @EMSDK_VERSION@' "$notice_in" || fail "the notice does not name the Emscripten SDK"
grep -qF 'emsdk is MIT-licensed' "$notice_in" || fail "the notice does not give emsdk's licence"
grep -qF 'https://github.com/emscripten-core/emsdk' "$notice_in" || fail "the notice does not give the emsdk source"
for licence in 'University of Illinois/NCSA' 'Apache-2.0 with LLVM exceptions' 'Binaryen (Apache-2.0)' 'Node.js'; do
    grep -qF "$licence" "$notice_in" || fail "the notice does not name '$licence'"
done
grep -qF '.prl files (lib/libQt6*.prl)' "$notice_in" || fail "the notice does not say aqtinstall rewrites the .prl files"
grep -qF 'bin/qt.conf' "$notice_in" || fail "the notice does not say aqtinstall adds bin/qt.conf"

# The comment before the notice COPY is wrapped like its neighbours.
notice_comment=$(awk '/^COPY NOTICE\.in/ { printf "%s", block; exit } /^#/ { block = block $0 "\n"; next } { block = "" }' "$dockerfile")
[[ -n $notice_comment ]] || fail "no comment precedes the notice COPY"
! grep -Eq '^.{80,}$' <<<"$notice_comment" || fail "the comment before the notice COPY has a line over 79 columns"

echo "wasm test passed"
