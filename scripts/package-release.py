#!/usr/bin/env python3
"""Package the two sibling repositories without runtime data or credentials."""

import argparse
import hashlib
from pathlib import Path
import subprocess
import tarfile
import tempfile


def excluded(path: Path) -> bool:
    if "__pycache__" in path.parts or path.name.endswith(".pyc"):
        return True
    # Root upload directories are data. src/storage is application source.
    if path.parts[0] in {".git", ".agents", ".codex", ".aws", "node_modules", ".next", "storage", "backups"}:
        return True
    if path.parts[:2] == ("deploy", "backups"):
        return True
    if path.parts[:2] == ("deploy", "secrets") and path.name != ".gitkeep":
        return True
    if path.name.startswith(".env") and path.name != ".env.example":
        return True
    return path.name.endswith((".pem", ".key", ".dump", ".tar.gz"))


def main() -> None:
    workspace = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=workspace / "ecommerce-server-release.tar.gz")
    output = parser.parse_args().output.resolve()
    repositories = ["single-vendor-ecommerce-api", "single-vendor-ecom-frontend"]
    files = []
    for name in repositories:
        repository = workspace / name
        listing = subprocess.check_output(
            ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], cwd=repository
        )
        for raw in sorted(set(listing.split(b"\0"))):
            if not raw:
                continue
            relative = Path(raw.decode())
            source = repository / relative
            if excluded(relative) or not source.is_file():
                continue
            if not source.resolve().is_relative_to(repository):
                raise ValueError(f"Source escapes repository: {name}/{relative}")
            files.append((source, str(Path(name) / relative)))

    required = {
        "single-vendor-ecommerce-api/src/storage/storage.module.ts",
        "single-vendor-ecommerce-api/src/main.ts",
        "single-vendor-ecommerce-api/package-lock.json",
        "single-vendor-ecommerce-api/scripts/create-admin.cjs",
        "single-vendor-ecommerce-api/scripts/healthcheck.cjs",
        "single-vendor-ecommerce-api/deploy.sh",
        "single-vendor-ecommerce-api/deploy/compose.tunnel.yml",
        "single-vendor-ecommerce-api/deploy/compose.direct.yml",
        "single-vendor-ecommerce-api/deploy/MAC-MINI.md",
        "single-vendor-ecommerce-api/deploy/.env.example",
        "single-vendor-ecommerce-api/prisma/migrations/20261204000000_init/migration.sql",
        "single-vendor-ecom-frontend/pnpm-lock.yaml",
        "single-vendor-ecom-frontend/lib/shared-constants.ts",
    }
    missing = required - {name for _, name in files}
    if missing:
        raise ValueError(f"Incomplete release: {sorted(missing)}")

    with tempfile.NamedTemporaryFile(dir=output.parent, prefix=".release-", delete=False) as handle:
        temporary = Path(handle.name)
    try:
        with tarfile.open(temporary, "w:gz", compresslevel=9) as bundle:
            for source, name in files:
                bundle.add(source, arcname=name, recursive=False)
        with tarfile.open(temporary) as bundle:
            names = set(bundle.getnames())
            assert required <= names
            assert not any(excluded(Path(*Path(name).parts[1:])) for name in names)
        temporary.replace(output)
    finally:
        temporary.unlink(missing_ok=True)
    checksum = hashlib.sha256(output.read_bytes()).hexdigest()
    output.with_name(output.name + ".sha256").write_text(f"{checksum}  {output.name}\n")
    print(f"Created {output.name}: {len(files)} source/config files, {output.stat().st_size:,} bytes.")


if __name__ == "__main__":
    main()
