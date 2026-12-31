#!/usr/bin/env python3
"""Report byte contributions and check the Washington pack publication limit."""

import argparse
import json
import zipfile
from pathlib import Path


MAX_RELEASE_BYTES = 400_000_000


def release_size_report(path: Path) -> dict:
    with path.open("rb") as stream, zipfile.ZipFile(stream) as archive:
        size = stream.seek(0, 2)
        members = sorted(archive.infolist(), key=lambda entry: (-entry.compress_size, entry.filename))
        compressed_bytes = sum(entry.compress_size for entry in members)
        return {
            "archive": str(path),
            "archiveBytes": size,
            "releaseLimitBytes": MAX_RELEASE_BYTES,
            "passesSizeGate": size <= MAX_RELEASE_BYTES,
            "zipOverheadBytes": size - compressed_bytes,
            "installedMemberBytes": sum(entry.file_size for entry in members),
            "members": [
                {
                    "name": entry.filename,
                    "compressedBytes": entry.compress_size,
                    "installedBytes": entry.file_size,
                    "archivePercent": round(100 * entry.compress_size / size, 2),
                }
                for entry in members
            ],
        }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--report", type=Path, help="also save the JSON breakdown to this path")
    args = parser.parse_args()
    report = release_size_report(args.archive)
    text = json.dumps(report, indent=2) + "\n"
    if args.report:
        args.report.write_text(text, encoding="utf-8")
    print(text, end="")
    return 0 if report["passesSizeGate"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
