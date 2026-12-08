#!/usr/bin/env bash
# GPU fuzzing of the driver's OPACK and TLV8 decoders (docs/gpu-checks.md).
#
# Usage: tools/gpu/fuzz.sh [--count N] [--seed S]
#
# gpu_toolkit.fuzzgen generates N structure-aware inputs a format (default 100000, FUZZ_COUNT too;
# valid OPACK values with pointers, endless lists and dicts and the deepest nesting, HAP TLV8 item
# lists) and mutates them on the GPU (bit flips, random and "interesting" bytes, truncation) into
# build/gpu/fuzz/ (gitignored). tools/gpu/fuzz_runner.lua then decodes them with
# src/appletv_companion/atv/opack.lua and tlv8.lua, one lua5.1 process a core. Fails when a decoder
# raises (or returns nil without a reason) instead of returning nil and a reason. The seed (FUZZ_SEED,
# default a new random one each run) is printed, so a finding can be run again.
#
# Skips (exit 77, "no GPU toolkit") where the maintainer's toolkit is not installed.
set -euo pipefail

# shellcheck source=tools/gpu/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT"

count="${FUZZ_COUNT:-100000}"
seed="${FUZZ_SEED:-$((RANDOM * 32768 + RANDOM))}"
while [[ $# -gt 0 ]]; do
	case "$1" in
		--count)
			count="$2"
			shift 2
			;;
		--seed)
			seed="$2"
			shift 2
			;;
		*)
			echo "usage: tools/gpu/fuzz.sh [--count N] [--seed S]" >&2
			exit 2
			;;
	esac
done

need_toolkit
if ! command -v lua5.1 >/dev/null 2>&1; then
	skip "lua5.1 not installed"
fi

dir="$GPU_BUILD/fuzz"
rm -rf "$dir"
mkdir -p "$dir"
workers="$(jobs_count)"
rc=0
echo "fuzz: seed $seed, $count inputs a format, $workers decoders at once"
for format in opack tlv8; do
	start=$SECONDS
	gpu_tool fuzzgen --format "$format" --count "$count" --seed "$seed" --mutate --out "$dir/$format.bin" >/dev/null
	generated=$SECONDS
	pids=()
	for ((w = 0; w < workers; w++)); do
		lua5.1 tools/gpu/fuzz_runner.lua src/appletv_companion "atv.$format" "$dir/$format.bin" "$w" "$workers" \
			>"$dir/$format.$w.out" 2>"$dir/$format.$w.err" &
		pids+=($!)
	done
	for pid in "${pids[@]}"; do
		wait "$pid" || rc=1
	done
	read -r n decoded errors raised < <(cat "$dir/$format".*.out | awk '{n += $1; d += $2; e += $3; r += $4} END {print n, d, e, r}')
	echo "fuzz $format: $n inputs (generated in $((generated - start)) s, decoded in $((SECONDS - generated)) s):" \
		"$decoded decoded, $errors refused with a reason, $raised raised"
	if [[ "$raised" -ne 0 ]]; then
		rc=1
		cat "$dir/$format".*.err | grep '^RAISED' | head -n 5 | cut -c 1-400
	fi
	if cat "$dir/$format".*.err | grep -qv '^RAISED'; then
		rc=1
		cat "$dir/$format".*.err | grep -v '^RAISED' | head -n 5
	fi
done
if [[ "$rc" -ne 0 ]]; then
	echo "fuzz: a decoder raised or a runner failed (seed $seed: FUZZ_SEED=$seed tools/gpu/fuzz.sh runs it again)"
fi
exit "$rc"
