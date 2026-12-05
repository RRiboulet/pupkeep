#!/usr/bin/env bash
# Canonical OSC 52 clipboard shim block.
#
# Byte-faithful copy of the block analytics-agent, lol-dataset and
# my-agent-setup carry identically. The host injects WAYLAND_DISPLAY and
# DISPLAY into the container, but neither socket exists here. pi's clipboard
# helper then finds no wl-copy/xclip and reports the clipboard as
# unavailable. Install the OSC 52 shim under all three names so whichever it
# tries works, and the outer terminal owns the clipboard.
#
# Usage: install-osc52-clipboard.sh <path to the repo's shell/osc52-clipboard>
set -euo pipefail

SRC="${1:?usage: install-osc52-clipboard.sh <path to shell/osc52-clipboard>}"

sudo install -m 0755 "$SRC" /usr/local/bin/osc52-clipboard
for helper in wl-copy xclip xsel; do
	sudo ln -sf /usr/local/bin/osc52-clipboard "/usr/local/bin/$helper"
done
