#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# Collects the source that the licences of what the published base and full
# images of one tag ship require: every Fedora source RPM, Qt, Emscripten with
# emsdk, simdjson and fmt. It goes into one folder, which the publish workflow
# pushes beside the images as the artifact source:<tag>, one layer per file.
# What emsdk installs prebuilt beside Emscripten (LLVM, Binaryen, Node.js) and
# the ICU that aqtinstall installs with the desktop Qt are under permissive
# licences, and their source is not collected.
#
# The GPL-2.0 (section 3) and the LGPL-2.1 (section 4) count equivalent access
# to the source, offered from the same place as the binary, as distributing it.
# Fedora's own offer of its source RPMs is not one a commercial distributor may
# pass on, and the GPL-3.0 keeps the source's availability on the distributor. So the artifact
# carries the source RPM of every Fedora package in the images, not only those
# under a copyleft licence: the registry stores a file that is unchanged between
# releases once, so the others cost little.
#
# The package list is read from the pushed images themselves, so a Fedora
# update published after they were built changes nothing: dnf fetches the
# source RPM of each exact binary version from the Fedora repositories, and
# Koji, which keeps every build, any the repositories no longer hold. The
# header of every source RPM is then compared with the expected set, which it
# must match exactly.

# What engine.sh expects of the script that sources it, as build.sh does it:
# tracing and allexport off, and no token in the environment. sources.sh pushes
# nothing, so it reads no token.
{ set +o xtrace +o allexport +o verbose; } 2>/dev/null
unset BASH_XTRACEFD
unset -v token authdir
unset DEVENV_REGISTRY_TOKEN

set -euo pipefail

usage() {
    cat <<'USAGE'
usage: sources.sh --tag TAG --out DIR [--engine docker|podman]

  --tag     the tag of the published images whose source is collected.
  --out     the folder to collect it in; it is made, or must be empty.
  --engine  the container engine. Without it: $DEVENV_ENGINE, else podman if it
            is on PATH, else docker.

The images are <registry>/base:TAG and <registry>/full:TAG, the registry being
DEVENV_REGISTRY, which must be set; the engine pulls them with its own login.
The pins are the lines of versions.env. DIR then holds:

  rpms/*.src.rpm                  the source RPM of every Fedora package of
                                  both images
  qt5-<QT_COMMIT>.tar             Qt: the qt5 superproject in /opt/qt-wasm and
                                  each initialised submodule, the source of the
                                  desktop Qt and of Qt for WebAssembly
  emscripten-<EMSDK_VERSION>.tar  /opt/emsdk/upstream/emscripten, without its
                                  cache
  emsdk-<EMSDK_COMMIT>.tar        the emsdk repository in /opt/emsdk
  simdjson-<SIMDJSON_VERSION>.tar.gz, fmt-<FMT_VERSION>.zip
                                  the release archives, checked against
                                  their SHA-256s
  SOURCES.tsv                     one line per other file: its name, its
                                  SHA-256, what it is the source of, and where
                                  it came from
USAGE
}

die() {
    echo "sources.sh: $*" >&2
    exit 1
}

refuse() {
    echo "sources.sh: $*" >&2
    usage >&2
    exit 2
}

# The folder of the script itself, symlinks resolved: engine.sh and
# versions.env are the files beside the script.
self=${BASH_SOURCE[0]}
if [[ -L $self ]]; then
    self=$(readlink -f -- "$self") || die "cannot resolve the link $0"
fi
[[ $self == */* ]] || self=./$self
here=$(CDPATH= cd -P -- "${self%/*}" && pwd -P) || die "cannot find the folder of $0"
[[ -f $here/engine.sh ]] || die "engine.sh is not beside the script: $here"
# shellcheck source=engine.sh
source "$here/engine.sh"
versions=$here/versions.env

tag=
out=
engine=
while (($# > 0)); do
    case $1 in
    --tag | --out | --engine)
        (($# >= 2)) || refuse "$1 needs a value"
        [[ -n $2 ]] || refuse "$1 needs a non-empty value"
        case $1 in
        --tag) tag=$2 ;;
        --out) out=$2 ;;
        --engine) engine=$2 ;;
        esac
        shift 2
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *) refuse "unknown argument: $1" ;;
    esac
done
[[ -n $tag ]] || refuse "no --tag"
[[ -n $out ]] || refuse "no --out"
[[ $tag =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]] || refuse "invalid tag: $tag"

