#!/usr/bin/env python3
"""Draw the driver's icons with tools/icons/make_remote_icon.py into another directory (docs/gpu-checks.md).

  render_icons.py OUT_DIR

Runs the icon tool unchanged, with its output paths pointed at OUT_DIR (which must be under the
repository's build/, as the tool prints its paths relative to the repository): OUT_DIR/new/ gets the
16 px, 32 px and 512 px PNGs under their committed names, and OUT_DIR/committed/ a copy of the committed
PNGs, so that gpu_toolkit.imgdiff --pairs can compare the two trees. Needs Pillow, which the GPU
toolkit's Python has (tools/gpu/icons.sh runs this with it).
"""

import importlib.util
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "tools/icons/make_remote_icon.py"


def main(argv):
    if len(argv) != 1:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    out = Path(argv[0]).resolve()
    if ROOT / "build" not in out.parents:
        print("render_icons.py: OUT_DIR must be under build/", file=sys.stderr)
        return 2
    spec = importlib.util.spec_from_file_location("make_remote_icon", TOOL)
    tool = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tool)
    committed = {name: getattr(tool, name) for name in ("OUT_16", "OUT_32", "OUT_512")}
    for name, path in committed.items():
        setattr(tool, name, out / "new" / path.name)
    tool.OUT_REVIEW = out / "icon_review.png"
    tool.main()
    (out / "committed").mkdir(parents=True, exist_ok=True)
    for path in committed.values():
        shutil.copyfile(path, out / "committed" / path.name)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
