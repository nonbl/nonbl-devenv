<!--
SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
SPDX-License-Identifier: Apache-2.0
-->

# nonbl-devenv

The development environment for nonbl: the recipe of the container images that
build and test nonbl code and extensions, including the build for WebAssembly.
The images are published to the GitHub Container Registry.

| Image | What it is |
|---|---|
| `base` | Fedora with GCC and Clang, the sanitizers, CMake, Ninja, ccache, the libraries nonbl links, and the usual developer tools. The user is `dev`, with passwordless `sudo`. |
| `full` | `base` plus the desktop Qt, the Qt and Emscripten that build for WebAssembly, and fmt built for WebAssembly. |

Each image describes itself in `/etc/devenv/environment.md`, which the sources
keep in `environment/`.
## Use an image

```bash
docker pull ghcr.io/nonbl/nonbl-devenv/base:<tag>
```

In a dev container, name it in `.devcontainer/devcontainer.json`:

```json
{ "image": "ghcr.io/nonbl/nonbl-devenv/full:<tag>" }
```

The image's own `devcontainer.metadata` label sets the user and the VS Code
extensions.

## Build

```bash
./build.sh base                  # local image base:f45
./build.sh full --qt-wasm-install
```

`versions.env` holds the Fedora release; the pinned versions of Qt, Emscripten,
aqtinstall, simdjson and fmt; the commits the Qt and emsdk tags name; the
options Qt for WebAssembly is configured with; and the SHA-256 of the simdjson
and fmt release archives. `./build.sh --help` lists the options. `--push`
publishes to the registry named by `DEVENV_REGISTRY`, with the login in
`DEVENV_REGISTRY_USER` and `DEVENV_REGISTRY_TOKEN`; it needs an explicit
`--tag`.

## Test

```bash
bash tests/run.sh
```

The tests check the Dockerfile, the build scripts and the smoke scripts against
stub engines and tools. Nothing in them builds an image. To check a built image,
run the scripts in `smoke/` inside it, as each script's header says.

## Publish the images

Pushing a tag `v*` runs `.github/workflows/publish.yml`, which runs the tests and
pushes `base` and `full` to `ghcr.io/nonbl/nonbl-devenv/<image>:<tag>`. It then
publishes the source that the licences of the two images' contents require as
`ghcr.io/nonbl/nonbl-devenv/source:<tag>`, which `sources.sh` collects from the
pushed images, and attaches the SPDX SBOM of each image to the tag's release.
A release made by hand with the tag keeps its title and notes; a tag pushed
alone gets a release made by the workflow. The first release creates the
package `source` on ghcr.io, beside `base` and `full`; it must be public
whenever `base` and `full` are, or the source the images offer cannot be
fetched.

The source artifact holds one file per layer: the source RPM of every Fedora
package of the images, under `rpms/`; the source of Qt, both the desktop Qt in
`/opt/Qt` and Qt for WebAssembly, and of Emscripten and emsdk, as tar archives;
the simdjson and fmt release archives; and `SOURCES.tsv`, which names each file
with its SHA-256, what it is the source of and where it came from. What emsdk
installs prebuilt beside Emscripten (LLVM, Binaryen, Node.js) and the ICU that
aqtinstall installs with the desktop Qt are under permissive licences; the
artifact does not carry their source. `oras pull` fetches it. A source tag is
deleted only with its image tag, and not while a program built with that image
is served.

To check that an image builds on a GitHub runner before a tag is pushed, run
`.github/workflows/trial.yml` from the Actions tab: it builds `full` (or `base`)
without pushing it, and reports the disk and the time the build took.

## Licences

The recipe in this repository is under the Apache License 2.0; `reuse lint`
passes. The images bundle third-party software under its own licences. The
`full` image carries a notice of what it bundles, which ends with
`NOTICE-base.txt`, and the texts of the GNU licences in
`/usr/share/doc/nonbl-devenv/`; it names Qt, Emscripten and fmt, which the
image builds for WebAssembly with its source in `/opt/fmt-wasm/src`. The `base`
image carries `NOTICE-base.txt` there as `NOTICE`: it names simdjson, which the
image builds from source, with its licences. Both images carry `NOTICE-fedora`,
which says where the source of the Fedora packages is. The source the licences
of both images of a tag require, every Fedora source RPM, Qt, Emscripten with
emsdk, simdjson and fmt, is the artifact
`ghcr.io/nonbl/nonbl-devenv/source:<tag>`.
