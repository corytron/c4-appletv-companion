#!/usr/bin/env bash
# The icons, drawn again and compared on the GPU (docs/gpu-checks.md).
#
# Usage: tools/gpu/icons.sh
#
# tools/gpu/render_icons.py runs tools/icons/make_remote_icon.py with its output pointed at
# build/gpu/icons/new/ (gitignored, never /tmp) and copies the committed PNGs beside them;
# gpu_toolkit.imgdiff --pairs then compares each pair (SSIM and mean difference, its default
# thresholds) and writes a heatmap of each into build/gpu/icons/heat/. Fails when a committed icon is
# not what the tool draws: run `python3 tools/icons/make_remote_icon.py` and commit the PNGs, or fix
# the maps. Also says whether the files are byte for byte the same (the tool writes no metadata, so
# they should be).
#
# Skips (exit 77, "no GPU toolkit") where the maintainer's toolkit is not installed.
set -euo pipefail

# shellcheck source=tools/gpu/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT"

need_toolkit
dir="$GPU_BUILD/icons"
rm -rf "$dir"
mkdir -p "$dir"
gpu_python tools/gpu/render_icons.py "$dir" >/dev/null
rc=0
gpu_tool imgdiff --pairs "$dir/committed" "$dir/new" --out "$dir/heat" || rc=1
for png in "$dir"/committed/*.png; do
	if cmp -s "$png" "$dir/new/$(basename "$png")"; then
		echo "icons: $(basename "$png") is byte for byte what the tool draws"
	else
		echo "icons: $(basename "$png") differs in its bytes from what the tool draws"
	fi
done
exit "$rc"
