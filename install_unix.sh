#!/usr/bin/env bash
set -Eeuo pipefail

PROJECT_DIR="$HOME/biotoolskit-dock"
MINIFORGE_HOME="$HOME/miniforge3"
ENV_NAME="biotoolskit-dock"
TMP_DIR=""

log() { printf '\n[BioToolsKit Dock] %s\n' "$*"; }
die() { printf '\n[BioToolsKit Dock] ERROR: %s\n' "$*" >&2; exit 1; }

run_with_privileges() {
  if [[ "$(id -u)" -eq 0 ]]; then
    "$@"
  else
    command -v sudo >/dev/null 2>&1 || die "sudo is required to install missing system download tools."
    sudo "$@"
  fi
}

ensure_download_tools() {
  if command -v curl >/dev/null 2>&1 && command -v tar >/dev/null 2>&1 && command -v bzip2 >/dev/null 2>&1; then
    return
  fi

  log "Installing missing download utilities (curl, tar or bzip2)..."
  if command -v apt-get >/dev/null 2>&1; then
    run_with_privileges apt-get update
    run_with_privileges apt-get install -y curl ca-certificates tar bzip2
  elif command -v dnf >/dev/null 2>&1; then
    run_with_privileges dnf install -y curl ca-certificates tar bzip2
  elif command -v yum >/dev/null 2>&1; then
    run_with_privileges yum install -y curl ca-certificates tar bzip2
  elif command -v zypper >/dev/null 2>&1; then
    run_with_privileges zypper --non-interactive install curl ca-certificates tar bzip2
  elif command -v pacman >/dev/null 2>&1; then
    run_with_privileges pacman -S --needed --noconfirm curl ca-certificates tar bzip2
  elif command -v apk >/dev/null 2>&1; then
    run_with_privileges apk add --no-cache curl ca-certificates tar bzip2
  elif command -v brew >/dev/null 2>&1; then
    brew install curl bzip2
  else
    die "Could not identify a supported package manager to install curl, tar and bzip2. Install those utilities with your operating system's package manager, then rerun this installer."
  fi

  command -v curl >/dev/null 2>&1 || die "curl is still unavailable after installing system utilities."
  command -v tar >/dev/null 2>&1 || die "tar is still unavailable after installing system utilities."
  command -v bzip2 >/dev/null 2>&1 || die "bzip2 is still unavailable after installing system utilities."
}

install_miniforge() {
  local os arch installer_name installer_path
  os="$(uname -s)"
  arch="$(uname -m)"

  case "$os:$arch" in
    Linux:x86_64) installer_name="Miniforge3-Linux-x86_64.sh" ;;
    Linux:aarch64|Linux:arm64) installer_name="Miniforge3-Linux-aarch64.sh" ;;
    Darwin:x86_64) installer_name="Miniforge3-MacOSX-x86_64.sh" ;;
    Darwin:arm64|Darwin:aarch64) installer_name="Miniforge3-MacOSX-arm64.sh" ;;
    *) die "Unsupported platform: $os/$arch. Use a supported 64-bit Linux or macOS system (x86_64 or ARM64)." ;;
  esac

  [[ ! -e "$MINIFORGE_HOME" ]] || die "$MINIFORGE_HOME exists but does not contain a working Conda installation. Rename or repair that directory, then rerun this installer."

  installer_path="$TMP_DIR/$installer_name"
  log "Downloading Miniforge for $os/$arch..."
  curl -fL --retry 3 --retry-delay 2 \
    "https://github.com/conda-forge/miniforge/releases/latest/download/$installer_name" \
    -o "$installer_path"
  bash "$installer_path" -b -p "$MINIFORGE_HOME"
  [[ -x "$MINIFORGE_HOME/bin/conda" ]] || die "Miniforge completed without creating the Conda executable."
  export PATH="$MINIFORGE_HOME/bin:$PATH"
}

