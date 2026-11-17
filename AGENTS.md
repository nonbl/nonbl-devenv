<!--
SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
SPDX-License-Identifier: Apache-2.0
-->

# AGENTS.md

The rules for any coding agent working on nonbl-devenv, whatever tool runs it.
A rule here takes precedence over a tool's defaults.

- **This is a public repository.** It names no private host, forge or
  repository, no issue or PR of one, and no path inside one; its tree states
  its own rationale. The tests check the files that go into an image.
- **Run `bash tests/run.sh` after every change** to the Dockerfile, a script or
  a description. It needs no container engine. Fix a failing assertion by
  fixing the cause; a test that compares ordered output sorts with
  `LC_ALL=C sort`.
- **Run `reuse lint`**. Every file that takes a comment carries an SPDX header
  naming Apache-2.0 and the copyright holder with the year; `REUSE.toml` covers
  a file that is copied into an image as it is, or cannot hold a comment. A
  contributor keeps their copyright and adds their own line.
- **A pin changes in `versions.env`** with the evidence its comment asks for
  (the commit a tag names, the checksum of an installer). A version of this
  repository is never changed by an agent.
- **A description in `environment/` is what an agent in the image reads.** It
  states what the image provides, positively and without history.
- **Never reference previous behaviour** in a comment or document: say what the
  code is and why.
