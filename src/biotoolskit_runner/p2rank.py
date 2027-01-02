"""Pinned local P2Rank installation and execution helpers."""

from __future__ import annotations

import csv
import gzip
import hashlib
import math
import json
import os
import platform
import re
import shutil
import subprocess
import tarfile
import tempfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath, PureWindowsPath
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

P2RANK_VERSION = "2.5.1"
P2RANK_RELEASE_API = "https://api.github.com/repos/rdk/p2rank/releases/tags/2.5.1"
P2RANK_ASSET_URL = "https://github.com/rdk/p2rank/releases/download/2.5.1/p2rank_2.5.1.tar.gz"
P2RANK_ASSET_NAME = "p2rank_2.5.1.tar.gz"
MAX_P2RANK_DOWNLOAD_BYTES = 350 * 1024 * 1024
USER_AGENT = "BioToolsKit-Dock"


class P2RankNotInstalledError(RuntimeError):
    """P2Rank is not installed or its runtime requirements are unavailable."""


class P2RankExecutionError(RuntimeError):
    """P2Rank failed or produced incomplete outputs."""


@dataclass(frozen=True)
class P2RankInstallResult:
    install_directory: Path
    version: str
    sha256: str
    downloaded: bool


def default_p2rank_directory() -> Path:
    """Return the per-user P2Rank installation directory."""
    if os.name == "nt":
        base = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
    else:
        base = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local" / "share"))
    return (base / "BioToolsKit" / "tools" / "P2Rank" / P2RANK_VERSION).expanduser().resolve()


def _find_git_bash() -> str | None:
    if os.name != "nt":
        return None
    candidates: list[Path] = []
    for variable in ("ProgramFiles", "ProgramFiles(x86)"):
        root = os.environ.get(variable)
        if root:
            candidates.append(Path(root) / "Git" / "bin" / "bash.exe")
    local_app_data = os.environ.get("LOCALAPPDATA")
    if local_app_data:
        candidates.append(Path(local_app_data) / "Programs" / "Git" / "bin" / "bash.exe")
        candidates.append(Path(local_app_data) / "Git" / "bin" / "bash.exe")
    found = shutil.which("bash")
    if found:
        candidates.append(Path(found))
    for candidate in candidates:
        if candidate.is_file():
            return str(candidate.resolve())
    return None


def _find_cygpath(bash_path: str) -> str | None:
    found = shutil.which("cygpath")
    if found:
        return found
    candidate = Path(bash_path).parent.parent / "usr" / "bin" / "cygpath.exe"
    return str(candidate) if candidate.is_file() else None


