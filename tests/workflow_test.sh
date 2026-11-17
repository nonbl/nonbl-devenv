#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
#
# SPDX-License-Identifier: Apache-2.0

# The publish workflow: it runs on a version tag only, tests before it builds,
# pushes both images, makes the SBOM of each with a Syft image pinned by digest
# in a job that cannot write, and attaches them as release assets in a job that
# runs no third-party code and is the only one with the permission to write.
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
assert set(jobs) == {"test", "base", "full", "sbom", "release"}, f"jobs: {sorted(jobs)}"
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
release = jobs["release"]
assert release["needs"] == "sbom", "the release does not wait for the SBOMs"
assert release["permissions"] == {"contents": "write"}, "the release job permissions"
uses = [s["uses"] for s in release["steps"] if "uses" in s]
assert uses == ["actions/download-artifact@v4"], f"the release job runs other code: {uses}"
runs = " ".join(s.get("run", "") for s in release["steps"])
assert "gh release create" in runs and "--verify-tag" in runs, "the release is not made from the tag"
for image in ("base", "full"):
    assert f"sbom-{image}.spdx.json" in runs, f"no SBOM of {image} is attached"
# Only the release job writes contents.
for name in ("test", "base", "full", "sbom"):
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
echo "workflow test passed"
