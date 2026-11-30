#!/usr/bin/env python3
"""Apply the reviewed XCross Mobile extension to the exact XCross CLI v1.5.4.

Checks every source hash before writing. Original v1.5.4 and the exact prior
XCross Mobile integration can be upgraded. Re-running is safe; unknown local
changes are refused before anything is written.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid


HERE = Path(__file__).resolve().parent
PROJECT = HERE.parent
MANIFEST = HERE / "xcross-v1.5.4-changes.json"


class IntegrationError(Exception):
    pass


def normalize(data):
    return data.decode("utf-8").replace("\r\n", "\n")


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def patched_text(content, specification):
    original = normalize(content)
    current = digest(original)
    if current == specification["patched_sha256"]:
        return original
    changes = specification["changes"]
    if current != specification["original_sha256"]:
        upgrades = [entry for entry in specification.get("upgrades", []) if entry["from_sha256"] == current]
        if len(upgrades) != 1:
            raise IntegrationError(
                f"{specification['name']} no coincide con XCross CLI v1.5.4 "
                "(57f43a6) ni con una integracion XCross Mobile reconocida. "
                "Puede contener cambios locales. No se ha sobrescrito."
            )
        changes = upgrades[0]["changes"]
    patched = original
    for change in changes:
        if patched.count(change["old"]) != 1:
            raise IntegrationError("No se encontro un unico punto para aplicar el cambio.")
        patched = patched.replace(change["old"], change["new"], 1)
    if digest(patched) != specification["patched_sha256"]:
        raise IntegrationError("La comprobacion del parche no coincide. No se ha escrito ningun archivo.")
    return patched


def resolve_target(value):
    if value:
        root = Path(value).expanduser().resolve()
    elif os.name == "nt" and os.environ.get("LOCALAPPDATA"):
        root = Path(os.environ["LOCALAPPDATA"]) / "Programs" / "XCrossCLI"
    else:
        raise IntegrationError("Indica --target con la carpeta de XCross CLI.")
    if (root / "windows" / "windows-cli.ps1").is_file():
        root = root / "windows"
    if not (root / "windows-cli.ps1").is_file() or not (root / "xcm.cmd").is_file():
        raise IntegrationError("La carpeta no contiene una instalacion completa de XCross CLI para Windows.")
    return root


def plan_changes(root):
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    planned = {}
    for specification in manifest["files"]:
        path = root / specification["name"]
        # The remote downloader is present in a source checkout only; it is
        # intentionally not installed by the upstream global installer.
        if specification["name"] == "xcm-install.ps1" and not path.exists():
            continue
        if not path.is_file() or path.is_symlink():
            raise IntegrationError(f"Falta un archivo regular requerido: {path.name}")
        before = path.read_bytes()
        after = patched_text(before, specification).encode("utf-8")
        if normalize(before) != normalize(after):
            planned[path.name] = after
    for filename in ("mobile_workflow.py", "mobile_build.py", "xcm-mobile.ps1"):
        source = PROJECT / "cli" / filename
        after = source.read_bytes()
        target = root / filename
        if target.is_symlink():
            raise IntegrationError(f"El destino {filename} es un enlace; se cancela la instalacion.")
        if target.exists() and not target.is_file():
            raise IntegrationError(f"El destino {filename} no es un archivo regular.")
        before = target.read_bytes() if target.exists() else None
        if before is not None and normalize(before) != normalize(after):
            recognized = manifest.get("helper_previous_sha256", {}).get(filename, [])
            if digest(normalize(before)) not in recognized:
                raise IntegrationError(
                    f"{filename} contiene cambios locales o una version no reconocida. "
                    "No se ha sobrescrito ningun archivo."
                )
        if before is None or normalize(before) != normalize(after):
            planned[filename] = after
    return planned


def validate_staged(stage, names):
    for name in names:
        path = stage / name
        if name.endswith(".py"):
            compile(path.read_bytes(), str(path), "exec")
        elif name.endswith(".ps1") and os.name == "nt":
            # A static PowerShell script reads the filename from the environment
            # so quotes, ampersands and spaces in local paths stay data.
            environment = dict(os.environ, XCM_MOBILE_PARSE_FILE=str(path))
            script = (
                "$tokens=$null; $errors=$null; "
                "[void][System.Management.Automation.Language.Parser]::ParseFile("
                "$env:XCM_MOBILE_PARSE_FILE,[ref]$tokens,[ref]$errors); "
                "if ($errors.Count) { $errors | Out-String | Write-Error; exit 1 }; exit 0"
            )
            result = subprocess.run(
                ["powershell.exe", "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script],
                env=environment, capture_output=True, text=True, check=False,
            )
            if result.returncode:
                raise IntegrationError(f"PowerShell rechazo la sintaxis de {name}. No se modifico la instalacion.")


def apply_changes(root, planned):
    if not planned:
        print("[OK] XCross Mobile ya esta integrada con estos mismos archivos.")
        return None
    # A stage on the destination volume allows atomic file replacement.
    with tempfile.TemporaryDirectory(prefix="xcm-mobile-stage-", dir=root) as temporary:
        stage = Path(temporary)
        for name, content in planned.items():
            (stage / name).write_bytes(content)
        validate_staged(stage, planned)
        backup = root / "xcross-mobile-backups" / (
            datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + uuid.uuid4().hex[:8]
        )
        backup.mkdir(parents=True)
        originals = {}
        for name in planned:
            path = root / name
            originals[name] = path.read_bytes() if path.exists() else None
            if path.exists():
                shutil.copy2(path, backup / name)
        (backup / "changes.json").write_text(json.dumps({"files": list(planned), "created": [key for key, value in originals.items() if value is None]}, indent=2), encoding="utf-8")
        applied = []
        try:
            for name in planned:
                os.replace(stage / name, root / name)
                applied.append(name)
        except OSError:
            for name in reversed(applied):
                path = root / name
                if originals[name] is None:
                    path.unlink(missing_ok=True)
                else:
                    restore = stage / name
                    restore.write_bytes(originals[name])
                    os.replace(restore, path)
            raise
    print(f"[OK] Integracion instalada. Copia de seguridad: {backup}")
    return backup


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", help="Repositorio XCross CLI, su carpeta windows, o instalacion global.")
    parser.add_argument("--check", action="store_true", help="Validar version y mostrar cambios sin escribir.")
    args = parser.parse_args(argv)
    try:
        root = resolve_target(args.target)
        planned = plan_changes(root)
        if args.check:
            print("[OK] Revision compatible. Archivos por instalar: " + (", ".join(planned) or "ninguno"))
        else:
            apply_changes(root, planned)
            print("Integracion XCross Mobile 0.2.0 lista.")
            print("Codigo fuente local: xcm deps, despues xcm build (WSL/xtool).")
            print("IPA compilada: xcm mobile setup .\\dist\\XCrossMobile.ipa")
        return 0
    except (IntegrationError, OSError, ValueError, SyntaxError) as error:
        print(f"[X] {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
