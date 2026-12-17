#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The publish workflow: it runs on a version tag only, tests before it builds,
# pushes both images, makes the SBOM of each with a Syft image pinned by digest
# in a job that cannot write, pushes the source of both images as one artifact
# with an ORAS image pinned by digest, and attaches the SBOMs as release assets
# in a job that runs no third-party code and is the only one with the permission
# to write contents.
set -euo pipefail

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

workflow=$DEVENV_ROOT/.github/workflows/publish.yml
[[ -f $workflow ]] || fail "no $workflow"

python3 -I - "$workflow" "$DEVENV_ROOT/.github/workflows/trial.yml" <<'PY' || fail "the publish workflow does not hold its rules"
import re, sys, yaml

doc = yaml.safe_load(open(sys.argv[1]))
# PyYAML reads the key `on` as True.
trigger = doc.get("on", doc.get(True))
assert trigger == {"push": {"tags": ["v*"]}}, f"the workflow runs on {trigger}"
assert doc["permissions"] == {"contents": "read"}, "the default permission is not read-only"
jobs = doc["jobs"]
assert set(jobs) == {"test", "base", "full", "sbom", "source", "release"}, f"jobs: {sorted(jobs)}"
for image in ("base", "full"):
    assert jobs[image]["needs"] == "test", f"{image} does not wait for the tests"
    assert jobs[image]["permissions"] == {"contents": "read", "packages": "write"}, f"{image} permissions"
    runs = " ".join(s.get("run", "") for s in jobs[image]["steps"])
    assert f"./build.sh {image} " in runs and "--push" in runs and '--tag "$GITHUB_REF_NAME"' in runs, f"{image} is not pushed at the tag"
sbom = jobs["sbom"]
assert sbom["needs"] == ["base", "full"], "the SBOM job does not wait for both images"
assert sbom["permissions"] == {"contents": "read", "packages": "read"}, "the SBOM job permissions"
image = sbom["env"]["SYFT_IMAGE"]
assert re.fullmatch(r"ghcr\.io/anchore/syft:v[0-9.]+@sha256:[0-9a-f]{64}", image), f"Syft is not pinned by digest: {image}"
runs = " ".join(s.get("run", "") for s in sbom["steps"])
assert "for image in base full; do" in runs and 'spdx-json=/out/sbom-$image.spdx.json' in runs, "the SBOM job does not make the SBOM of each image"
# Syft reads an archive in a container with no network, and no credential, token
# or Docker socket reaches it.
make = next(s["run"] for s in sbom["steps"] if s.get("name") == "Make the SBOMs")
assert "docker save" in runs and '"docker-archive:/in/$image.tar"' in runs, "Syft does not read an archive of the image"
assert "--network none" in make and "--read-only" in make, "the Syft container has a network or a writable root"
for forbidden in ("config.json", "docker.sock", "GITHUB_TOKEN", "secrets."):
    assert forbidden not in make, f"the Syft container can reach {forbidden}"
assert "gh release" not in runs, "the SBOM job makes a release"
# The source artifact: sources.sh collects it from the pushed images, and ORAS,
# third-party code pinned by digest, pushes every file of it as its own layer.
# The ORAS container gets the registry login, read-only, and no token, socket or
# other credential.
source = jobs["source"]
assert source["needs"] == ["base", "full"], "the source job does not wait for both images"
assert source["permissions"] == {"contents": "read", "packages": "write"}, "the source job permissions"
oras = source["env"]["ORAS_IMAGE"]
assert re.fullmatch(r"ghcr\.io/oras-project/oras:v[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}", oras), f"ORAS is not pinned by digest: {oras}"
runs = " ".join(s.get("run", "") for s in source["steps"])
assert './sources.sh --tag "$GITHUB_REF_NAME"' in runs, "the source job does not run sources.sh at the tag"
assert "rm -rf /usr/share/dotnet" in runs, "the source job does not free disk"
push = next(s["run"] for s in source["steps"] if s.get("name") == "Push the source")
assert '"$ORAS_IMAGE"' in push and " push " in push, "the source is not pushed with ORAS"
assert '"$DEVENV_REGISTRY/source:$GITHUB_REF_NAME"' in push, "the source is not pushed at the tag"
assert "--artifact-type application/vnd.nonbl.devenv.source.v1" in push, "the source artifact type"
for media in ("application/x-rpm", "application/x-tar", "application/gzip", "application/zip", "text/tab-separated-values"):
    assert media in push, f"no file is pushed as {media}"
assert re.search(r'-v "\$HOME/\.docker/config\.json:[^"]*:ro"', push), "the registry login is not mounted read-only"
for forbidden in ("docker.sock", "GITHUB_TOKEN", "secrets.", "--privileged"):
    assert forbidden not in push, f"the ORAS container can reach {forbidden}"
