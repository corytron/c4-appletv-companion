#!/usr/bin/env bash
# The ChaCha20-Poly1305 oracle on the GPU (docs/gpu-checks.md): tests/spec/oracle_spec.lua over many
# more vectors than the committed tests/fixtures/oracle/chacha20poly1305.jsonl holds.
#
# Usage: tools/gpu/oracle.sh [--count N] [--fixture]
#   (default)    generate cryptovec's edge cases plus N random AEAD vectors (default 100000, ORACLE_COUNT
#                in the environment too) with tools/gpu/make_oracle.py on the GPU into
#                build/gpu/oracle/ (gitignored), split them into one shard a core and run the spec over
#                each shard at once (ORACLE_FILE); fails when any vector differs from the oracle
#   --fixture    regenerate the committed file instead (the same edge cases, 120 random vectors of at
#                most 200 bytes, seed 8439: the same bytes every time), then run the spec over it
#
# Skips (exit 77, "no GPU toolkit") where the maintainer's toolkit is not installed; tools/check.sh runs
# the default mode as its gpu-oracle check with ORACLE_COUNT=20000 unless ORACLE_COUNT is set.
set -euo pipefail

# shellcheck source=tools/gpu/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$ROOT"

count="${ORACLE_COUNT:-100000}"
fixture=no
while [[ $# -gt 0 ]]; do
	case "$1" in
		--count)
			count="$2"
			shift 2
			;;
		--fixture)
			fixture=yes
			shift
			;;
		*)
			echo "usage: tools/gpu/oracle.sh [--count N] [--fixture]" >&2
			exit 2
			;;
	esac
done

need_toolkit
if command -v luarocks >/dev/null 2>&1; then
	eval "$(luarocks --local --lua-version=5.1 path)"
fi

if [[ "$fixture" == yes ]]; then
	gpu_python tools/gpu/make_oracle.py --out tests/fixtures/oracle/chacha20poly1305.jsonl --random 120 --max-len 200
	busted tests/spec/oracle_spec.lua
	exit
fi

dir="$GPU_BUILD/oracle"
rm -rf "$dir"
mkdir -p "$dir"
start=$SECONDS
gpu_python tools/gpu/make_oracle.py --out "$dir/vectors.jsonl" --random "$count"
generated=$SECONDS
shards="$(jobs_count)"
split -n "l/$shards" -d -a 3 --additional-suffix=.jsonl "$dir/vectors.jsonl" "$dir/shard-"
pids=()
for shard in "$dir"/shard-*.jsonl; do
	if [[ ! -s "$shard" ]]; then
		continue
	fi
	ORACLE_FILE="$shard" busted -o plainTerminal tests/spec/oracle_spec.lua >"${shard%.jsonl}.log" 2>&1 &
	pids+=($!)
done
rc=0
for pid in "${pids[@]}"; do
	wait "$pid" || rc=1
done
for log in "$dir"/shard-*.log; do
	if ! grep -q " 0 failures / 0 errors" "$log"; then
		echo "== ${log#"$ROOT/"}"
		cat "$log"
	fi
done
echo "oracle: $(wc -l <"$dir/vectors.jsonl") vectors, generated in $((generated - start)) s, checked in ${#pids[@]} shards in $((SECONDS - generated)) s"
if [[ "$rc" -ne 0 ]]; then
	echo "oracle: the driver's Lua differs from the oracle (the shards above)"
fi
exit "$rc"
