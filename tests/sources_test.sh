#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# sources.sh against the stub engines. The package list is read by running the
# pushed images, never by building them; the source RPMs are fetched in a
# Fedora container from a list in a mounted file, then from Koji; the header of
# every source RPM is compared with the expected set, and a missing, extra,
# damaged or misnamed one fails the run by name. The archives and downloads are
# named and checked by the pins of versions.env, which sources.sh never repeats.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

US=$'\x1f'
TAB=$'\t'
sources=$DEVENV_ROOT/sources.sh
versions=$DEVENV_ROOT/versions.env
registry=registry.example:5000/team
stub=$(command -v docker)

export TMPDIR=$PWD/tmp
mkdir -p "$TMPDIR"

pin() { sed -n "s/^$1=//p" "$2"; }
fedora_tag=$(pin FEDORA_TAG "$versions")
[[ -n $fedora_tag ]] || fail "versions.env sets no FEDORA_TAG"

# run <env assignments...> <command...>: the engine and the stub's answer unset
# unless the caller sets them. Sets out, err (files) and rc.
run() {
    rc=0
    env -u DEVENV_ENGINE -u DEVENV_REGISTRY -u DEVENV_STUB_STDOUT "$@" >out 2>err || rc=$?
}
reset_log() { : >"$DEVENV_ENGINE_LOG"; }

# The records of the engine log whose argument list holds the fixed string $1.
records() { grep -F -- "$1" "$DEVENV_ENGINE_LOG" || true; }

[[ -x $sources ]] || fail "sources.sh is missing or not executable"

# Section: the pins. sources.sh repeats no SHA-256, commit or version of
# versions.env; it reads them.
! grep -qE '[0-9a-fA-F]{32,}' "$sources" || fail "sources.sh holds a long hex string"
while IFS='=' read -r key value; do
    [[ $key =~ ^[A-Z][A-Z0-9_]*_(VERSION|COMMIT|SHA256)$ ]] || continue
    ! grep -qF -- "$value" "$sources" || fail "sources.sh repeats the value of $key"
done <"$versions"

# Section: the arguments. A missing --tag, --out or DEVENV_REGISTRY, or a folder
# that holds something, fails before the engine runs.
reset_log
run DEVENV_REGISTRY=$registry "$sources" --out o --engine docker
[[ $rc -ne 0 ]] || fail "no --tag: exit 0"
run DEVENV_REGISTRY=$registry "$sources" --tag v9 --engine docker
[[ $rc -ne 0 ]] || fail "no --out: exit 0"
run "$sources" --tag v9 --out o --engine docker
[[ $rc -ne 0 ]] || fail "no DEVENV_REGISTRY: exit 0"
mkdir -p full-dir && touch full-dir/leftover
run DEVENV_REGISTRY=$registry "$sources" --tag v9 --out full-dir --engine docker
[[ $rc -ne 0 ]] || fail "a folder that is not empty: exit 0"
[[ ! -s $DEVENV_ENGINE_LOG ]] || fail "a refused run started the engine: $(<"$DEVENV_ENGINE_LOG")"

# A fake curl, first on PATH in each run that gets past its arguments, writes
# its URL to the -o file and logs the URL: no run reaches the network.
fakecurl=$PWD/fake-curl
mkdir -p "$fakecurl"
cat >"$fakecurl/curl" <<'FAKE'
#!/usr/bin/env bash
file= prev=
for arg in "$@"; do
    [[ $prev == -o ]] && file=$arg
    prev=$arg
