#!/usr/bin/env python3
"""Lanceur historique de TP85 Tool. Aucun serveur HTTP, aucun port à réserver."""
import json
from pathlib import Path
import subprocess
import sys

WINDOWS = sys.platform == "win32"
APP = Path(__file__).resolve().with_name("TP85Tool.exe" if WINDOWS else "TP85 Tool.app")
BINARY = APP if WINDOWS else APP / "Contents" / "MacOS" / "TP85Tool"
MISSING = f"{APP.name} manque à côté de ce lanceur. Extrayez la version complète de TP85 Tool."


def run_action(request, *, timeout=90):
    """L’interface et la ligne de commande partagent le moteur de la plateforme."""
    if not BINARY.is_file():
        raise RuntimeError(MISSING)
    result = subprocess.run(
        [str(BINARY), "--request"], input=json.dumps(request).encode("utf-8"),
        capture_output=True, timeout=timeout, check=False,
    )
    try:
        return json.loads(result.stdout)
    except (ValueError, UnicodeError) as exc:
        raise RuntimeError("Impossible de démarrer le moteur de TP85 Tool.") from exc


def main():
    if not BINARY.is_file():
        sys.exit(MISSING)
    subprocess.run([str(APP)] if WINDOWS else ["/usr/bin/open", str(APP)], check=True)


if __name__ == "__main__":
    main()