assert "gh release" not in runs, "the source job makes a release"
release = jobs["release"]
assert release["needs"] == ["sbom", "source"], "the release does not wait for the SBOMs and the source"
assert release["permissions"] == {"contents": "write"}, "the release job permissions"
uses = [s["uses"] for s in release["steps"] if "uses" in s]
assert uses == ["actions/download-artifact@v4"], f"the release job runs other code: {uses}"
runs = " ".join(s.get("run", "") for s in release["steps"])
assert "gh release create" in runs and "--verify-tag" in runs, "the release is not made from the tag"
for image in ("base", "full"):
    assert f"sbom-{image}.spdx.json" in runs, f"no SBOM of {image} is attached"
assert "source:$GITHUB_REF_NAME" in runs, "the release notes do not name the source artifact"
# Only the release job writes contents.
for name in ("test", "base", "full", "sbom", "source"):
    perms = jobs[name].get("permissions", {})
    assert perms.get("contents", "read") == "read", f"{name} can write contents"

# The trial build: started by hand only, read-only, and it pushes nothing, logs
# in nowhere and holds no secret.
trial_text = open(sys.argv[2]).read()
trial = yaml.safe_load(trial_text)
assert trial.get("on", trial.get(True)) == {"workflow_dispatch": {"inputs": {"image": {
    "description": "The image to build", "type": "choice", "options": ["full", "base"], "default": "full"}}}}, "the trial runs on more than a manual start"
assert trial["permissions"] == {"contents": "read"}, "the trial is not read-only"
assert set(trial["jobs"]) == {"build"}, f"trial jobs: {sorted(trial['jobs'])}"
for step in trial["jobs"]["build"]["steps"]:
    assert "permissions" not in step, "a step of the trial sets permissions"
assert "--push" not in trial_text and "secrets." not in trial_text and "docker login" not in trial_text, "the trial pushes, logs in or reads a secret"
assert "inputs.image" in trial_text and '"$IMAGE"' in trial_text, "the trial image is not passed through the environment"
assert "${{ inputs" not in " ".join(s.get("run", "") for s in trial["jobs"]["build"]["steps"]), "the trial interpolates an input into a script"
PY
# The release step against a stub gh, which records its calls and answers
# `release view` as the case wants: a release made by hand with the tag gains
# the SBOMs and keeps its title and notes; a tag pushed alone gets a release
# made from it.
python3 -I - "$workflow" >release.sh <<'PY' || fail "no release step"
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
print([s for s in doc["jobs"]["release"]["steps"] if s.get("name") == "Release"][0]["run"])
PY
mkdir -p stubs
cat >stubs/gh <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>gh.log
[[ "$1 $2" != "release view" ]] || exit "$GH_VIEW_EXIT"
STUB
chmod +x stubs/gh
release_step() {
    : >gh.log
    GH_VIEW_EXIT=$1 GITHUB_REF_NAME=v9.9.9 GITHUB_REPOSITORY=nonbl/nonbl-devenv \
        PATH="$PWD/stubs:$PATH" bash -e release.sh >/dev/null 2>&1
}
release_step 0 || fail "the release step fails when the release exists"
grep -qx 'release upload v9.9.9 --repo nonbl/nonbl-devenv --clobber sbom-base.spdx.json sbom-full.spdx.json' gh.log ||
    fail "the SBOMs are not attached to the existing release: $(<gh.log)"
! grep -qE '^release (create|edit)' gh.log || fail "the existing release is made again or edited: $(<gh.log)"
release_step 1 || fail "the release step fails when there is no release"
grep -q '^release create v9.9.9 --repo nonbl/nonbl-devenv --verify-tag ' gh.log ||
    fail "no release is made from the tag: $(<gh.log)"
grep -q 'sbom-base.spdx.json sbom-full.spdx.json$' gh.log || fail "the new release lacks the SBOMs: $(<gh.log)"
! grep -q '^release upload' gh.log || fail "assets are uploaded to a release that does not exist: $(<gh.log)"

# The README says the first release creates the source package, which must be
# as public as the images, or the source they offer cannot be fetched.
publish=$(awk '/^## Publish the images$/ { on = 1; next } on && /^## / { exit } on' "$DEVENV_ROOT/README.md" | tr -s ' \n' '  ')
for needle in 'The first release creates the package `source`' \
    'it must be public whenever `base` and `full` are, or the source the images offer cannot be fetched'; do
    grep -qF -e "$needle" <<<"$publish" || fail "the README's Publish section does not say: $needle"
done

echo "workflow test passed"