done
url=${!#}
printf '%s\n' "$url" >>"$FAKE_CURL_LOG"
printf '%s\n' "$url" >"$file"
FAKE
chmod +x "$fakecurl/curl"
: >curl.log

# Section: the package list comes from the pushed images. The stub answers
# every call with one package and fetches nothing, so the run fails, naming the
# source RPM it lacks.
reset_log
run PATH="$fakecurl:$PATH" FAKE_CURL_LOG="$PWD/curl.log" DEVENV_REGISTRY=$registry \
    DEVENV_STUB_STDOUT="x-1-1.fc45.x86_64${TAB}x-1-1.fc45.src.rpm" \
    "$sources" --tag v9 --out collected --engine docker
[[ $rc -ne 0 ]] || fail "no source RPM fetched: exit 0"
grep -qF 'x-1-1.fc45.src.rpm' err || fail "the failure does not name the missing source RPM: $(<err)"
qa="${US}rpm${US}-qa${US}--qf${US}%{NEVRA}\\t%{SOURCERPM}\\n"
for image in base full; do
    ref=$registry/$image:v9
    records "${US}pull${US}$ref" | grep -q "^docker${US}pull${US}$ref\$" || fail "$ref is not pulled"
    [[ $(records "${US}$ref$qa") == "docker${US}run${US}"*"${US}$ref$qa" ]] ||
        fail "rpm -qa is not run in $ref: $(<"$DEVENV_ENGINE_LOG")"
done
[[ $(records "$qa" | wc -l) -eq 2 ]] || fail "rpm -qa runs in other images: $(records "$qa")"
! grep -q "^docker${US}build${US}" "$DEVENV_ENGINE_LOG" || fail "an image is built"
while IFS= read -r line; do
    [[ $line == *"${US}$registry/base:v9${US}"* || $line == *"${US}$registry/full:v9${US}"* ||
        $line == *"${US}fedora:$fedora_tag${US}"* ]] || fail "a run of another image: $line"
done < <(grep "^docker${US}run${US}" "$DEVENV_ENGINE_LOG")
dnf=$(records "dnf download --source")
[[ $dnf == "docker${US}run${US}"*"${US}fedora:$fedora_tag${US}"* ]] ||
    fail "dnf download --source does not run in fedora:$fedora_tag: $dnf"
[[ $dnf != *x-1-1.fc45.x86_64* ]] || fail "the packages reach dnf on the command line: $dnf"

# An image that lists no package fails the run, naming it.
reset_log
run PATH="$fakecurl:$PATH" FAKE_CURL_LOG="$PWD/curl.log" DEVENV_REGISTRY=$registry \
    "$sources" --tag v9 --out nothing --engine docker
[[ $rc -ne 0 ]] || fail "no package listed: exit 0"
grep -qF "$registry/base:v9" err || fail "the failure does not name the image: $(<err)"

# Section: the fake container. A docker on PATH before the stub records each
# call through it and then does what the container would: it answers rpm -qa
# for each image, keeps the package list dnf is given in the mounted /work,
# makes the files dnf and Koji fetch in the folder mounted at /rpms, and reads
# each file's content as its header for the check. A file whose content is BAD
# fails its digests. Any other run is an archive, and answers with one line.
fake=$PWD/fake
mkdir -p "$fake"
cat >"$fake/docker" <<'FAKE'
#!/usr/bin/env bash
DEVENV_STUB_STDOUT= "$FAKE_STUB" "$@" || exit
rpms= work= prev=
for arg in "$@"; do
    if [[ $prev == -v ]]; then
        case $arg in
        *:/rpms:*) rpms=${arg%%:/rpms:*} ;;
        *:/work:*) work=${arg%%:/work:*} ;;
        esac
    fi
    prev=$arg
done
make() { # make <name[=header]>
    printf '%s\n' "${1#*=}" >"$rpms/${1%%=*}"
}
all=" $* "
case $all in
*"/base:"*" rpm -qa "*) printf '%b' "$FAKE_QA_BASE" ;;
*"/full:"*" rpm -qa "*) printf '%b' "$FAKE_QA_FULL" ;;
*"dnf download --source"*)
    cp "$work/binaries" "$FAKE_BINARIES"
    for spec in ${FAKE_DNF:-}; do make "$spec"; done
    ;;
*kojipkgs.fedoraproject.org*)
    while read -r name version release file; do
        [[ " ${FAKE_KOJI_FAILS:-} " == *" $file "* ]] || make "$file=$file"
    done <"$work/koji"
    ;;
*"rpm -K"*)
    for path in "$rpms"/*; do
        content=$(<"$path")
        if [[ $content == BAD ]]; then
            printf '%s\tdigests\t\n' "${path##*/}"
        else
            printf '%s\tok\t%s\n' "${path##*/}" "$content"
        fi
    done
    ;;
*)
    # A script on standard input, with -i only.
    [[ $all != *" -i "* ]] || cat >/dev/null
    printf 'archive\n'
    ;;
