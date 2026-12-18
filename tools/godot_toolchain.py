"""Single editor and template pin for both qualification jobs."""
import os
from pathlib import Path
import re

VERSION = "4.8.0"
RELEASE = VERSION.removesuffix(".0")


def verify_project(root):
    project = (root / "project.godot").read_text(encoding="utf-8")
    feature = re.search(r'^config/features=PackedStringArray\("([^"]+)"', project, re.M)
    if not feature or feature[1] != VERSION.rsplit(".", 1)[0]:
        raise SystemExit("project.godot and tools/godot_toolchain.py disagree on the Godot series")


if __name__ == "__main__":
    verify_project(Path(__file__).resolve().parents[1])
    variables = f"GODOT_VERSION={VERSION}\nGODOT_TEMPLATE_DIR={RELEASE}.stable\n"
    print(variables, end="")
    if "GITHUB_ENV" in os.environ:
        with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as output:
            output.write(variables)
