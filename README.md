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
| `full` | `base` plus the desktop Qt, and the Qt and Emscripten that build for WebAssembly. |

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

`versions.env` holds the Fedora release and the pinned versions of Qt,
Emscripten and aqtinstall. `./build.sh --help` lists the options. `--push`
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
pushes `base` and `full` to `ghcr.io/nonbl/nonbl-devenv/<image>:<tag>`. It then makes a release of the tag with the SPDX SBOM of each image attached.

To check that an image builds on a GitHub runner before a tag is pushed, run
`.github/workflows/trial.yml` from the Actions tab: it builds `full` (or `base`)
without pushing it, and reports the disk and the time the build took.

## Licences

The recipe in this repository is under the Apache License 2.0; `reuse lint`
passes. The images bundle third-party software under its own licences. The
`full` image carries a notice of what it bundles and the texts of the GNU
licences in `/usr/share/doc/nonbl-devenv/`; both images carry `NOTICE-fedora`,
which says where the source of the Fedora packages is.