esac
FAKE
chmod +x "$fake/docker"

# fake_run <out> <env assignments...>: runs $root/sources.sh at the tag v9
# through the fake container and curl. Sets out, err (files) and rc.
root=$DEVENV_ROOT
fake_run() {
    local dir=$1
    shift
    rc=0
    env -u DEVENV_ENGINE -u DEVENV_STUB_STDOUT -u FAKE_DNF -u FAKE_KOJI_FAILS \
        PATH="$fake:$fakecurl:$PATH" FAKE_STUB="$stub" FAKE_CURL_LOG="$PWD/curl.log" FAKE_BINARIES="$PWD/binaries" \
        DEVENV_REGISTRY=$registry \
        "$@" "$root/sources.sh" --tag v9 --out "$dir" --engine docker >out 2>err || rc=$?
}
x="x-1-1.fc45.src.rpm"
y="y-2-1.fc45.src.rpm"
qa_x="x-1-1.fc45.x86_64\\t$x\\n"

# Section: every source RPM's header must match the expected set. A wrong build,
# an extra one, a damaged one and a misnamed one each fail the run, naming the
# file.
reset_log
fake_run wrong FAKE_QA_BASE="$qa_x" FAKE_QA_FULL="$qa_x" FAKE_DNF="$x=x-1-2.fc45.src.rpm"
[[ $rc -ne 0 ]] || fail "a wrong build: exit 0"
grep -qF "$x" err || fail "a wrong build: the file is not named: $(<err)"
grep -qF x-1-2.fc45.src.rpm err || fail "a wrong build: the build found is not named: $(<err)"
[[ -z $(records kojipkgs) ]] || fail "Koji is asked for a file dnf fetched"
fake_run extra FAKE_QA_BASE="$qa_x" FAKE_QA_FULL="$qa_x" FAKE_DNF="$x $y"
[[ $rc -ne 0 ]] || fail "an extra source RPM: exit 0"
grep -qF "$y" err || fail "an extra source RPM: not named: $(<err)"
fake_run damaged FAKE_QA_BASE="$qa_x" FAKE_QA_FULL="$qa_x" FAKE_DNF="$x=BAD"
[[ $rc -ne 0 ]] || fail "a damaged source RPM: exit 0"
grep -F "$x" err | grep -qF digests || fail "a damaged source RPM: not named with its digests: $(<err)"
fake_run misnamed FAKE_QA_BASE="$qa_x" FAKE_QA_FULL="$qa_x" FAKE_DNF="other.src.rpm=$x" FAKE_KOJI_FAILS="$x"
[[ $rc -ne 0 ]] || fail "a misnamed source RPM: exit 0"
grep -qF other.src.rpm err || fail "a misnamed source RPM: not named: $(<err)"
# One that neither dnf nor Koji fetches is named.
reset_log
fake_run lost FAKE_QA_BASE="$qa_x" FAKE_QA_FULL="${qa_x}y-2-1.fc45.noarch\\t$y\\n" FAKE_DNF="$x" FAKE_KOJI_FAILS="$y"
[[ $rc -ne 0 ]] || fail "a source RPM fetched nowhere: exit 0"
grep -qF "$y" err || fail "a source RPM fetched nowhere: not named: $(<err)"
[[ $(records kojipkgs) == *"${US}fedora:$fedora_tag${US}"* ]] || fail "Koji is not asked in fedora:$fedora_tag"
# A package with no source RPM, other than a key, fails the run.
fake_run nosource FAKE_QA_BASE="${qa_x}z-1-1.fc45.x86_64\\t(none)\\n" FAKE_QA_FULL="$qa_x" FAKE_DNF="$x"
[[ $rc -ne 0 ]] || fail "a package with no source RPM: exit 0"
grep -qF z-1-1.fc45.x86_64 err || fail "a package with no source RPM: not named: $(<err)"
[[ ! -s curl.log ]] || fail "a failed run downloads: $(<curl.log)"

