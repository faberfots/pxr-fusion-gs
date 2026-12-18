"""Check the exact external inventory before either Windows launch route."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat

RECEIPT = "package-receipt.json"
DIAGNOSTICS = {"qualification.json", "release-checks.log", "main-startup.log"}
REQUIRED = {"GSViewer.exe", "GSViewer.pck", "CREDITS.md", "LICENSE", "THIRD_PARTY_NOTICES.txt"}
HEX = re.compile(r"[0-9a-f]{64}")


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def unique_object(items):
    result = {}
    for key, value in items:
        if key in result:
            raise ValueError(f"Duplicate receipt key {key}")
        result[key] = value
    return result


def safe_relative(name):
    if not name or "\\" in name or ":" in name or any(
        p in {"", ".", ".."} or p.endswith((" ", ".")) for p in name.split("/")
    ):
        raise ValueError(f"Unsafe relative name {name!r}")
    return name


def regular(path):
    info = path.lstat()
    if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        raise ValueError(f"Package links are not allowed at {path.name}")
    if not (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode)):
        raise ValueError(f"Unexpected file type at {path.name}")
    return path


def inventory(root, production=False):
    """Enumerate actual paths first. Never follow a filename supplied by a receipt."""
    regular(root)
    files = {}
    seen = set()
    for folder, dirs, names in os.walk(root, onerror=raise_io_error):
        for leaf in dirs + names:
            path = regular(Path(folder) / leaf)
            name = safe_relative(path.relative_to(root).as_posix())
            if name.casefold() in seen:
                raise ValueError(f"Ambiguous Windows name {name}")
            seen.add(name.casefold())
            if leaf in dirs or name == RECEIPT or (not production and name in DIAGNOSTICS):
                continue
            files[name] = sha256(path)
    return dict(sorted(files.items()))


def raise_io_error(error):
    raise error


def verify(package, pinned_digest=None):
    regular(package)
    path = regular(package / RECEIPT)
    data = path.read_bytes()
    if pinned_digest is not None and hashlib.sha256(data).hexdigest() != pinned_digest.lower():
        raise ValueError("Receipt differs from the independently supplied digest")
    receipt = json.loads(data, object_pairs_hook=unique_object)
    expected = receipt.get("files")
    if not isinstance(expected, dict) or not REQUIRED <= expected.keys():
        raise ValueError("Incomplete package receipt")
    for name, digest in expected.items():
        safe_relative(name)
        if not isinstance(digest, str) or not HEX.fullmatch(digest):
            raise ValueError(f"Invalid digest for {name}")
    if expected["GSViewer.exe"] != receipt.get("engine_sha256"):
        raise ValueError("Conflicting executable digests")
    production = receipt.get("production", False)
    if production and (receipt.get("entry_point") != "res://main.tscn" or
                       receipt.get("engine_kind") != "release-template"):
        raise ValueError("Invalid production entry or engine")
    actual = inventory(package, production)
    if actual != expected:
        differing = sorted(k for k in actual.keys() | expected.keys() if actual.get(k) != expected.get(k))
        raise ValueError("Missing, changed or unexpected package files: " + ", ".join(differing[:6]))
    return receipt


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", type=Path, required=True)
    parser.add_argument("--receipt-sha256", help="Digest from a separate trusted build record")
    args = parser.parse_args()
    try:
        record = verify(args.package, args.receipt_sha256)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print("Verified", len(record["files"]), "files against the package receipt.")
