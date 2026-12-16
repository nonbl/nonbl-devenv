# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The development images. build.sh builds one stage as an image, with
# every line of versions.env as a build argument. The build context is
# the repository root.

ARG FEDORA_TAG

# QT_WASM_FORM: what the stage qt-wasm leaves in /opt/qt-wasm. build-tree, the
# default, builds Qt for WebAssembly in /opt/qt-wasm and keeps the build tree,
# the sources included, as the installation. install builds it in
# /opt/qt-wasm-build, installs it into /opt/qt-wasm and deletes the build
# folder, so /opt/qt-wasm holds the installation alone; build.sh full
# --qt-wasm-install passes it. The stages that use it declare it without a
# value and take this default.
ARG QT_WASM_FORM=build-tree

# base-tools: the compilers, build tools and libraries the nonbl repos build
# and test with, and the non-root user. It carries no agent command-line tool;
# the container's user installs those into the home's tools folder. Every image
# is built on it; the stage base adds the description of its environment.
FROM fedora:${FEDORA_TAG} AS base-tools

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# The label that links an image to this repository.
LABEL org.opencontainers.image.source="https://github.com/nonbl/nonbl-devenv"

# GCC and Clang with lld and the sanitizer runtimes: libasan, libubsan and
# libtsan for GCC, compiler-rt for Clang. llvm provides llvm-ar and
# llvm-ranlib, which a Clang build archives with.
RUN dnf install -y \
        gcc \
        gcc-c++ \
        clang \
        lld \
        llvm \
        compiler-rt \
        libasan \
        libubsan \
        libtsan \
        clang-tools-extra \
        gdb \
    && dnf clean all

# Build tools and the libraries the tree links: OpenSSL, libsodium, libcurl,
# ICU, the PostgreSQL client library, zlib, brotli, jemalloc, fmt, spdlog, and
# GoogleTest with GoogleMock for the unit tests; tcl for the SQLCipher
# configure step; bsdtar for the archive handling of the build.
RUN dnf install -y \
        make \
        cmake \
        ninja-build \
        pkgconf-pkg-config \
        ccache \
        glibc-devel \
        openssl-devel \
        libsodium-devel \
        libcurl-devel \
        libicu-devel \
        libpq-devel \
        zlib-ng-compat-devel \
        brotli-devel \
        jemalloc-devel \
        fmt-devel \
        spdlog-devel \
        gtest-devel \
        gmock-devel \
        tcl \
        bsdtar \
    && dnf clean all

# Source control, REUSE, coverage, the MQTT broker the SDK's interoperability
# tests run against, Node.js, the Python the lint tools run on (PyYAML for the
# workflow lint), and uv, Fedora's package, which carries its own licence notices.
RUN dnf install -y \
        git \
        openssh-clients \
        file \
        reuse \
        gcovr \
        mosquitto \
        nodejs \
        nodejs-npm \
        python3 \
        python3-pyyaml \
        uv \
    && dnf clean all

# Everyday tools.
RUN dnf install -y \
        sudo \
        jq \
        curl \
        tar \
        gzip \
        xz \
        diffutils \
        findutils \
        patch \
        which \
        procps-ng \
        less \
        hostname \
    && dnf clean all

# simdjson, built from its release as a shared library in /usr/local. Fedora's
# simdjson-devel is not installed: its package config exports
# SIMDJSON_DEVELOPMENT_CHECKS to every program that links it, and this build
# leaves the checks off. The archive is checked against its SHA-256 before it is
# unpacked, and the two licence files go where /usr/local/share/licenses keeps
# them. /usr/local/lib64 is listed for the loader, which does not search it by
# default.
ARG SIMDJSON_VERSION
ARG SIMDJSON_SHA256
RUN curl -fsSL -o /tmp/simdjson.tar.gz \
        "https://github.com/simdjson/simdjson/archive/refs/tags/v${SIMDJSON_VERSION}.tar.gz" \
    && echo "${SIMDJSON_SHA256}  /tmp/simdjson.tar.gz" | sha256sum -c - \
    && mkdir /tmp/simdjson-src \
    && bsdtar -xf /tmp/simdjson.tar.gz -C /tmp/simdjson-src --strip-components=1 \
    && cmake -S /tmp/simdjson-src -B /tmp/simdjson-build -G Ninja \
        -DBUILD_SHARED_LIBS=ON \
        -DSIMDJSON_DEVELOPMENT_CHECKS=OFF \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/usr/local \
    && cmake --build /tmp/simdjson-build \
    && cmake --install /tmp/simdjson-build \
    && install -D -m 0644 -t /usr/local/share/licenses/simdjson \
        /tmp/simdjson-src/LICENSE /tmp/simdjson-src/LICENSE-MIT \
    && printf '/usr/local/lib64\n' >/etc/ld.so.conf.d/usr-local-lib64.conf \
    && ldconfig \
    && rm -rf /tmp/simdjson.tar.gz /tmp/simdjson-src /tmp/simdjson-build

