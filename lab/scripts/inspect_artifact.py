#!/usr/bin/env python3
"""Read-only inspection of an explicitly identified local publication artifact."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import sys

from publication_checks import check_output

DIGEST = re.compile(r"[0-9a-f]{64}")


def sha256_file(path: Path) -> str:
    if path.is_symlink() or not path.is_file():
        raise ValueError("Expected a regular file, not a symbolic link")
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def checked_digest(path, expected):
    if not DIGEST.fullmatch(expected):
        raise ValueError("Expected SHA-256 must be 64 lower-case hexadecimal digits")
    digest = sha256_file(path)
    if digest != expected:
        raise ValueError("File identity does not match the requested SHA-256")
    return digest


def inspect_artifact(artifact, digest, sources):
    """Detect stale, malformed or changing bytes; never certify mathematical meaning."""
    observed = checked_digest(artifact, digest)
    source_digests = [checked_digest(path, expected) for path, expected in sources]
    check_output(artifact)
    checked_digest(artifact, observed)
    for (path, _), expected in zip(sources, source_digests, strict=True):
        checked_digest(path, expected)
    return {
        "schemaVersion": 1,
        "status": "STRUCTURE_VALID",
        "artifact": {
            "sha256": observed,
            "format": artifact.suffix.lower().lstrip("."),
        },
        "sources": [{"sha256": value} for value in source_digests],
        "identityVerified": True,
        "declaredSourceIdentitiesVerified": bool(sources),
        "renderSourceRelationshipVerified": False,
        "mathCorrectnessVerified": False,
        "visualQualityVerified": False,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path)
    parser.add_argument("--sha256", required=True, help="Expected immutable artifact identity")
    parser.add_argument("--source", action="append", nargs=2, default=[],
                        metavar=("PATH", "SHA256"), help="Optional declared source identity")
    args = parser.parse_args()
    try:
        sources = [(Path(path), expected) for path, expected in args.source]
        result = inspect_artifact(args.artifact, args.sha256, sources)
    except (OSError, ValueError) as exc:
        print(json.dumps({"schemaVersion": 1, "status": "HOLD", "reason": str(exc),
                          "identityVerified": False, "mathCorrectnessVerified": False},
                         ensure_ascii=False))
        return 1
    print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