def _java_runtime() -> tuple[str, int, str]:
    """Find and prefer a Java 17+ runtime, even when Java 8 appears first on PATH."""
    environment = getattr(os, "environ", {})
    candidates: list[str] = []

    java_home = environment.get("JAVA_HOME")
    if java_home:
        java_name = "java.exe" if os.name == "nt" else "java"
        candidates.append(str(Path(java_home) / "bin" / java_name))

    if os.name == "nt":
        roots = [
            Path(environment.get("ProgramFiles", r"C:\Program Files")) / "Microsoft",
            Path(environment.get("LOCALAPPDATA", str(Path.home() / "AppData" / "Local"))) / "Programs" / "Microsoft",
        ]
        for root in roots:
            if root.is_dir():
                candidates.extend(
                    str(path / "bin" / "java.exe")
                    for path in sorted(root.glob("jdk-17*"), reverse=True)
                )

    path_java = shutil.which("java")
    if path_java:
        candidates.append(path_java)

    unique_candidates = list(dict.fromkeys(
        candidate for candidate in candidates if Path(candidate).is_file()
    ))
    if not unique_candidates:
        raise P2RankNotInstalledError(
            "Java 17 or later is required for P2Rank. Install a 64-bit Java 17+ runtime, "
            "or set JAVA_HOME to its installation folder, then restart BioToolsKit Dock."
        )

    detected: list[tuple[str, int, str]] = []
    failures: list[str] = []
    for java_path in unique_candidates:
        try:
            result = subprocess.run(
                [java_path, "-version"],
                capture_output=True,
                text=True,
                timeout=15,
                check=False,
                shell=False,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            failures.append(f"{java_path}: {exc}")
            continue
        output = "\n".join(part for part in (result.stdout, result.stderr) if part).strip()
        match = re.search(r'(?:version\s+|openjdk\s+)[\"]?(\d+)', output, re.IGNORECASE)
        if result.returncode == 0 and match:
            detected.append((java_path, int(match.group(1)), output))

    compatible = next((item for item in detected if item[1] >= 17), None)
    if compatible:
        return compatible

    if detected:
        versions = ", ".join(f"Java {major} ({path})" for path, major, _ in detected)
        raise P2RankNotInstalledError(
            f"Only older Java runtimes were found: {versions}. P2Rank requires Java 17 or later. "
            "Install Microsoft OpenJDK 17+ or set JAVA_HOME to that runtime, then restart BioToolsKit Dock."
        )
    detail = "; ".join(failures[-2:])
    raise P2RankNotInstalledError(
        "Could not determine a usable Java version. " + detail
    )


def _java_info() -> tuple[int, str]:
    """Return the selected Java major version and version output."""
    _, major, output = _java_runtime()
    return major, output


def _installed_root(directory: Path | None = None) -> Path:
    configured = os.environ.get("BIOTOOLSKIT_P2RANK_HOME")
    root = Path(configured).expanduser().resolve() if configured else (
        Path(directory).expanduser().resolve() if directory is not None else default_p2rank_directory()
    )
    if (root / "prank").is_file():
        return root
    candidates = list(root.glob("*/prank"))[:2] if root.is_dir() else []
    if candidates:
        return candidates[0].parent.resolve()
    raise P2RankNotInstalledError(
        "P2Rank is not installed. Run 'biotoolskit-dock install-p2rank' first."
    )


def _p2rank_runtime_layout(root: Path) -> tuple[Path, Path]:
    """Return the official P2Rank application JAR and dependency directory."""
    jar = root / "bin" / "p2rank.jar"
    lib_directory = root / "bin" / "lib"
    if not jar.is_file():
        raise P2RankNotInstalledError(
            f"P2Rank runtime is incomplete: required application JAR is missing: {jar}"
        )
    dependency_jars = list(lib_directory.glob("*.jar")) if lib_directory.is_dir() else []
    if not dependency_jars:
        raise P2RankNotInstalledError(
            f"P2Rank runtime is incomplete: no dependency JARs were found in {lib_directory}"
        )
    return jar, lib_directory


def _p2rank_java_command(root: Path, arguments: list[str]) -> list[str]:
    """Build a direct Java invocation using the release's official classpath layout.

    Windows Java uses semicolons between classpath entries; POSIX Java uses colons.
    """
    _p2rank_runtime_layout(root)
    environment = getattr(os, "environ", {})
    java_home = environment.get("JAVA_HOME")
    java_name = "java.exe" if os.name == "nt" else "java"
    java_home_executable = Path(java_home) / "bin" / java_name if java_home else None
    java = str(java_home_executable) if java_home_executable and java_home_executable.is_file() else shutil.which("java")
    if not java:
        raise P2RankNotInstalledError("Java 17 or later was not found. Install OpenJDK 17+ and restart BioToolsKit Dock.")
    jar = root / "bin" / "p2rank.jar"
    lib_wildcard = root / "bin" / "lib" / "*"
    separator = ";" if os.name == "nt" else ":"
    classpath = f"{jar}{separator}{lib_wildcard}"
    return [
        java,
        "-Xmx2048m",
        "-cp",
        classpath,
        "cz.siret.prank.program.Main",
        *arguments,
    ]


def _run_p2rank(root: Path, arguments: list[str], timeout_seconds: int) -> subprocess.CompletedProcess[str]:
    """Run P2Rank with the explicit Java classpath used by its official launcher."""
    command = _p2rank_java_command(root, arguments)
    return subprocess.run(
        command,
        cwd=str(root),
        capture_output=True,
        text=True,
        timeout=timeout_seconds,
        check=False,
        shell=False,
    )


def check_p2rank(directory: str | Path | None = None) -> dict[str, object]:
    """Check bundle files, Java compatibility and actual P2Rank JVM startup."""
    root = _installed_root(Path(directory) if directory is not None else None)
    java_major, _ = _java_info()
    _p2rank_runtime_layout(root)
    marker = root / ".biotoolskit-p2rank-version"
    version = marker.read_text(encoding="utf-8").strip() if marker.is_file() else P2RANK_VERSION
    if version != P2RANK_VERSION:
        raise P2RankNotInstalledError(
            f"Unsupported managed P2Rank version {version}; expected {P2RANK_VERSION}."
        )

    try:
        smoke_test = _run_p2rank(root, ["-v"], timeout_seconds=45)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise P2RankNotInstalledError(f"P2Rank could not start with the installed Java runtime: {exc}") from exc
    smoke_output = "\n".join(part for part in (smoke_test.stdout, smoke_test.stderr) if part).strip()
    if smoke_test.returncode != 0:
        raise P2RankNotInstalledError(
            "P2Rank startup check failed. The application JAR or dependency classpath may be incomplete. "
            f"Java exit code: {smoke_test.returncode}. {smoke_output[-1200:]}"
        )
    if "P2Rank" not in smoke_output:
        raise P2RankNotInstalledError(
            "P2Rank's Java startup check returned successfully but did not report its version. "
            f"Output: {smoke_output[-800:]}"
        )

    return {
        "installed": True,
        "version": version,
        "directory": str(root),
        "java_major": java_major,
        "git_bash": _find_git_bash(),
        "java_startup_verified": True,
    }


def _release_asset(timeout_seconds: int) -> dict[str, object]:
    request = Request(
        P2RANK_RELEASE_API,
        headers={"User-Agent": USER_AGENT, "Accept": "application/vnd.github+json"},
    )
    try:
        with urlopen(request, timeout=timeout_seconds) as response:
            if not response.geturl().startswith("https://"):
                raise ValueError("P2Rank release metadata did not remain on HTTPS.")
            payload = response.read(1024 * 1024)
    except (HTTPError, URLError, TimeoutError, OSError) as exc:
        raise ValueError(f"Could not retrieve P2Rank release metadata: {exc}") from exc
    release = json.loads(payload.decode("utf-8"))
    if (
        release.get("tag_name") != P2RANK_VERSION
        or release.get("draft")
        or release.get("prerelease")
    ):
        raise ValueError(f"P2Rank release {P2RANK_VERSION} is not available as a stable release.")
    assets = [item for item in release.get("assets", []) if item.get("name") == P2RANK_ASSET_NAME]
    if len(assets) != 1:
        raise ValueError("Could not uniquely identify the official P2Rank release archive.")
    asset = assets[0]
    if asset.get("browser_download_url") != P2RANK_ASSET_URL:
        raise ValueError("P2Rank release asset URL did not match the pinned HTTPS URL.")
    size = asset.get("size")
    if not isinstance(size, int) or size <= 0 or size > MAX_P2RANK_DOWNLOAD_BYTES:
        raise ValueError("P2Rank release archive size is invalid or exceeds the 350 MiB limit.")
    return asset


def install_p2rank(
    install_directory: str | Path | None = None,
    *,
    force: bool = False,
    timeout_seconds: int = 120,
) -> P2RankInstallResult:
    """Download the stable, pinned P2Rank CLI into the BioToolsKit tools folder."""
    if timeout_seconds < 1:
        raise ValueError("Download timeout must be at least one second.")
    # Check Java before downloading 276 MiB. The runtime is launched directly
    # through Java on all platforms; Git Bash is not required on Windows.
    _java_info()

    destination = (
        Path(install_directory).expanduser().resolve()
        if install_directory is not None
        else default_p2rank_directory()
    )
    if (destination / "prank").is_file() and not force:
        try:
            check_p2rank(destination)
        except P2RankNotInstalledError:
            # Repair older/incomplete managed installations automatically.
            # The new archive is validated in staging before replacing the old
            # directory, and the existing backup/rollback logic remains active.
            pass
        else:
            return P2RankInstallResult(destination, P2RANK_VERSION, "", False)

    asset = _release_asset(timeout_seconds)
    destination.parent.mkdir(parents=True, exist_ok=True)
    temp_archive: Path | None = None
    staging: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            prefix="p2rank-", suffix=".tar.gz", dir=destination.parent, delete=False
        ) as handle:
            temp_archive = Path(handle.name)
            request = Request(
                P2RANK_ASSET_URL,
                headers={"User-Agent": USER_AGENT, "Accept": "application/octet-stream"},
            )
            digest = hashlib.sha256()
            total = 0
            with urlopen(request, timeout=timeout_seconds) as response:
                if not response.geturl().startswith("https://"):
                    raise ValueError("P2Rank archive download did not remain on HTTPS.")
                while True:
                    chunk = response.read(1024 * 1024)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > MAX_P2RANK_DOWNLOAD_BYTES:
                        raise ValueError("P2Rank download exceeded the 350 MiB safety limit.")
                    handle.write(chunk)
                    digest.update(chunk)
            handle.flush()
            os.fsync(handle.fileno())
        if total != asset["size"]:
            raise ValueError(
                f"P2Rank archive size mismatch: expected {asset['size']} bytes, downloaded {total}."
            )
        expected_digest = asset.get("digest")
        if expected_digest:
            algorithm, separator, expected = str(expected_digest).partition(":")
            if not separator or algorithm.lower() != "sha256" or digest.hexdigest().lower() != expected.lower():
                raise ValueError("P2Rank archive SHA-256 verification failed.")

        staging = Path(tempfile.mkdtemp(prefix="p2rank-stage-", dir=destination.parent))
        with tarfile.open(temp_archive, mode="r:gz") as archive:
            members = archive.getmembers()
            safe_members: list[tarfile.TarInfo] = []
            for member in members:
                relative = PurePosixPath(member.name)
                windows_relative = PureWindowsPath(member.name)
                if (
                    relative.is_absolute()
                    or windows_relative.is_absolute()
                    or windows_relative.drive
                    or "\\" in member.name
                    or not relative.parts
                    or any(part in {"..", ""} for part in relative.parts)
                ):
                    raise ValueError("P2Rank archive contains an unsafe path.")
                if member.issym() or member.islnk() or not (member.isfile() or member.isdir()):
                    raise ValueError("P2Rank archive contains an unsupported link or special file.")
                safe_members.append(member)
            archive.extractall(staging, members=safe_members)

        prank_files = list(staging.rglob("prank"))
        prank_files = [path for path in prank_files if path.is_file()]
        if len(prank_files) != 1:
            raise ValueError("The P2Rank archive did not contain exactly one prank launcher.")
        extracted_root = prank_files[0].parent
        try:
            _p2rank_runtime_layout(extracted_root)
        except P2RankNotInstalledError as exc:
            raise ValueError(str(exc)) from exc
        marker = extracted_root / ".biotoolskit-p2rank-version"
        marker.write_text(P2RANK_VERSION + "\n", encoding="utf-8")
        if os.name != "nt":
            prank_files[0].chmod(prank_files[0].stat().st_mode | 0o755)

        # Prove the archive can load its main class before replacing a working installation.
        smoke_test = _run_p2rank(extracted_root, ["-v"], timeout_seconds=45)
        smoke_output = "\n".join(part for part in (smoke_test.stdout, smoke_test.stderr) if part).strip()
        if smoke_test.returncode != 0 or "P2Rank" not in smoke_output:
            raise ValueError(
                "The downloaded P2Rank bundle failed its Java startup check. "
                f"Exit code: {smoke_test.returncode}. {smoke_output[-1200:]}"
            )

        if destination.exists():
            backup = destination.with_name(destination.name + ".previous")
            if backup.exists():
                shutil.rmtree(backup)
            os.replace(destination, backup)
        else:
            backup = None
        try:
            os.replace(extracted_root, destination)
        except OSError:
            if backup is not None and backup.exists() and not destination.exists():
                os.replace(backup, destination)
            raise
        if backup is not None and backup.exists():
            shutil.rmtree(backup)
        check_p2rank(destination)
        return P2RankInstallResult(destination, P2RANK_VERSION, digest.hexdigest(), True)
    except (HTTPError, URLError, TimeoutError, OSError, tarfile.TarError, json.JSONDecodeError) as exc:
        raise ValueError(f"Could not install P2Rank {P2RANK_VERSION}: {exc}") from exc
    finally:
        if temp_archive is not None:
            temp_archive.unlink(missing_ok=True)
        if staging is not None and staging.exists():
            shutil.rmtree(staging, ignore_errors=True)


