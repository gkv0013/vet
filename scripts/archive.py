"""Copy a verified dump to an independently configured encrypted restic repository."""
import argparse
import hashlib
import os
import subprocess
import tempfile
from pathlib import Path


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.hexdigest()


def verify(archive):
    expected = archive.with_suffix(".dump.sha256").read_text().split()[0]
    if digest(archive) != expected:
        raise RuntimeError("Backup digest does not match")
    return expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    args = parser.parse_args()
    path = args.archive.resolve(strict=True)
    if path.suffix != ".dump" or not os.environ.get("RESTIC_REPOSITORY") or not os.environ.get("RESTIC_PASSWORD_FILE"):
        parser.error("Provide a verified .dump, RESTIC_REPOSITORY and RESTIC_PASSWORD_FILE")
    expected = verify(path)
    subprocess.run(["restic", "backup", "--tag", expected, "--", path.name, path.name+".sha256"],
                   cwd=path.parent, check=True)
    with tempfile.TemporaryDirectory() as target:
        subprocess.run(["restic", "restore", "latest", "--tag", expected, "--target", target], check=True)
        restored, = Path(target).rglob("*.dump")
        if verify(restored) != expected:
            raise RuntimeError("Encrypted restore verification failed")
    print("Archive restored and verified successfully")


if __name__ == "__main__":
    main()
