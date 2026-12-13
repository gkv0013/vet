#!/usr/bin/env python3
"""Package source and documentation, excluding dependencies, local secrets and data."""
from pathlib import Path
import zipfile
import sys

root = Path(__file__).resolve().parents[1]
destination = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else root.parent / 'Veterinary_Workspace_Source.zip'
excluded = {'.git', 'node_modules', 'target', 'dist', '.angular', '__pycache__', 'test-results', 'test-artifacts', 'playwright-report', '.local', 'backups'}
with zipfile.ZipFile(destination, 'w', zipfile.ZIP_DEFLATED) as archive:
    for path in sorted(root.rglob('*')):
        if not path.is_file():
            continue
        relative = path.relative_to(root)
        if any(part in excluded for part in relative.parts):
            continue
        if path.name.startswith('.env') and path.name != '.env.example':
            continue
        if path.suffix in {'.log', '.pyc'} or path == destination:
            continue
        archive.write(path, 'veterinary-app/' + relative.as_posix())
print(destination)

