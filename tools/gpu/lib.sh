# shellcheck shell=bash
# Shared by the GPU hooks of tools/gpu/ (docs/gpu-checks.md): where the
# maintainer's GPU toolkit is, how to run its Python, and how a hook says
# "skip". Sourced, never run.
#
# GPU_TOOLKIT (environment): the toolkit's checkout, default
# ~/projects/gpu-toolkit. A hook runs only where "$GPU_TOOLKIT/.venv/bin/python"
# exists (the maintainer's machine); anywhere else, CI included, it prints why
# and exits with SKIP_STATUS, which tools/check.sh reports as
# "skip <name> (<reason>)" and counts as a pass, also under --strict.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GPU_TOOLKIT="${GPU_TOOLKIT:-$HOME/projects/gpu-toolkit}"
GPU_PY="$GPU_TOOLKIT/.venv/bin/python"
SKIP_STATUS=77
# Scratch space of the hooks: under the repository's gitignored build/, never
# /tmp (a small shared tmpfs on the maintainer's machine).
# shellcheck disable=SC2034 # used by the scripts that source this file
GPU_BUILD="$ROOT/build/gpu"

# Print the reason as the last line and exit with SKIP_STATUS.
skip() {
	echo "$1"
	exit "$SKIP_STATUS"
}

# Skip unless the toolkit's Python is there.
need_toolkit() {
	if [[ ! -x "$GPU_PY" ]]; then
		skip "no GPU toolkit"
	fi
}

# Run one of the toolkit's modules: gpu_tool <module> [args...]. The toolkit is
# not installed into its venv, so its checkout goes on PYTHONPATH.
gpu_tool() {
	local module="$1"
	shift
	PYTHONPATH="$GPU_TOOLKIT${PYTHONPATH:+:$PYTHONPATH}" "$GPU_PY" -m "gpu_toolkit.$module" "$@"
}

# Run a script of tools/gpu/ with the toolkit's Python (and its modules
# importable): gpu_python <script> [args...].
gpu_python() {
	PYTHONPATH="$GPU_TOOLKIT${PYTHONPATH:+:$PYTHONPATH}" "$GPU_PY" "$@"
}

# How many processes to run at once: JOBS, else every core.
jobs_count() {
	if [[ -n "${JOBS:-}" ]]; then
		echo "$JOBS"
	else
		nproc 2>/dev/null || echo 1
	fi
}
