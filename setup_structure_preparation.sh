#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
TOOLS_ENV="$HOME/.local/share/biotoolskit-dock/structure-tools"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
CONFIG_DIR="$CONFIG_HOME/biotoolskit-dock"
CONFIG_FILE="$CONFIG_DIR/structure-tools.json"

# Prefer the already activated Dock Conda interpreter. This keeps the isolated
# worker on the same supported Python minor version as the main application.
if [[ -n "${CONDA_PREFIX:-}" && -x "$CONDA_PREFIX/bin/python" ]]; then
  PYTHON_BIN="$CONDA_PREFIX/bin/python"
else
  PYTHON_BIN="$(command -v python3.11 || command -v python3 || true)"
fi
if [[ -z "$PYTHON_BIN" ]]; then
  echo "ERROR: Python 3.11 or newer is required." >&2
  exit 1
fi
"$PYTHON_BIN" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else "Python 3.11 or newer is required.")'

mkdir -p "$(dirname "$TOOLS_ENV")" "$CONFIG_DIR"
if [[ ! -x "$TOOLS_ENV/bin/python" ]] || ! "$TOOLS_ENV/bin/python" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' >/dev/null 2>&1; then
  rm -rf -- "$TOOLS_ENV"
  "$PYTHON_BIN" -m venv "$TOOLS_ENV"
fi

echo "Installing pinned PDBFixer, OpenMM and MolScrub dependencies..."
"$TOOLS_ENV/bin/python" -m pip install --upgrade pip
"$TOOLS_ENV/bin/python" -m pip install -e "$PROJECT_DIR[chemistry,structure-preparation]"

echo "Validating the isolated worker and registering its interpreter..."
"$TOOLS_ENV/bin/python" - "$CONFIG_FILE" "$HOME/.config/biotoolskit-dock/structure-tools.json" <<'PY'
import importlib.metadata as metadata
import json
import pathlib
import sys

required = ("pdbfixer", "openmm", "molscrub", "rdkit", "gemmi")
versions = {}
missing = []
for name in required:
    try:
        versions[name] = metadata.version(name)
    except metadata.PackageNotFoundError:
        missing.append(name)
if missing:
    raise SystemExit("Missing required structure-worker distributions: " + ", ".join(missing))

import biotoolskit_runner.structure_worker
import openmm
import pdbfixer
import molscrub
import rdkit
import gemmi

registration = json.dumps(
    {"python_executable": str(pathlib.Path(sys.executable).resolve())},
    indent=2,
)
for raw_path in dict.fromkeys(sys.argv[1:]):
    config_file = pathlib.Path(raw_path).expanduser()
    config_file.parent.mkdir(parents=True, exist_ok=True)
    config_file.write_text(registration, encoding="utf-8")
    print("Worker registration:", config_file)
print("Worker Python:", pathlib.Path(sys.executable).resolve())
for name in required:
    print(f"{name}: {versions[name]}")
PY

echo
echo "Structure-preparation tools installed in: $TOOLS_ENV"
echo "Worker registration: $CONFIG_FILE"
echo "The main Dock environment was not modified."
echo "Restart an already-running BioToolsKit Dock service after setup."