# The pins, each line of versions.env as KEY=VALUE.
declare -A pins=()
while IFS= read -r line || [[ -n $line ]]; do
    [[ -z $line || $line == '#'* ]] && continue
    [[ $line =~ ^([A-Z][A-Z0-9_]*)=(.+)$ ]] || die "versions.env: not KEY=VALUE: $line"
    pins[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
done <"$versions" || die "cannot read $versions"
# pin <key> <shape>: prints the pin, which must have the shape.
pin() {
    local value=${pins[$1]:-}
    [[ $value =~ ^($2)$ ]] || die "versions.env: $1 is not of the shape $2: '$value'"
    printf '%s' "$value"
}
version='[0-9]+(\.[0-9]+)*'
fedora_tag=$(pin FEDORA_TAG '[0-9a-z]+')
qt_version=$(pin QT_VERSION "$version")
qt_commit=$(pin QT_COMMIT '[0-9a-f]{40}')
emsdk_version=$(pin EMSDK_VERSION "$version")
emsdk_commit=$(pin EMSDK_COMMIT '[0-9a-f]{40}')
simdjson_version=$(pin SIMDJSON_VERSION "$version")
simdjson_sha256=$(pin SIMDJSON_SHA256 '[0-9a-f]{64}')
fmt_version=$(pin FMT_VERSION "$version")
fmt_sha256=$(pin FMT_SHA256 '[0-9a-f]{64}')

engine_choose
engine_registry
[[ -n $registry ]] || refuse "DEVENV_REGISTRY names no registry: the images are read as they were pushed"
base=$registry/base:$tag
full=$registry/full:$tag
fedora=fedora:$fedora_tag

if [[ -e $out || -L $out ]]; then
    [[ -d $out && -z $(ls -A -- "$out") ]] || die "--out is not an empty folder: $out"
fi
mkdir -p -- "$out/rpms" || die "cannot make $out/rpms"
out=$(CDPATH= cd -P -- "$out" && pwd -P) || die "cannot find the folder $out"
rpms=$out/rpms

# The lists handed to the Fedora container, in a folder of this run that it
# mounts read-only.
work=$(mktemp -d "${TMPDIR:-/tmp}/devenv-sources.XXXXXX") || die "cannot make a work folder"
trap 'rm -rf -- "$work"' EXIT

# The packages of both images, read by running the pushed images: binaries_of
# maps each source RPM to its binary packages; the binary NEVRAs go to dnf.
declare -A binaries_of=() seen=()
for image in "$base" "$full"; do
    "$engine" pull "$image" || die "$engine pull of $image failed"
    list=$("$engine" run --rm --network none "$image" rpm -qa --qf '%{NEVRA}\t%{SOURCERPM}\n') ||
        die "cannot list the packages of $image"
    [[ -n $list ]] || die "$image lists no packages"
    while IFS=$'\t' read -r nevra srpm; do
        if [[ $srpm == '(none)' ]]; then
            # The keys rpm imported are listed as packages, with no source.
            [[ $nevra == gpg-pubkey-* ]] || die "$image: the package $nevra has no source RPM"
            continue
        fi
        [[ $nevra =~ ^[^-[:space:]][^[:space:]]*$ && $srpm =~ ^[^-/[:space:]][^/[:space:]]*-[^-/[:space:]]+-[^-/[:space:]]+\.src\.rpm$ ]] ||
            die "$image: not a package and its source RPM: '$nevra' '$srpm'"
        [[ -z ${seen[$nevra]:-} ]] || continue
        seen[$nevra]=1
        binaries_of[$srpm]+=" $nevra"
    done <<<"$list"
done
printf '%s\n' "${!seen[@]}" | LC_ALL=C sort >"$work/binaries" || die "cannot write the package list"

# dnf fetches the source RPM of each binary version that the repositories
# hold, and skips the others.
# shellcheck disable=SC2016 # expanded by the container's shell
"$engine" run --rm -v "$rpms:/rpms:z" -v "$work:/work:ro,z" "$fedora" bash -c \
    'mapfile -t nevras </work/binaries && exec dnf download --source --skip-unavailable --destdir /rpms "${nevras[@]}"' ||
    die "dnf download in $fedora failed"

# Koji is asked for each source RPM dnf did not fetch.
declare -A from_koji=()
koji=https://kojipkgs.fedoraproject.org/packages
for srpm in "${!binaries_of[@]}"; do
    [[ -f $rpms/$srpm ]] && continue
    nvr=${srpm%.src.rpm}
    release=${nvr##*-}
    nv=${nvr%-*}
    from_koji[$srpm]=$koji/${nv%-*}/${nv##*-}/$release/src/$srpm
    printf '%s %s %s %s\n' "${nv%-*}" "${nv##*-}" "$release" "$srpm" >>"$work/koji"
done
if ((${#from_koji[@]} > 0)); then
    # shellcheck disable=SC2016 # expanded by the container's shell
    "$engine" run --rm -v "$rpms:/rpms:z" -v "$work:/work:ro,z" "$fedora" bash -c \
        'while read -r name version release file; do curl -fsSL --retry 3 -o "/rpms/$file" "'"$koji"'/$name/$version/$release/src/$file" </dev/null || { rm -f -- "/rpms/$file"; echo "cannot fetch $file from Koji" >&2; }; done </work/koji' ||
        die "the Koji download in $fedora failed"
fi

# Every file in rpms must be a source RPM whose digests match, whose header
# names the file, and whose name is in the expected set; every name of the set
# must be there. Fedora's own rpm reads them, in the Fedora container.
problems=()
declare -A found=() checked=()
shopt -s nullglob dotglob
files=("$rpms"/*)
shopt -u nullglob dotglob
if ((${#files[@]} > 0)); then
    # shellcheck disable=SC2016 # expanded by the container's shell
    report=$("$engine" run --rm --network none -v "$rpms:/rpms:ro,z" "$fedora" bash -c \
        'shopt -s nullglob dotglob && cd /rpms && for f in *; do if rpm -K --nosignature --quiet -- "$f" >/dev/null 2>&1; then printf "%s\tok\t%s\n" "$f" "$(rpm -qp --nosignature --qf "%{NAME}-%{VERSION}-%{RELEASE}.src.rpm" -- "$f" 2>/dev/null)"; else printf "%s\tdigests\t\n" "$f"; fi; done') ||
        die "the check of the source RPMs in $fedora failed"
    while IFS=$'\t' read -r file state header; do
        [[ -n $file ]] || continue
        checked[$file]=1
        if [[ $state != ok ]]; then
            problems+=("rpms/$file: its digests do not match")
        elif [[ -z $header ]]; then
            problems+=("rpms/$file: rpm cannot read its header")
        else
            [[ $header == "$file" ]] || problems+=("rpms/$file: its header names $header")
            [[ -z ${found[$header]:-} ]] || problems+=("rpms/$file: $header is also rpms/${found[$header]}")
            found[$header]=$file
        fi
    done <<<"$report"
fi
for path in "${files[@]}"; do
    file=${path##*/}
    [[ -f $path && ! -L $path ]] || problems+=("rpms/$file: not a file")
    [[ -n ${checked[$file]:-} ]] || problems+=("rpms/$file: not checked")
done
for srpm in "${!binaries_of[@]}"; do
    [[ -n ${found[$srpm]:-} ]] || problems+=("missing: $srpm, the source of${binaries_of[$srpm]}")
done
for header in "${!found[@]}"; do
    [[ -n ${binaries_of[$header]:-} ]] || problems+=("extra: $header, the source of no package of the images")
done
if ((${#problems[@]} > 0)); then
    printf '%s\n' "${problems[@]}" | LC_ALL=C sort | sed 's/^/sources.sh: /' >&2
    die "the source RPMs do not match the packages of $base and $full"
fi

# Qt for WebAssembly is built in /opt/qt-wasm, in the qt5 clone: the
# superproject at the pinned commit and each initialised submodule at the
# commit the superproject records. git archive takes their committed source
# and none of the build output beside it. /opt/qt-wasm belongs to root, so the
# image's user reads it as a safe directory. The submodule status is written to
# a file before it is searched: grep stopping at its first match would cut git
# off, and the failed pipe would read as a clean status.
qt_tar=qt5-$qt_commit.tar
"$engine" run --rm -i --network none "$full" bash -s -- "$qt_commit" >"$out/$qt_tar" <<'SCRIPT' ||
set -euo pipefail
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*' GIT_OPTIONAL_LOCKS=0
cd /opt/qt-wasm
[[ $(git rev-parse HEAD) == "$1" ]] || { echo "/opt/qt-wasm is not at $1" >&2; exit 1; }
tmp=$(mktemp -d)
git submodule status --recursive >"$tmp/status"
if grep -q '^[+U]' "$tmp/status"; then
    echo "a submodule of /opt/qt-wasm is not at the commit the superproject records" >&2
    exit 1
fi
git archive --format=tar --prefix=qt5/ HEAD >"$tmp/qt5.tar"
git submodule --quiet foreach --recursive 'printf "%s\n" "$displaypath"' >"$tmp/paths"
while IFS= read -r path; do
    git -C "$path" archive --format=tar --prefix="qt5/$path/" HEAD >"$tmp/module.tar"
    tar --concatenate --file="$tmp/qt5.tar" "$tmp/module.tar"
done <"$tmp/paths"
cat "$tmp/qt5.tar"
SCRIPT
    die "cannot archive the Qt source of $full"

emscripten_tar=emscripten-$emsdk_version.tar
"$engine" run --rm --network none "$full" tar --create --file=- --directory=/opt/emsdk/upstream \
    --sort=name --anchored --exclude=emscripten/cache emscripten >"$out/$emscripten_tar" ||
    die "cannot archive the Emscripten of $full"

emsdk_tar=emsdk-$emsdk_commit.tar
# shellcheck disable=SC2016 # expanded by the container's shell
"$engine" run --rm --network none "$full" bash -c \
    '[[ $(git -C /opt/emsdk rev-parse HEAD) == "$1" ]] && exec git -C /opt/emsdk archive --format=tar --prefix=emsdk/ HEAD' \
    sh "$emsdk_commit" >"$out/$emsdk_tar" ||
    die "cannot archive the emsdk of $full at $emsdk_commit"

for file in "$qt_tar" "$emscripten_tar" "$emsdk_tar"; do
    [[ -s $out/$file ]] || die "$file is empty"
done

# The release archives the Dockerfile builds from, at the URLs it fetches them
# from, checked against the same SHA-256s.
simdjson_url=https://github.com/simdjson/simdjson/archive/refs/tags/v$simdjson_version.tar.gz
fmt_url=https://github.com/fmtlib/fmt/releases/download/$fmt_version/fmt-$fmt_version.zip
fetch() { # fetch <file> <url> <sha256>
    curl -fsSL --retry 3 -o "$out/$1" "$2" || die "cannot download $1 from $2"
    [[ $(sha256sum <"$out/$1") == "$3  -" ]] ||
        die "$1 does not match its SHA-256 in versions.env, $3"
}
simdjson_tar=simdjson-$simdjson_version.tar.gz
fmt_zip=fmt-$fmt_version.zip
fetch "$simdjson_tar" "$simdjson_url" "$simdjson_sha256"
fetch "$fmt_zip" "$fmt_url" "$fmt_sha256"

# SOURCES.tsv: name, SHA-256, what the file is the source of, where it came
# from.
declare -A what=() whence=()
for srpm in "${!binaries_of[@]}"; do
    what[rpms/$srpm]="the Fedora packages${binaries_of[$srpm]}"
    whence[rpms/$srpm]=${from_koji[$srpm]:-the Fedora $fedora_tag repositories, by dnf download --source}
done
what[$qt_tar]="Qt $qt_version: the desktop Qt, /opt/Qt/$qt_version/gcc_64, and Qt for WebAssembly, /opt/qt-wasm, in $full"
whence[$qt_tar]="git archive in /opt/qt-wasm of $full: https://code.qt.io/qt/qt5.git at $qt_commit with each initialised submodule"
what[$emscripten_tar]="Emscripten, /opt/emsdk/upstream/emscripten in $full"
whence[$emscripten_tar]="/opt/emsdk/upstream/emscripten of $full, without cache/"
what[$emsdk_tar]="the Emscripten SDK, /opt/emsdk in $full"
whence[$emsdk_tar]="git archive in /opt/emsdk of $full: https://github.com/emscripten-core/emsdk.git at $emsdk_commit"
what[$simdjson_tar]="simdjson, the shared library in /usr/local of $base and $full"
whence[$simdjson_tar]=$simdjson_url
what[$fmt_zip]="fmt for WebAssembly, /opt/fmt-wasm in $full"
whence[$fmt_zip]=$fmt_url
mapfile -t names < <(printf '%s\n' "${!what[@]}" | LC_ALL=C sort)
mapfile -t sums < <(cd "$out" && sha256sum -- "${names[@]}" | cut -d ' ' -f 1)
((${#sums[@]} == ${#names[@]})) || die "cannot compute the SHA-256s of $out"
for i in "${!names[@]}"; do
    printf '%s\t%s\t%s\t%s\n' "${names[i]}" "${sums[i]}" "${what[${names[i]}]}" "${whence[${names[i]}]}"
done >"$out/SOURCES.tsv" || die "cannot write $out/SOURCES.tsv"