def _to_git_bash_path(path: Path, cygpath: str) -> str:
    result = subprocess.run(
        [cygpath, "-u", str(path)],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
        shell=False,
    )
    if result.returncode != 0 or not result.stdout.strip():
        raise P2RankNotInstalledError("Git Bash could not translate a local P2Rank path.")
    return result.stdout.strip()


def _convert_sas_points_pdb_gz(points_pdb_gz: Path, points_csv: Path) -> int:
    """Convert P2Rank 2.5.1 visualization SAS points to a ranked CSV.

    P2Rank stores the pocket rank in the PDB residue-sequence field (columns
    23-26) and the predicted ligandability score in the B-factor field
    (columns 61-66). Points assigned to no pocket have rank 0 and are omitted.
    """
    points_csv.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    try:
        with gzip.open(points_pdb_gz, "rt", encoding="ascii", errors="replace") as source:
            with points_csv.open("w", encoding="utf-8", newline="") as target:
                writer = csv.writer(target)
                writer.writerow(("x", "y", "z", "score", "pocket"))
                for line in source:
                    if not line.startswith(("ATOM  ", "HETATM")) or len(line) < 66:
                        continue
                    try:
                        pocket = int(line[22:26].strip() or "0")
                        x = float(line[30:38])
                        y = float(line[38:46])
                        z = float(line[46:54])
                        score_text = line[60:66].strip()
                        score = float(score_text) if score_text else 0.0
                    except ValueError:
                        continue
                    if pocket <= 0 or not all(math.isfinite(value) for value in (x, y, z, score)):
                        continue
                    writer.writerow((f"{x:.3f}", f"{y:.3f}", f"{z:.3f}", f"{score:.4f}", pocket))
                    count += 1
    except (OSError, EOFError) as exc:
        points_csv.unlink(missing_ok=True)
        raise P2RankExecutionError(
            f"Could not read P2Rank SAS-points file {points_pdb_gz.name}: {exc}"
        ) from exc

    if count == 0:
        points_csv.unlink(missing_ok=True)
        raise P2RankExecutionError(
            "P2Rank produced a SAS-points PDB, but it contained no points assigned to a predicted pocket."
        )
    return count


