#!/usr/bin/env python3
"""Prepare and verify the pinned Swift dependency graph for a local iOS build.

This downloads public dependency sources and binary artifacts. It never uploads
the project, contacts GitHub Actions, signs in, or handles Apple credentials.
All changes are confined to generated caches and an edited dependency copy.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
ACTIVE_IDENTITIES = frozenset({
    "anisettekit", "codesignkit", "gsacryptokit", "libdeflate",
    "remotepairingkit", "swift-asn1", "swift-crypto", "zipfoundation",
})
LOCAL_PATHS = {
    "sidesign": "Dependencies/SideSign", "minimuxer": "Dependencies/minimuxer",
    "common": "Dependencies/minimuxer/Common", "devicegateway": "Dependencies/minimuxer/DeviceGateway",
}
ANISETTE_REVISION = "db8b41022697b6c19be8a5f01a1ce834145a2a26"
ANISETTE_MANIFEST_SHA256 = "a8ea2defa17b0f943ef824578146381bda02665a24a61fe00dd28254cf5b4b85"
ANISETTE_OLD = "#if canImport(Darwin)\n"
ANISETTE_NEW = ("// XCross: manifests run on the Linux host; this edited copy targets iOS.\n"
                "#if canImport(Darwin) || os(Linux)\n")


class PreparationError(Exception):
    pass


def run(arguments, *, cwd=None, capture=True):
    try:
        result = subprocess.run(
            [str(item) for item in arguments], cwd=cwd, check=False,
            text=True, encoding="utf-8", errors="replace",
            stdout=subprocess.PIPE if capture else None,
            stderr=subprocess.PIPE if capture else None,
            env=dict(os.environ, GIT_TERMINAL_PROMPT="0"),
        )
    except FileNotFoundError as error:
        raise PreparationError(f"Falta {arguments[0]}. Ejecuta primero xcm deps.") from error
    if result.returncode:
        detail = (result.stderr or result.stdout or "").strip()[-2400:]
        raise PreparationError(f"{arguments[0]} terminó con código {result.returncode}.\n{detail}")
    return result.stdout or ""


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def atomic_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                     prefix=path.name + ".", delete=False) as temporary:
        json.dump(value, temporary, indent=2)
        temporary.write("\n")
        temporary_path = Path(temporary.name)
    try:
        os.replace(temporary_path, path)
    finally:
        temporary_path.unlink(missing_ok=True)


def load_pins(project):
    lock = json.loads((project / "upstream.lock.json").read_text(encoding="utf-8"))
    resolution = project / lock["swiftPackageLock"]["path"]
    if sha256(resolution.read_bytes()) != lock["swiftPackageLock"]["sha256"]:
        raise PreparationError("El lock de procedencia cambió; revisa sus revisiones antes de compilar.")
    source = json.loads(resolution.read_text(encoding="utf-8"))
    pins = {}
    for pin in source["pins"]:
        identity = pin["identity"]
        if identity not in ACTIVE_IDENTITIES:
            continue
        revision = pin["state"].get("revision", "")
        if identity in pins or not re.fullmatch(r"[0-9a-f]{40}", revision):
            raise PreparationError("El lock no contiene revisiones Git únicas e inmutables.")
        if not re.fullmatch(r"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", pin["location"]):
            raise PreparationError("Una dependencia no tiene la URL pública esperada.")
        pins[identity] = pin
    if set(pins) != ACTIVE_IDENTITIES or pins["anisettekit"]["state"]["revision"] != ANISETTE_REVISION:
        raise PreparationError("Las dependencias no corresponden a la revisión auditada del motor.")
    return pins, lock["swiftPackageLock"]["sha256"]


def verify_vendored(project):
    lock = json.loads((project / "upstream.lock.json").read_text(encoding="utf-8"))
    entries = lock["vendoredPackages"]
    if {item["path"] for item in entries} != {"Dependencies/SideSign", "Dependencies/minimuxer"}:
        raise PreparationError("Las rutas del motor incluido no son las esperadas.")
    for entry in entries:
        directory = project / entry["path"]
        digest = hashlib.sha256()
        for child in sorted(directory.rglob("*"), key=lambda path: path.relative_to(directory).parts):
            relative = child.relative_to(directory)
            if any(part in {".git", "__pycache__", ".build"} for part in relative.parts):
                continue
            if not (child.is_file() or child.is_symlink()):
                continue
            digest.update(relative.as_posix().encode() + b"\0")
            digest.update(os.readlink(child).encode() if child.is_symlink() else child.read_bytes())
            digest.update(b"\0")
        if digest.hexdigest() != entry["treeSha256"]:
            raise PreparationError(f"Las fuentes incluidas de {entry['path']} cambiaron respecto a su lock.")


def patch_anisette_manifest(original):
    if sha256(original) != ANISETTE_MANIFEST_SHA256:
        raise PreparationError("El manifiesto de AnisetteKit no coincide con la revisión auditada.")
    text = original.decode("utf-8")
    if text.count(ANISETTE_OLD) != 1:
        raise PreparationError("No se encontró exactamente una condición Darwin para Unicorn.")
    return text.replace(ANISETTE_OLD, ANISETTE_NEW, 1).encode("utf-8")


def mirror_refs(pin):
    revision = pin["state"]["revision"]
    refs = {"refs/heads/xcross-pinned": revision}
    for field, namespace in (("branch", "heads"), ("version", "tags")):
        value = pin["state"].get(field)
        if value:
            if not re.fullmatch(r"[A-Za-z0-9_.-]+", value):
                raise PreparationError("El lock contiene una referencia Git no admitida.")
            refs[f"refs/{namespace}/{value}"] = revision
    return refs


def mirror_path(project, pin):
    # SwiftPM uses the mirrored URL's last component as a dependency's default
    # name. Preserve its case so upstream by-name products remain resolvable.
    name = pin["location"].rsplit("/", 1)[-1].removesuffix(".git")
    return project / ".xcross-local/mirrors" / (name + ".git")


def check_mirror(path, pin):
    if path.is_symlink() or not path.is_dir():
        raise PreparationError(f"Caché Git inválida: {path.name}")
    refs = run(["git", "-C", path, "for-each-ref", "--format=%(refname) %(objectname)"])
    actual = dict(line.split(" ", 1) for line in refs.splitlines())
    if actual != mirror_refs(pin):
        raise PreparationError(f"La caché fijada de {pin['identity']} cambió. Retírala y vuelve a preparar.")


def prepare_mirrors(project, pins):
    directory = project / ".xcross-local/mirrors"
    directory.mkdir(parents=True, exist_ok=True)
    for identity, pin in sorted(pins.items()):
        destination = mirror_path(project, pin)
        previous = directory / (identity + ".git")
        if not destination.exists() and previous.exists():
            check_mirror(previous, pin)
            os.replace(previous, destination)
        if destination.exists() or destination.is_symlink():
            check_mirror(destination, pin)
            continue
        print(f"Descargando fuente fijada: {identity} ({pin['state']['revision'][:12]})", flush=True)
        with tempfile.TemporaryDirectory(prefix=identity + "-", dir=directory) as temporary:
            stage = Path(temporary) / "source.git"
            run(["git", "init", "--bare", stage])
            run(["git", "-c", "credential.helper=", "-C", stage, "fetch", "--depth=1", "--no-tags",
                 pin["location"], pin["state"]["revision"]])
            for reference, revision in mirror_refs(pin).items():
                run(["git", "-C", stage, "update-ref", reference, revision])
            run(["git", "-C", stage, "symbolic-ref", "HEAD", "refs/heads/xcross-pinned"])
            check_mirror(stage, pin)
            os.replace(stage, destination)


def expected_mirrors(project, pins):
    entries = []
    for identity, pin in sorted(pins.items()):
        original = pin["location"].removesuffix(".git")
        mirror = mirror_path(project, pin).as_uri()
        for url in (original, original + ".git"):
            entries.append({"original": url, "mirror": mirror})
    return {"version": 1, "object": entries}


def configure_mirrors(project, pins, verify=False):
    path = project / ".swiftpm/configuration/mirrors.json"
    expected = expected_mirrors(project, pins)
    if path.is_symlink():
        raise PreparationError("La configuración de mirrors no puede ser un enlace.")
    if path.exists():
        actual = json.loads(path.read_text(encoding="utf-8"))
        if actual != expected:
            old_entries = actual.get("object", []) if isinstance(actual, dict) else []
            old_map = {item.get("original"): item.get("mirror", "") for item in old_entries if isinstance(item, dict)}
            new_map = {item["original"]: item["mirror"] for item in expected["object"]}
            if (not verify and set(old_map) == set(new_map)
                    and all(old_map[key].casefold() == value.casefold() for key, value in new_map.items())):
                atomic_json(path, expected)
            else:
                raise PreparationError("Hay otros mirrors SwiftPM en este proyecto. Consérvalos aparte antes de preparar esta compilación.")
    elif verify:
        raise PreparationError("Faltan los mirrors de las dependencias fijadas.")
    else:
        atomic_json(path, expected)


def verify_resolved(project, pins):
    path = project / "Package.resolved"
    data = json.loads(path.read_text(encoding="utf-8"))
    actual = {}
    for pin in data.get("pins", []):
        identity = pin.get("identity")
        if identity in actual:
            raise PreparationError("Package.resolved contiene una dependencia duplicada.")
        actual[identity] = pin
    # SwiftPM may omit an edited package from Package.resolved. Its original
    # commit and only permitted modification are checked directly below.
    required = ACTIVE_IDENTITIES - {"anisettekit"}
    if not required.issubset(actual) or set(actual) - ACTIVE_IDENTITIES:
        raise PreparationError("La resolución contiene dependencias inesperadas o incompletas.")
    for identity, pin in actual.items():
        if pin.get("state", {}).get("revision") != pins[identity]["state"]["revision"]:
            raise PreparationError(f"Se intentó usar otra revisión de {identity}; no se publicará la IPA.")


def write_portable_resolution(project, pins):
    # Keep machine-specific file:// mirror URLs out of the distributable lock.
    # Unused pins from the old Xcode UI remain in its original upstream lock.
    atomic_json(project / "Package.resolved", {"version": 2, "pins": [pins[key] for key in sorted(pins)]})


def edit_anisette(project, pins):
    destination = project / "Packages/AnisetteKit"
    mirror = mirror_path(project, pins["anisettekit"])
    original = run(["git", "-C", mirror, "show", ANISETTE_REVISION + ":Package.swift"]).encode("utf-8")
    patched = patch_anisette_manifest(original)
    if destination.is_symlink():
        raise PreparationError("La copia editable de AnisetteKit no puede ser un enlace.")
    if not destination.exists():
        run(["swift", "package", "-q", "edit", "anisettekit", "--path", destination], cwd=project, capture=False)
    else:
        verify_checkout(destination, pins["anisettekit"], patched_manifest=patched, allow_original=True)
        # A cleared .build directory loses its edit registration. Re-register
        # this existing, verified copy only if the current graph does not use it.
        graph = dependency_graph(project)
        anisette = graph.get("anisettekit")
        if not anisette or Path(anisette["path"]).resolve() != destination.resolve():
            run(["swift", "package", "-q", "edit", "anisettekit", "--path", destination], cwd=project, capture=False)
    (destination / "Package.swift").write_bytes(patched)
    return patched


def dependency_graph(project):
    output = project / ".xcross-local/dependency-graph.json"
    output.parent.mkdir(parents=True, exist_ok=True)
    run(["swift", "package", "-q", "show-dependencies", "--format", "json", "-o", output], cwd=project, capture=False)
    graph = json.loads(output.read_text(encoding="utf-8"))
    result = {}
    stack = [graph]
    while stack:
        node = stack.pop()
        identity = node.get("identity", node.get("name", "").lower())
        if identity in result and result[identity].get("path") != node.get("path"):
            raise PreparationError(f"Hay dos copias diferentes de {identity} en el grafo.")
        result[identity] = node
        stack.extend(node.get("dependencies", []))
    return result


def verify_checkout(path, pin, patched_manifest=None, allow_original=False):
    if path.is_symlink() or not path.is_dir():
        raise PreparationError(f"La fuente de {pin['identity']} no es una carpeta regular.")
    if run(["git", "-C", path, "rev-parse", "HEAD"]).strip() != pin["state"]["revision"]:
        raise PreparationError(f"Cambió el commit de {pin['identity']}.")
    status = run(["git", "-C", path, "status", "--porcelain=v1", "--untracked-files=all"])
    if patched_manifest is None:
        if status.strip():
            raise PreparationError(f"Hay cambios locales sin revisar en {pin['identity']}.")
    else:
        actual = (path / "Package.swift").read_bytes()
        permitted = actual == patched_manifest or (allow_original and sha256(actual) == ANISETTE_MANIFEST_SHA256)
        if not permitted or any(line != " M Package.swift" for line in status.splitlines()):
            raise PreparationError("AnisetteKit contiene cambios distintos del parche de Unicorn auditado.")


def verify_graph(project, pins, patched):
    graph = dependency_graph(project)
    roots = {identity for identity, node in graph.items() if Path(node["path"]).resolve() == project}
    if (len(roots) != 1 or set(graph) - ACTIVE_IDENTITIES - set(LOCAL_PATHS) - roots
            or not ACTIVE_IDENTITIES.issubset(graph)):
        raise PreparationError("El grafo SwiftPM contiene fuentes inesperadas o incompletas.")
    for identity, relative in LOCAL_PATHS.items():
        if identity not in graph or Path(graph[identity]["path"]).resolve() != (project / relative).resolve():
            raise PreparationError(f"Cambió la ubicación del motor local {identity}.")
    for identity, pin in pins.items():
        path = Path(graph[identity]["path"]).resolve()
        expected_root = project / ("Packages" if identity == "anisettekit" else ".build/checkouts")
        if path.parent != expected_root.resolve():
            raise PreparationError(f"{identity} se resolvió fuera de la copia local esperada.")
        verify_checkout(path, pin, patched if identity == "anisettekit" else None)
    verify_resolved(project, pins)


def validate_resources(project):
    with (project / "Mobile/Resources/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    if (info.get("CFBundleIdentifier") != "com.xcross.mobile"
            or info.get("CFBundleExecutable") != "XCrossMobile"
            or info.get("MinimumOSVersion") != "17.0"):
        raise PreparationError("La identidad del target local no es la esperada.")
    if any(key in info for key in ("UIMainStoryboardFile", "UILaunchStoryboardName", "UIApplicationSceneManifest")):
        raise PreparationError("El target local no puede depender de storyboards ni de la escena heredada.")
    if info.get("UIFileSharingEnabled") is not True:
        raise PreparationError("El bootstrap USB requiere compartir Documents.")


def prepare(project, verify=False):
    project = project.expanduser().resolve()
    if not (project / "Package.swift").is_file() or not (project / "xtool.yml").is_file():
        raise PreparationError("Abre la raíz de XCross Mobile 0.2.0, donde están Package.swift y xtool.yml.")
    version = run(["swift", "--version"], cwd=project).strip()
    match = re.search(r"Swift version (\d+)\.(\d+)", version)
    if not match or tuple(map(int, match.groups())) < (6, 4):
        raise PreparationError("Se requiere Swift 6.4 o posterior para el backend SwiftBuild de xtool.")
    pins, source_lock = load_pins(project)
    verify_vendored(project)
    validate_resources(project)
    if not verify:
        prepare_mirrors(project, pins)
    else:
        for identity, pin in pins.items():
            check_mirror(mirror_path(project, pin), pin)
    configure_mirrors(project, pins, verify=verify)
    if not verify:
        write_portable_resolution(project, pins)
        print("Resolviendo paquetes con revisiones fijadas...", flush=True)
        run(["swift", "package", "-q", "resolve"], cwd=project, capture=False)
        patched = edit_anisette(project, pins)
    else:
        original = run(["git", "-C", mirror_path(project, pins["anisettekit"]),
                        "show", ANISETTE_REVISION + ":Package.swift"]).encode("utf-8")
        patched = patch_anisette_manifest(original)
    verify_graph(project, pins, patched)
    write_portable_resolution(project, pins)
    receipt = {
        "schemaVersion": 1,
        "backend": "xtool-local",
        "swiftVersion": version,
        "xtoolVersion": "1.24.0",
        "sourceLockSha256": source_lock,
        "dependencies": {key: value["state"]["revision"] for key, value in sorted(pins.items())},
        "patches": [{
            "package": "anisettekit", "file": "Package.swift", "upstreamRevision": ANISETTE_REVISION,
            "beforeSha256": ANISETTE_MANIFEST_SHA256, "afterSha256": sha256(patched),
            "reason": "Use the iOS Unicorn XCFramework when its manifest runs on Linux.",
        }],
    }
    atomic_json(project / ".xcross-local/preparation.json", receipt)
    print("[OK] Fuentes fijadas y parche de AnisetteKit verificados. No se ha compilado ni firmado la app.")
    return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, default=ROOT)
    parser.add_argument("--verify", action="store_true", help="Comprobar el grafo después del build sin modificar fuentes.")
    args = parser.parse_args()
    try:
        prepare(args.project, verify=args.verify)
    except (PreparationError, OSError, ValueError, KeyError) as error:
        print("[X] " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
