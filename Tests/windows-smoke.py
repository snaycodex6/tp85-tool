"""Launch the Mac-built Windows application without opening a real printer."""
import json
import os
from pathlib import Path
import subprocess

app = Path(os.environ["TP85_TEST_BINARY"]).resolve()
result = subprocess.run([str(app), "--request"], input=b'{"action":"detect_usb"}',
                        check=True, stdout=subprocess.PIPE, timeout=30)
response = json.loads(result.stdout)
if response["ok"] is not True or not isinstance(response["data"]["devices"], list):
    raise RuntimeError("Échec du recensement USB.")
print("Détection passive USB validée.")
subprocess.run([str(app), "--check-transfers"], check=True, timeout=30)
print("Clé de mise à jour, version et transferts simulés sur canal local validés.", flush=True)
subprocess.run([str(app), "--check-window"], check=True, timeout=50)
print("Démarrage WebView2 validé.")