ensure_conda() {
  if [[ -x "$HOME/miniforge3/bin/conda" ]]; then
    export PATH="$HOME/miniforge3/bin:$PATH"
  elif [[ -x "$HOME/miniconda3/bin/conda" ]]; then
    export PATH="$HOME/miniconda3/bin:$PATH"
  elif [[ -x "$HOME/anaconda3/bin/conda" ]]; then
    export PATH="$HOME/anaconda3/bin:$PATH"
  elif ! command -v conda >/dev/null 2>&1; then
    install_miniforge
  fi

  command -v conda >/dev/null 2>&1 || die "Conda could not be found after Miniforge setup."
  local conda_base
  conda_base="$(conda info --base 2>/dev/null)" || die "Conda was found but could not report its base directory."
  [[ -f "$conda_base/etc/profile.d/conda.sh" ]] || die "Conda activation script is missing from the reported base directory."
  # shellcheck disable=SC1090
  source "$conda_base/etc/profile.d/conda.sh"

  # Make Conda available in later Bash and zsh terminal sessions.
  conda init bash zsh >/dev/null 2>&1 || log "Conda shell initialization could not update every shell profile; the environment is ready in this installer session."
}

download_source_if_needed() {
  if [[ -f "$PROJECT_DIR/pyproject.toml" && -f "$PROJECT_DIR/environment.yml" ]]; then
    log "Using the existing BioToolsKit Dock source at $PROJECT_DIR."
    return
  fi
  [[ ! -e "$PROJECT_DIR" ]] || die "$PROJECT_DIR already exists but is not a valid BioToolsKit Dock source folder. Rename it before running a fresh installation."

  local archive_dir source_dir
  archive_dir="$TMP_DIR/source"
  mkdir -p "$archive_dir"
  log "Downloading the current BioToolsKit Dock source (Git is not required)..."
  curl -fL --retry 3 --retry-delay 2 \
    "https://codeload.github.com/BioToolsKit/biotoolskit-dock/tar.gz/refs/heads/main" \
    -o "$archive_dir/biotoolskit-dock.tar.gz"
  mkdir "$archive_dir/extracted"
  tar -xzf "$archive_dir/biotoolskit-dock.tar.gz" -C "$archive_dir/extracted"
  source_dir="$(find "$archive_dir/extracted" -mindepth 1 -maxdepth 1 -type d -print -quit)"
  [[ -n "$source_dir" && -f "$source_dir/pyproject.toml" && -f "$source_dir/environment.yml" ]] \
    || die "The downloaded source archive did not contain a valid BioToolsKit Dock project."
  mv "$source_dir" "$PROJECT_DIR"
}

main() {
  ensure_download_tools
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT

  ensure_conda
  download_source_if_needed

  cd "$PROJECT_DIR"
  log "Creating or updating the isolated Python 3.11 Dock environment..."
  if conda env list | awk '$1 == "biotoolskit-dock" { found = 1 } END { exit(found ? 0 : 1) }'; then
    conda env update --name "$ENV_NAME" --file "$PROJECT_DIR/environment.yml"
  else
    conda env create --file "$PROJECT_DIR/environment.yml"
  fi

  conda activate "$ENV_NAME"
  log "Installing the pinned AutoDock Vina 1.2.7 executable..."
  conda install --yes --channel conda-forge "vina=1.2.7"

  log "Installing BioToolsKit Dock and its chemistry dependencies..."
  python -m pip install --upgrade pip
  python -m pip install --editable "$PROJECT_DIR[chemistry]"

  log "Installing the isolated PDBFixer, OpenMM and MolScrub worker..."
  bash "$PROJECT_DIR/setup_structure_preparation.sh"

  log "Verifying Vina, RDKit, Meeko, PDBFixer, OpenMM and MolScrub..."
  biotoolskit-dock --version
  biotoolskit-dock check --chemistry --structure

  printf '\nBioToolsKit Dock installation completed successfully.\n'
  printf 'Project folder: %s\n' "$PROJECT_DIR"
  printf 'Start the local service in a new terminal with:\n'
  printf '  conda activate %s\n' "$ENV_NAME"
  printf '  biotoolskit-dock serve\n'
  printf '\nP2Rank is optional. Install it after this setup with:\n'
  printf '  conda activate %s\n' "$ENV_NAME"
  printf '  biotoolskit-dock install-p2rank\n'
  printf '  biotoolskit-dock check --pocket\n'
}

main "$@"