def run_p2rank_prediction(
    input_file: str | Path,
    output_directory: str | Path,
    *,
    profile: str = "default",
    chains: str | None = None,
    max_pockets: int = 12,
    timeout_seconds: int = 900,
) -> tuple[Path, Path, str]:
    """Run local P2Rank and return prediction CSV, point CSV, and combined log."""
    if profile not in {"default", "alphafold"}:
        raise ValueError("P2Rank profile must be default or alphafold.")
    if isinstance(max_pockets, bool) or not isinstance(max_pockets, int) or not 1 <= max_pockets <= 25:
        raise ValueError("Maximum pockets must be an integer from 1 to 25.")
    root = _installed_root()
    _java_info()
    source = Path(input_file).resolve()
    outdir = Path(output_directory).resolve()
    outdir.mkdir(parents=True, exist_ok=True)
    prediction_file = outdir / f"{source.name}_predictions.csv"
    points_file = outdir / f"{source.name}_points.csv"
    log_file = outdir / "run.log"

    args = [
        "predict", "-f", str(source), "-o", str(outdir),
        "-visualizations", "1",
    ]
    if profile == "alphafold":
        args.extend(["-c", "alphafold"])
    if chains:
        args.extend(["-chains", chains])

    try:
        completed = _run_p2rank(root, args, timeout_seconds)
    except subprocess.TimeoutExpired as exc:
        log_file.write_text(
            (exc.stdout or "") + "\n" + (exc.stderr or "") + "\nP2Rank timed out.\n",
            encoding="utf-8",
            errors="replace",
        )
        raise P2RankExecutionError(f"P2Rank exceeded the {timeout_seconds}-second time limit.") from exc
    except OSError as exc:
        raise P2RankExecutionError(f"Could not start P2Rank: {exc}") from exc

    log_file.write_text(
        (completed.stdout or "") + "\n" + (completed.stderr or ""),
        encoding="utf-8",
        errors="replace",
    )
    if completed.returncode != 0:
        tail = log_file.read_text(encoding="utf-8", errors="replace")[-1600:]
        raise P2RankExecutionError(
            f"P2Rank exited with code {completed.returncode}. {tail}"
        )
    if not prediction_file.is_file():
        candidates = list(outdir.rglob("*_predictions.csv"))
        if len(candidates) == 1:
            prediction_file = candidates[0]
        else:
            raise P2RankExecutionError(
                "P2Rank finished without a unique pocket-predictions CSV. Inspect the run log."
            )
    if not points_file.is_file():
        candidates = list(outdir.rglob("*_points.pdb.gz"))
        if len(candidates) != 1:
            raise P2RankExecutionError(
                "P2Rank finished without a unique visualizations/data/*_points.pdb.gz file. "
                "Check the P2Rank run log and confirm visualization output is enabled."
            )
        _convert_sas_points_pdb_gz(candidates[0], points_file)
    return prediction_file, points_file, str(log_file)