# Section: a whole run, on a copy of the repository whose versions.env pins other
# versions, commits and checksums: the files are named by those pins, and the
# downloads come from the URLs they make and are checked against their SHA-256s.
root=$PWD/root
mkdir -p "$root"
cp "$DEVENV_ROOT/sources.sh" "$DEVENV_ROOT/engine.sh" "$root/"
qt_commit=1111111111111111111111111111111111111111
emsdk_commit=2222222222222222222222222222222222222222
simdjson_url=https://github.com/simdjson/simdjson/archive/refs/tags/v9.8.7.tar.gz
fmt_url=https://github.com/fmtlib/fmt/releases/download/7.6.5/fmt-7.6.5.zip
sha() { printf '%s\n' "$1" | sha256sum | cut -d ' ' -f 1; }
sed -e "s/^FEDORA_TAG=.*/FEDORA_TAG=99/" -e "s/^QT_COMMIT=.*/QT_COMMIT=$qt_commit/" \
    -e "s/^QT_VERSION=.*/QT_VERSION=8.7.6/" -e "s/^EMSDK_VERSION=.*/EMSDK_VERSION=1.2.3/" -e "s/^EMSDK_COMMIT=.*/EMSDK_COMMIT=$emsdk_commit/" \
    -e "s/^SIMDJSON_VERSION=.*/SIMDJSON_VERSION=9.8.7/" -e "s/^SIMDJSON_SHA256=.*/SIMDJSON_SHA256=$(sha "$simdjson_url")/" \
    -e "s/^FMT_VERSION=.*/FMT_VERSION=7.6.5/" -e "s/^FMT_SHA256=.*/FMT_SHA256=$(sha "$fmt_url")/" \
    "$versions" >"$root/versions.env"
reset_log
qa_base="${qa_x}gpg-pubkey-0123abcd-01234567\\t(none)\\n"
qa_full="${qa_x}y-2-1.fc45.noarch\\t$y\\ny-libs-2-1.fc45.x86_64\\t$y\\n"
fake_run whole FAKE_QA_BASE="$qa_base" FAKE_QA_FULL="$qa_full" FAKE_DNF="$x"
[[ $rc -eq 0 ]] || fail "a whole run: exit $rc: $(<err)"
expected="SOURCES.tsv
emscripten-1.2.3.tar
emsdk-$emsdk_commit.tar
fmt-7.6.5.zip
qt5-$qt_commit.tar
rpms/$x
rpms/$y
simdjson-9.8.7.tar.gz"
got=$(cd whole && find . -type f | sed 's|^\./||' | LC_ALL=C sort)
[[ $got == "$expected" ]] || fail "a whole run: the folder holds
$got"
[[ $(<curl.log) == "$simdjson_url"$'\n'"$fmt_url" ]] || fail "a whole run: the downloads: $(<curl.log)"
[[ $(records "dnf download --source") == *"${US}fedora:99${US}"*"</work/binaries"* ]] ||
    fail "dnf does not run in the pinned Fedora on the mounted list"
[[ $(<binaries) == $'x-1-1.fc45.x86_64\ny-2-1.fc45.noarch\ny-libs-2-1.fc45.x86_64' ]] ||
    fail "dnf is not given each binary package of both images once: $(<binaries)"
[[ $(records kojipkgs) == *"${US}fedora:99${US}"* ]] || fail "Koji is not asked for $y"
[[ $(records "/full:v9${US}" | grep -vc "rpm${US}-qa") -eq 3 ]] || fail "the three archives are not read from the full image"
# SOURCES.tsv: one line per other file, its SHA-256 the file's own, what it is
# the source of, and where it came from.
[[ $(wc -l <whole/SOURCES.tsv) -eq 7 ]] || fail "SOURCES.tsv: not one line per file: $(<whole/SOURCES.tsv)"
while IFS=$TAB read -r name sum what from rest; do
    [[ -z $rest && -n $what && -n $from ]] || fail "SOURCES.tsv: not four fields: $name"
    [[ $sum == "$(sha256sum <"whole/$name" | cut -d ' ' -f 1)" ]] || fail "SOURCES.tsv: the SHA-256 of $name"
