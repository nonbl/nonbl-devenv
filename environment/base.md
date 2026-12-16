# The base image

The base image, on which every image of this repository is built: Fedora
with the compilers, build tools and libraries that C and C++ projects build
and test with. The user is `dev`, with passwordless `sudo`.

## Compilers

- GCC and Clang, Fedora's own, with lld. `llvm-ar` and `llvm-ranlib` are there
  for a Clang build that archives with them.
- The sanitizer runtimes: ASan, UBSan and TSan for GCC, compiler-rt for Clang.

## Build and code tools

- CMake, Ninja and pkg-config.
- ccache. Its cache (`$CCACHE_DIR`) may be a folder shared by several containers.
- clang-format, clang-tidy and clangd; gdb; gcovr for coverage.

## Libraries

Development packages, found with `find_package` or pkg-config without fetching
anything: OpenSSL, libsodium, libcurl, ICU, the PostgreSQL client library,
zlib, brotli, jemalloc, fmt, spdlog, GoogleTest and GoogleMock. simdjson is a
shared library in `/usr/local`, built without development checks, and found
with `find_package` only: its CMake package configuration is in `/usr/local`,
which Fedora's pkg-config does not search.

## Other tools

Git and the SSH client, Node.js with npm, Python 3 with PyYAML, uv, REUSE, the
Mosquitto MQTT broker, jq and curl.

The extension author guide is at https://docs.nonbl.com/develop.html and
the page on testing an extension at https://docs.nonbl.com/develop/testing.html.