# The non-root user, with passwordless sudo.
RUN groupadd --gid 1000 dev \
    && useradd --uid 1000 --gid 1000 --create-home --shell /bin/bash dev \
    && printf 'dev ALL=(ALL) NOPASSWD:ALL\n' > /etc/sudoers.d/dev \
    && chmod 0440 /etc/sudoers.d/dev \
    && mkdir /workspace \
    && chown dev:dev /workspace

# Every path under the home that a dev container mounts a folder onto exists, owned by dev: a
# mount whose parent is missing would create the parent as root.
USER dev
RUN mkdir -p \
        /home/dev/.cache/ccache \
        /home/dev/.claude \
        /home/dev/.config \
        /home/dev/.vscode-server \
        /home/dev/.local \
        /home/dev/.shared/login

ENV PATH=/home/dev/.local/bin:${PATH}
WORKDIR /workspace

# The remaining lines of versions.env are used by the stages built on
# base-tools. They are declared after the layers above so that a new value does
# not rebuild those layers, and so that building base consumes every line.
ARG QT_VERSION
ARG QT_COMMIT
ARG EMSDK_VERSION
ARG EMSDK_COMMIT
ARG QT_WASM_CONFIGURE
ARG AQTINSTALL_VERSION
ARG FMT_VERSION
ARG FMT_SHA256

# Kept equal to devcontainer.metadata.json (tests/base_test.sh).
LABEL devcontainer.metadata='[{"remoteUser":"dev","customizations":{"vscode":{"extensions":["ms-vscode.cmake-tools","llvm-vs-code-extensions.vscode-clangd","ms-vscode.cpptools","anthropic.claude-code","sst-dev.opencode"]}}}]'

# base: base-tools and the description of its environment, which an agent in the
# container is led to. The description is a layer of this stage alone, so a change of
# its text rebuilds no other stage; full writes its own, with this one
# after it, in its last layer.
FROM base-tools AS base
# The OCI format Podman saves does not keep SHELL, so a stage built on an
# earlier one states it again.
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
COPY --chmod=0644 NOTICE-base.txt /usr/share/doc/nonbl-devenv/NOTICE
COPY --chmod=0644 NOTICE-fedora.txt /usr/share/doc/nonbl-devenv/NOTICE-fedora
COPY environment/base.md /etc/devenv/environment.md

# qt-desktop: the desktop Qt, at the path a host install uses, with the
# libraries it loads. It is a stage of its own because the WebAssembly Qt is
# built with its tools in the stage qt-wasm, and full is built on it.
# aqtinstall runs from a throwaway virtual environment. Its base package
# also holds qttools, qttranslations, qtwayland and qtdoc, so --archives names
# the base archives that are wanted, and -m names the other modules one by one:
# the LGPL set and nothing else. Versions are three numbers, and the binaries
# are x86_64. The qtdeclarative archive also holds two test helper modules,
# QuickTestUtils and QuickControlsTestUtils, whose libraries are GPL-3.0-only:
# every file named after them is deleted, with the QML plugin Qt.test.controls
# that carries the second's code, and the build fails if one is left. They are
# deleted by the RUN that installs them, so that no layer of the image holds
# them.
FROM base-tools AS qt-desktop
# The OCI format Podman saves does not keep SHELL, so a stage built on an
# earlier one states it again.
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

USER root