done <whole/SOURCES.tsv
line=$(grep "^rpms/$y$TAB" whole/SOURCES.tsv) || fail "SOURCES.tsv names no $y"
[[ $line == *y-2-1.fc45.noarch* && $line == *y-libs-2-1.fc45.x86_64* ]] || fail "SOURCES.tsv: $y is not the source of both packages: $line"
[[ $line == *"${TAB}https://kojipkgs.fedoraproject.org/packages/y/2/1.fc45/src/$y" ]] || fail "SOURCES.tsv: $y is not from Koji: $line"
line=$(grep "^rpms/$x$TAB" whole/SOURCES.tsv) || fail "SOURCES.tsv names no $x"
[[ $line == *"dnf download --source"* ]] || fail "SOURCES.tsv: $x is not from dnf: $line"
[[ $(grep -o x-1-1.fc45.x86_64 <<<"$line" | wc -l) -eq 1 ]] || fail "SOURCES.tsv: a package of both images is named twice: $line"
# The Qt archive is the source of both Qt trees of the full image.
line=$(grep "^qt5-$qt_commit.tar$TAB" whole/SOURCES.tsv) || fail "SOURCES.tsv names no Qt archive"
[[ $line == *"Qt 8.7.6"*/opt/Qt/8.7.6/gcc_64*/opt/qt-wasm* ]] || fail "SOURCES.tsv: the Qt archive is not the source of both Qt trees: $line"
grep -q "^simdjson-9.8.7.tar.gz$TAB.*$TAB$simdjson_url\$" whole/SOURCES.tsv || fail "SOURCES.tsv: simdjson's URL"
grep -q "^fmt-7.6.5.zip$TAB.*$TAB$fmt_url\$" whole/SOURCES.tsv || fail "SOURCES.tsv: fmt's URL"

# A download that does not match its pinned SHA-256 fails the run, naming it.
sed -i "s/^SIMDJSON_SHA256=.*/SIMDJSON_SHA256=$(sha other)/" "$root/versions.env"
fake_run mismatch FAKE_QA_BASE="$qa_x" FAKE_QA_FULL="$qa_x" FAKE_DNF="$x"
[[ $rc -ne 0 ]] || fail "a download that does not match its SHA-256: exit 0"
grep -qF simdjson-9.8.7.tar.gz err || fail "the checksum failure does not name the file: $(<err)"

# The script that archives the Qt source in the full image, run against a stub
# git in a scratch /opt/qt-wasm. A submodule off the commit the superproject
# records fails it, even when git, writing a long status, would be cut off by
# a reader that stops at the first match; a clean status passes, and a failing
# status fails.
qt_script=$PWD/qt-script.sh
sed -n "/<<'SCRIPT' ||\$/,/^SCRIPT\$/p" "$sources" | sed -e '1d' -e '$d' -e "s|/opt/qt-wasm|$PWD/qt-wasm|g" >"$qt_script"
grep -qF 'git submodule status --recursive' "$qt_script" || fail "no script of sources.sh checks the Qt submodules"
mkdir -p qt-wasm fake-git
cat >fake-git/git <<'FAKE'
#!/usr/bin/env bash
case "$*" in
"rev-parse HEAD") echo "$FAKE_HEAD" ;;
"submodule status --recursive")
    [[ -z ${FAKE_STATUS_FAIL:-} ]] || exit 1
    printf '%s0123 qtbase (v8.7.6)\n' "${FAKE_FIRST:- }"
    sleep 0.2
    for ((i = 0; i < 20000; i++)); do printf ' 4567 qtmodule%s (v8.7.6)\n' "$i"; done
    ;;
"archive "*) printf 'the qt5 archive' ;;
esac
FAKE
chmod +x fake-git/git
qt_run() { # qt_run <env...>; sets rc, out and err (files)
    rc=0
    env PATH="$PWD/fake-git:$PATH" FAKE_HEAD=abc "$@" bash "$qt_script" abc </dev/null >out 2>err || rc=$?
}
for first in + U; do
    qt_run FAKE_FIRST="$first"
    [[ $rc -ne 0 ]] || fail "the Qt archive passes with a submodule whose status starts with '$first'"
    grep -qF 'is not at the commit the superproject records' err || fail "the failure does not name the submodule check: $(<err)"
done
qt_run
[[ $rc -eq 0 && $(<out) == 'the qt5 archive' ]] || fail "the Qt archive fails with clean submodules: exit $rc: $(<err)"
qt_run FAKE_STATUS_FAIL=1
[[ $rc -ne 0 ]] || fail "the Qt archive passes although git submodule status fails"

echo "sources test passed"
