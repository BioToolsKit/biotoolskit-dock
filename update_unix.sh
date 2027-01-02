#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="${BIOTOOLSKIT_PROJECT_DIR:-$HOME/biotoolskit-dock}"
ENV_NAME="biotoolskit-dock"
TMP_DIR="$(mktemp -d)"

log() { printf '\n[BioToolsKit Dock] %s\n' "$*"; }
die() { printf '\n[BioToolsKit Dock] ERROR: %s\n' "$*" >&2; exit 1; }
trap 'rm -rf "$TMP_DIR"' EXIT

[[ -f "$PROJECT_DIR/pyproject.toml" && -f "$PROJECT_DIR/environment.yml" ]] \
  || die "Dock source was not found at $PROJECT_DIR. Run the first-time installer before updating."

command -v curl >/dev/null 2>&1 || die "curl is required. Install curl with your operating system package manager."
command -v tar >/dev/null 2>&1 || die "tar is required. Install tar with your operating system package manager."

# Refresh the source tree without deleting the existing Conda environment,
# local run folders, reports or other user-created files.
log "Downloading the latest BioToolsKit Dock source..."
curl -fL --retry 3 --retry-delay 2 \
  "https://codeload.github.com/BioToolsKit/biotoolskit-dock/tar.gz/refs/heads/main" \
  -o "$TMP_DIR/biotoolskit-dock.tar.gz"
mkdir -p "$TMP_DIR/source"
tar -xzf "$TMP_DIR/biotoolskit-dock.tar.gz" -C "$TMP_DIR/source"
SOURCE_DIR="$(find "$TMP_DIR/source" -mindepth 1 -maxdepth 1 -type d -print -quit)"
[[ -n "$SOURCE_DIR" && -f "$SOURCE_DIR/pyproject.toml" ]] \
  || die "The downloaded archive did not contain a valid Dock project."
cp -a "$SOURCE_DIR/." "$PROJECT_DIR/"

# Reuse the existing Conda installation; do not install another Miniforge.
EXISTING_CONDA_EXE="${CONDA_EXE:-}"
CONDA_EXE=""
for candidate in \
  "$EXISTING_CONDA_EXE" \
  "$HOME/miniforge3/bin/conda" \
  "$HOME/miniconda3/bin/conda" \
  "$HOME/anaconda3/bin/conda"; do
  if [[ -n "$candidate" && -x "$candidate" ]]; then
    CONDA_EXE="$candidate"
    break
  fi
done
if [[ -z "$CONDA_EXE" ]]; then
  CONDA_EXE="$(type -P conda || true)"
fi
[[ -n "$CONDA_EXE" && -x "$CONDA_EXE" ]] \
  || die "Conda was not found. Activate or repair your existing Conda installation, then rerun this updater."

CONDA_BASE="$("$CONDA_EXE" info --base)"
[[ -f "$CONDA_BASE/etc/profile.d/conda.sh" ]] \
  || die "Conda activation script is missing from $CONDA_BASE."
# shellcheck disable=SC1090
source "$CONDA_BASE/etc/profile.d/conda.sh"

cd "$PROJECT_DIR"
if conda env list | awk -v name="$ENV_NAME" '$1 == name { found = 1 } END { exit(found ? 0 : 1) }'; then
  log "Updating the existing Dock Conda environment (including Vina and Java 17)..."
  conda env update --name "$ENV_NAME" --file "$PROJECT_DIR/environment.yml"
else
  log "Creating the Dock Conda environment..."
  conda env create --file "$PROJECT_DIR/environment.yml"
fi
conda activate "$ENV_NAME"

log "Updating the BioToolsKit Dock package..."
python -m pip install --upgrade pip
python -m pip install --editable "$PROJECT_DIR[chemistry]"

log "Repairing/registering the isolated PDBFixer, OpenMM and MolScrub worker..."
bash "$PROJECT_DIR/setup_structure_preparation.sh"

log "Installing or repairing P2Rank 2.5.1..."
biotoolskit-dock install-p2rank --timeout 300

log "Verifying all installed capabilities..."
biotoolskit-dock --version
biotoolskit-dock check --chemistry --structure --pocket

printf '\nBioToolsKit Dock update completed successfully.\n'
printf 'Project folder: %s\n' "$PROJECT_DIR"
printf 'Start the service in a new terminal with:\n'
printf '  conda activate %s\n' "$ENV_NAME"
printf '  biotoolskit-dock serve\n'
