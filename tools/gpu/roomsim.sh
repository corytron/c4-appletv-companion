#!/usr/bin/env bash
# The room logic's Monte Carlo on the GPU (docs/gpu-checks.md): gpu_toolkit.roomsim, the maintainer's
# vectorized model of room.lua's timers and states, over a million trials, failing on any invariant
# violation among the trials that lost no power push. wake_after_sleep is accepted: it is the
# residual of the owner's 2 s wanted-wake window (#52), a cancelled Sleep plus a select and a remote
# sleep within 2 s; the simulator reports it without failing. awake_after_off is accepted too: its
# residual is a remote wake pressed less than about 1 s before a Room Off, before the box shows any
# sign of the wake, which the driver cannot see (docs/edge-cases-control4.md C1b; ~0.04 % of trials;
# accepted by the owner 2026-12-15).
#
# Usage: tools/gpu/roomsim.sh [--trials N] [--seed S]   (default 1000000 and 1, ROOMSIM_TRIALS too)
#
# Skips (exit 77) where the maintainer's toolkit is not installed ("no GPU toolkit") and where its
# roomsim does not have --fail-on-violation yet, which the check needs to fail on a violation.
set -euo pipefail

# shellcheck source=tools/gpu/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT"

trials="${ROOMSIM_TRIALS:-1000000}"
seed=1
while [[ $# -gt 0 ]]; do
	case "$1" in
		--trials)
			trials="$2"
			shift 2
			;;
		--seed)
			seed="$2"
			shift 2
			;;
		*)
			echo "usage: tools/gpu/roomsim.sh [--trials N] [--seed S]" >&2
			exit 2
			;;
	esac
done

need_toolkit
if ! grep -q -- '--accept' "$GPU_TOOLKIT/gpu_toolkit/roomsim.py" 2>/dev/null; then
	skip "the toolkit's roomsim has no --fail-on-violation --accept yet"
fi
gpu_tool roomsim --trials "$trials" --seed "$seed" --fail-on-violation --accept wake_after_sleep,awake_after_off