# What the Qt binaries load, the host tools of the WebAssembly build among
# them: OpenGL and its headers, xcb and xkbcommon for the platform plugin, GTK 3
# for the platform theme, Mesa's software renderer, a font. GTK 3 brings in
# poppler, which recommends the URW base-35 fonts, licensed under the AGPL-3.0;
# the image carries no AGPL package, so those fonts are excluded.
RUN dnf install -y --exclude='urw-base35-*' \
        libglvnd-devel \
        mesa-libEGL-devel \
        mesa-dri-drivers \
        vulkan-headers \
        fontconfig \
        freetype \
        dejavu-sans-fonts \
        dbus-libs \
        libxkbcommon \
        libxkbcommon-x11 \
        libX11-xcb \
        xcb-util-cursor \
        xcb-util-image \
        xcb-util-keysyms \
        xcb-util-renderutil \
        xcb-util-wm \
        gtk3 \
    && dnf clean all

# The Python headers: where PyPI publishes no wheel of one of aqtinstall's
# compiled dependencies (py7zr's inflate64, pybcj, pyppmd) for the image's
# Python, pip builds it from source, which needs Python.h.
RUN dnf install -y python3-devel && dnf clean all

ARG QT_VERSION
ARG AQTINSTALL_VERSION
RUN [[ "${QT_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && [[ "${AQTINSTALL_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && [[ "$(uname -m)" == x86_64 ]] \
    && python3 -m venv /tmp/aqtenv \
    && /tmp/aqtenv/bin/pip install --no-cache-dir "aqtinstall==${AQTINSTALL_VERSION}" \
    && /tmp/aqtenv/bin/aqt install-qt linux desktop "${QT_VERSION}" linux_gcc_64 \
        --archives icu qtbase qtdeclarative qtsvg \
        -m qtwebsockets qtshadertools qtimageformats \
        -O /opt/Qt \
    && rm -rf /tmp/aqtenv \
    && qt="/opt/Qt/${QT_VERSION}/gcc_64" \
    && find "$qt" -depth -iname '*testutils*' -exec rm -rf -- {} + \
    && rm -rf "$qt/qml/Qt/test" \
    && [[ -z "$(find "$qt" -iname '*testutils*' -print -quit)" ]] \
    && [[ ! -e "$qt/qml/Qt/test" ]] \
    && test -x "$qt/bin/qt-cmake"

# qt-wasm: Emscripten and the threaded Qt for WebAssembly, built on the desktop
# Qt, whose tools (moc, rcc, qmlcachegen, ...) the cross build runs. It is a
# stage of its own, so that full takes the two trees by COPY and a later image
# can start from the same stage. Qt is configured with -prefix
# /opt/qt-wasm/qtbase in both forms of QT_WASM_FORM: in build-tree, that is
# its own build tree, which then is the installation; in install, the build
# tree is /opt/qt-wasm-build and the installation goes to the prefix. Neither
# can be moved: every stage and image keeps the trees at the paths they are
# built at, /opt/emsdk and /opt/qt-wasm, and qt-cmake is
# /opt/qt-wasm/qtbase/bin/qt-cmake in either form.
FROM qt-desktop AS qt-wasm
# The OCI format Podman saves does not keep SHELL, so a stage built on an
# earlier one states it again.
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# init-repository, the script that fetches the Qt sources, is Perl.
RUN dnf install -y perl && dnf clean all

# Emscripten, from the emsdk release of the version's tag. The commit is the one
# the tag names, so a tag that moves fails the build; emsdk fetches the compiler
# and Node.js archives it installs from the hosts its manifest names, and checks
# none of them.
ARG EMSDK_VERSION
ARG EMSDK_COMMIT
RUN [[ "${EMSDK_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && [[ "${EMSDK_COMMIT}" =~ ^[0-9a-f]{40}$ ]] \
    && git clone --quiet https://github.com/emscripten-core/emsdk.git /opt/emsdk \
    && git -C /opt/emsdk checkout --quiet "${EMSDK_COMMIT}" \
    && git -C /opt/emsdk tag --points-at HEAD | grep -qxF "${EMSDK_VERSION}" \
    && /opt/emsdk/emsdk install "${EMSDK_VERSION}" \
    && /opt/emsdk/emsdk activate "${EMSDK_VERSION}" \
    && rm -rf /opt/emsdk/downloads

# Node.js gets a larger stack: linking an optimised build otherwise fails with
# "Maximum call stack size exceeded". The Node path that activate wrote stays,
# and only the flag is added; the line is rewritten by activate, so this follows
# it.
RUN [[ "$(grep -c '^NODE_JS = ' /opt/emsdk/.emscripten)" -eq 1 ]] \
    && sed -i -E "s|^NODE_JS = ([^[].*)\$|NODE_JS = [\1, '--stack_size=8192']|" /opt/emsdk/.emscripten \
    && grep -qE "^NODE_JS = \[.*, '--stack_size=8192'\]\$" /opt/emsdk/.emscripten

# The Qt sources: the superproject at the commit of the release's tag, and the
# six modules the app uses with what they depend on. The submodules are fetched
# at the commits the superproject records, so the one commit pins them all.
# They go to the folder Qt is built in: /opt/qt-wasm for build-tree,
# /opt/qt-wasm-build for install.
ARG QT_VERSION
ARG QT_COMMIT
ARG QT_WASM_FORM
RUN [[ "${QT_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && [[ "${QT_COMMIT}" =~ ^[0-9a-f]{40}$ ]] \
    && case "${QT_WASM_FORM}" in build-tree) src=/opt/qt-wasm ;; install) src=/opt/qt-wasm-build ;; *) false ;; esac \
    && git clone --quiet https://code.qt.io/qt/qt5.git "$src" \
    && git -C "$src" checkout --quiet "${QT_COMMIT}" \
    && git -C "$src" tag --points-at HEAD | grep -qxF "v${QT_VERSION}" \
    && cd "$src" \
    && ./init-repository -f --module-subset=qtbase,qtdeclarative,qtwebsockets,qtshadertools,qtsvg,qtimageformats \
    && git submodule status qtbase qtdeclarative | grep -c "(v${QT_VERSION})" | grep -qx 2

# Qt for WebAssembly, configured with Emscripten's environment sourced and built
# for the six modules only. QT_WASM_CONFIGURE holds options and nothing else.
# For install, the build tree is not the prefix, so Qt's build installs: cmake
# --install puts the six modules into /opt/qt-wasm/qtbase, and the build
# folder, sources and objects, goes in the same RUN, leaving /opt/qt-wasm with
# the installation alone. Qt's SBOM, one SPDX document per module, is installed
# into qtbase/sbom in both forms, the modules in the order of their
# dependencies, since a module's document refers to those of the modules it
# depends on.
ARG QT_WASM_CONFIGURE
RUN [[ "${QT_WASM_CONFIGURE}" =~ ^[-A-Za-z0-9_[:blank:]]+$ ]] \
    && case "${QT_WASM_FORM}" in build-tree) src=/opt/qt-wasm ;; install) src=/opt/qt-wasm-build ;; *) false ;; esac \
    && source /opt/emsdk/emsdk_env.sh \
    && cd "$src" \
    && ./configure -qt-host-path "/opt/Qt/${QT_VERSION}/gcc_64" ${QT_WASM_CONFIGURE} -prefix /opt/qt-wasm/qtbase \
    && cmake --build . --parallel \
        -t qtbase -t qtdeclarative -t qtwebsockets -t qtshadertools -t qtsvg -t qtimageformats \
    && if [[ "${QT_WASM_FORM}" == install ]]; then cmake --install .; fi \
    && for m in qtbase qtsvg qtimageformats qtshadertools qtdeclarative qtwebsockets; do \
        cmake --install "$m" --component sbom; \
    done \
    && if [[ "${QT_WASM_FORM}" == install ]]; then \
        cd / && rm -rf -- "$src" && [[ ! -e $src && "$(ls -A /opt/qt-wasm)" == qtbase ]]; \
    fi \
    && test -x /opt/qt-wasm/qtbase/bin/qt-cmake

# Qt's own build leaves a precompiled header for each of its targets, which
# only a rebuild of that target reads and which is most of the tree's size. They
# go; the sources, the objects, the libraries and everything qt-cmake reads stay.
# An installation holds none, and the RUN leaves it as it is.
RUN find /opt/qt-wasm -type f -name 'cmake_pch*.pch' -path '*/CMakeFiles/*' -delete \
    && [[ -z "$(find /opt/qt-wasm -type f -name 'cmake_pch*.pch' -print -quit)" ]] \
    && test -x /opt/qt-wasm/qtbase/bin/qt-cmake

# fmt for WebAssembly, built with the flags of the Qt build (wasm exceptions,
# wasm longjmp, threads) so that a program links it with Qt. It goes into a
# prefix of its own: Emscripten's cache is cleared by emcc --clear-cache, and
# a prefix of its own survives that. The archive is checked against its
# SHA-256 before it is unpacked, and its source stays in /opt/fmt-wasm/src: it
# is part of the corresponding source of a WebAssembly program built with it.
# The download and the build folder go.
#
# The WebAssembly qt-cmake finds fmt through qt.toolchain.extra.cmake, the file
# Qt's toolchain includes from beside itself, which puts the prefix first among
# the folders find_package searches and the roots it searches under. It sits in
# /opt/qt-wasm/qtbase/lib/cmake/Qt6 in both forms of QT_WASM_FORM, and only the
# WebAssembly toolchain includes it, so the desktop qt-cmake keeps Fedora's fmt.
# An environment variable such as QT_ADDITIONAL_PACKAGES_PREFIX_PATH is read by
# both toolchains, and would put the WebAssembly prefix first in the search of
# every desktop build too.
ARG FMT_VERSION
ARG FMT_SHA256
RUN [[ "${FMT_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && [[ "${FMT_SHA256}" =~ ^[0-9a-f]{64}$ ]] \
    && source /opt/emsdk/emsdk_env.sh \
    && curl -fsSL -o /tmp/fmt.zip \
        "https://github.com/fmtlib/fmt/releases/download/${FMT_VERSION}/fmt-${FMT_VERSION}.zip" \
    && echo "${FMT_SHA256}  /tmp/fmt.zip" | sha256sum -c - \
    && mkdir -p /opt/fmt-wasm/src \
    && bsdtar -xf /tmp/fmt.zip -C /opt/fmt-wasm/src --strip-components=1 \
    && emcmake cmake -S /opt/fmt-wasm/src -B /tmp/fmt-build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        "-DCMAKE_CXX_FLAGS=-fwasm-exceptions -sSUPPORT_LONGJMP=wasm -pthread" \
        -DFMT_TEST=OFF \
        -DFMT_DOC=OFF \
        -DFMT_INSTALL=ON \
        -DCMAKE_INSTALL_PREFIX=/opt/fmt-wasm \
    && cmake --build /tmp/fmt-build \
    && cmake --install /tmp/fmt-build \
    && test -f /opt/fmt-wasm/lib/cmake/fmt/fmt-config.cmake \
    && test -f /opt/fmt-wasm/src/LICENSE \
    && test -f /opt/qt-wasm/qtbase/lib/cmake/Qt6/qt.toolchain.cmake \
    && printf '%s\n' 'list(PREPEND CMAKE_PREFIX_PATH /opt/fmt-wasm/lib/cmake)' \
        'list(PREPEND CMAKE_FIND_ROOT_PATH /opt/fmt-wasm)' \
        >/opt/qt-wasm/qtbase/lib/cmake/Qt6/qt.toolchain.extra.cmake \
    && rm -rf /tmp/fmt.zip /tmp/fmt-build

# full: the desktop Qt with its libraries (the stage qt-desktop), the Qt and
# Emscripten that build the WebAssembly app, and what runs them. The desktop Qt
# is used under the LGPL, so only its LGPL modules are installed; Qt for
# WebAssembly is used under the GPL-3.0; the image carries the notice and both
# licence texts.
FROM qt-desktop AS full
# The OCI format Podman saves does not keep SHELL, so a stage built on an
# earlier one states it again.
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

USER root

# What a GUI test needs besides the libraries: Xvfb to give them a display, with
# xauth for xvfb-run; xdotool to drive it; brotli. Pillow, below, captures it.
RUN dnf install -y \
        xorg-x11-server-Xvfb \
        xorg-x11-xauth \
        xdotool \
        brotli \
    && dnf clean all

# Generic Python modules: pip, MessagePack and WebSocket clients, Pillow. Node.js
# for the Astro sites and PyYAML are in base.
RUN dnf install -y \
        python3-pip \
        python3-msgpack \
        python3-websockets \
        python3-pillow \
    && dnf clean all

ARG QT_VERSION
ENV PATH=/opt/Qt/${QT_VERSION}/gcc_64/bin:${PATH}

# Emscripten and the Qt for WebAssembly, at the paths they were built at. The
# user owns Emscripten's tree: it builds the system libraries a link needs into
# a cache there the first time it needs them. A shell sources
# /opt/emsdk/emsdk_env.sh before it builds for WebAssembly; the image does not
# put Emscripten's Node.js on PATH.
COPY --from=qt-wasm --chown=dev:dev /opt/emsdk /opt/emsdk
COPY --from=qt-wasm /opt/qt-wasm /opt/qt-wasm

# fmt for WebAssembly, with its source, at the path it was built at. The
# WebAssembly qt-cmake finds it through the toolchain hook in /opt/qt-wasm, so
# find_package(fmt) needs no prefix given by the program; the desktop qt-cmake
# finds Fedora's fmt.
COPY --from=qt-wasm /opt/fmt-wasm /opt/fmt-wasm

# The notice, the LGPL text that accompanies the desktop Qt libraries and the
# GPL text that accompanies Qt for WebAssembly. The notice is
# the template with the versions of this build filled in, followed by the base
# image's notice, which names what the base image builds from source; a
# placeholder that no value fills, in either, fails the build. A template line
# that starts with @IF_BUILD_TREE@ or @IF_INSTALL@ belongs to that
# QT_WASM_FORM: it is kept, without the marker, for that form and dropped for
# the other.
COPY NOTICE.in /tmp/NOTICE.in
COPY NOTICE-base.txt /tmp/NOTICE-base.txt
COPY notices/LGPL-3.0-only.txt /usr/share/doc/nonbl-devenv/LGPL-3.0-only.txt
COPY notices/GPL-3.0-only.txt /usr/share/doc/nonbl-devenv/GPL-3.0-only.txt
COPY --chmod=0644 NOTICE-fedora.txt /usr/share/doc/nonbl-devenv/NOTICE-fedora
ARG EMSDK_VERSION
ARG QT_WASM_CONFIGURE
ARG QT_WASM_FORM
ARG QT_COMMIT
ARG FMT_VERSION
RUN series=${QT_VERSION%.*} \
    && case "${QT_WASM_FORM}" in \
        build-tree) keep=@IF_BUILD_TREE@ drop=@IF_INSTALL@ ;; \
        install) keep=@IF_INSTALL@ drop=@IF_BUILD_TREE@ ;; \
        *) false ;; \
    esac \
    && while IFS= read -r line || [[ -n $line ]]; do \
        [[ $line != "$drop"* ]] || continue; \
        line=${line#"$keep"}; \
        line=${line//@QT_VERSION@/"${QT_VERSION}"}; \
        line=${line//@QT_SERIES@/"${series}"}; \
        line=${line//@QT_WASM_CONFIGURE@/"${QT_WASM_CONFIGURE}"}; \
        line=${line//@QT_COMMIT@/"${QT_COMMIT}"}; \
        line=${line//@EMSDK_VERSION@/"${EMSDK_VERSION}"}; \
        line=${line//@FMT_VERSION@/"${FMT_VERSION}"}; \
        printf '%s\n' "$line"; \
    done </tmp/NOTICE.in >/usr/share/doc/nonbl-devenv/NOTICE \
    && { printf '\n'; cat /tmp/NOTICE-base.txt; } >>/usr/share/doc/nonbl-devenv/NOTICE \
    && ! grep -Eq '@[A-Z_]+@' /usr/share/doc/nonbl-devenv/NOTICE \
    && chmod 0644 /usr/share/doc/nonbl-devenv/NOTICE /usr/share/doc/nonbl-devenv/LGPL-3.0-only.txt \
        /usr/share/doc/nonbl-devenv/GPL-3.0-only.txt \
    && rm -f /tmp/NOTICE.in /tmp/NOTICE-base.txt

# The description of this image's environment: its own, then the base image's.
COPY environment/full.md environment/base.md /tmp/environment/
RUN mkdir -p /etc/devenv \
    && { cat /tmp/environment/full.md; echo; cat /tmp/environment/base.md; } >/etc/devenv/environment.md \
    && chmod 0644 /etc/devenv/environment.md \
    && rm -rf /tmp/environment

USER dev
