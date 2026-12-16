# The environment: the full image

This container runs the full image: the base image, described
below, with the desktop Qt, the Qt and Emscripten that build for WebAssembly,
and what GUI tests need.

## Desktop Qt

Qt for the desktop is at `/opt/Qt/<version>/gcc_64`, and its `bin` folder,
with `qt-cmake`, is on PATH. Its libraries are used under the LGPL-3.0; the
notice and the licence texts are in `/usr/share/doc/nonbl-devenv/`.

## WebAssembly

Emscripten is at `/opt/emsdk` and Qt for WebAssembly at `/opt/qt-wasm`. A shell
sources `/opt/emsdk/emsdk_env.sh` before it builds for WebAssembly, and
configures with `/opt/qt-wasm/qtbase/bin/qt-cmake`. Emscripten builds the
system libraries a link needs into its cache the first time, so a first link
is slow.

fmt for WebAssembly is at `/opt/fmt-wasm`, with its source in
`/opt/fmt-wasm/src`, built with the same exception, longjmp and thread flags as
Qt. The WebAssembly `qt-cmake` finds it through `qt.toolchain.extra.cmake`
beside its toolchain, so `find_package(fmt CONFIG)` in a project it configures
needs no prefix of its own. The desktop `qt-cmake` finds Fedora's fmt.

Qt for WebAssembly is used under the GPL-3.0, not the LGPL, and links into
the program statically: a WebAssembly build given to others is subject to the
GPL-3.0 unless a commercial Qt licence covers it.

## GUI tests and other tools

- Xvfb with `xvfb-run` and xdotool, to run a GUI, and Pillow's `ImageGrab`, to capture it.
  A Qt test without a display runs with `QT_QPA_PLATFORM=offscreen`.
- Python modules: pip, MessagePack, WebSocket clients and Pillow.
