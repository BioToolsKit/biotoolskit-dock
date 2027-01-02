from __future__ import annotations

import csv
import gzip
import subprocess
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import pytest

from biotoolskit_runner import p2rank


def test_p2rank_version_is_pinned_to_stable_release():
    assert p2rank.P2RANK_VERSION == "2.5.1"
    assert p2rank.P2RANK_ASSET_NAME == "p2rank_2.5.1.tar.gz"
    assert p2rank.P2RANK_ASSET_URL.startswith("https://github.com/rdk/p2rank/releases/download/2.5.1/")



def test_find_git_bash_detects_winget_user_install(tmp_path: Path):
    local_app_data = tmp_path
    bash = local_app_data / "Programs" / "Git" / "bin" / "bash.exe"
    bash.parent.mkdir(parents=True)
    bash.write_text("", encoding="ascii")
    fake_os = SimpleNamespace(name="nt", environ={"LOCALAPPDATA": str(local_app_data)})

    with (
        patch.object(p2rank, "os", fake_os),
        patch("biotoolskit_runner.p2rank.shutil.which", return_value=None),
    ):
        assert p2rank._find_git_bash() == str(bash.resolve())


def test_unix_installer_has_valid_bash_syntax_and_bootstraps_fresh_hosts():
    import shutil

    bash = shutil.which("bash")
    if not bash:
        pytest.skip("Bash is not available on this test host.")
    script = Path(__file__).resolve().parents[1] / "install_unix.sh"
    subprocess.run([bash, "-n", str(script)], check=True, capture_output=True, text=True)
    worker_setup = script.parent / "setup_structure_preparation.sh"
    subprocess.run([bash, "-n", str(worker_setup)], check=True, capture_output=True, text=True)
    content = script.read_text(encoding="utf-8")
    environment_text = (script.parent / "environment.yml").read_text(encoding="utf-8")
    updater = script.parent / "update_unix.sh"
    assert updater.is_file()
    subprocess.run([bash, "-n", str(updater)], check=True, capture_output=True, text=True)
    for required in (
        "Miniforge3-Linux-x86_64.sh",
        "Miniforge3-Linux-aarch64.sh",
        "Miniforge3-MacOSX-x86_64.sh",
        "Miniforge3-MacOSX-arm64.sh",
        "setup_structure_preparation.sh",
        "biotoolskit-dock install-p2rank --timeout 300",
        "biotoolskit-dock check --chemistry --structure --pocket",
    ):
        assert required in content
    assert "  - vina=1.2.7\n" in environment_text
    assert 'conda install --yes --channel conda-forge "vina=1.2.7"' not in content





def test_first_time_windows_setup_installs_and_checks_p2rank():
    script = Path(__file__).resolve().parents[1] / "setup_windows.bat"
    content = script.read_text(encoding="utf-8")
    assert "biotoolskit-dock install-p2rank --timeout 300" in content
    assert "biotoolskit-dock check --chemistry --structure --pocket" in content


def test_windows_p2rank_bootstrap_installs_java_without_git_bash():
    script = Path(__file__).resolve().parents[1] / "setup_p2rank_windows.ps1"
    content = script.read_text(encoding="utf-8")
    for required in (
        "Microsoft.OpenJDK.17",
        "install-p2rank",
        "check --pocket",
    ):
        assert required in content


def test_p2rank_install_requires_java_before_downloading(tmp_path: Path):
    with (
        patch("biotoolskit_runner.p2rank._java_info", side_effect=p2rank.P2RankNotInstalledError("Java missing")),
        patch("biotoolskit_runner.p2rank._release_asset") as release,
    ):
        with pytest.raises(p2rank.P2RankNotInstalledError, match="Java missing"):
            p2rank.install_p2rank(tmp_path / "p2rank")
    release.assert_not_called()


def _make_fake_p2rank_runtime(root: Path) -> None:
    (root / "prank").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    (root / "bin").mkdir(parents=True, exist_ok=True)
    (root / "bin" / "p2rank.jar").write_bytes(b"fake-jar")
    lib = root / "bin" / "lib"
    lib.mkdir(parents=True, exist_ok=True)
    (lib / "dependency.jar").write_bytes(b"fake-dependency")
    (root / ".biotoolskit-p2rank-version").write_text("2.5.1\n", encoding="utf-8")


def test_installed_p2rank_requires_complete_bundle_java_and_successful_startup(tmp_path: Path):
    _make_fake_p2rank_runtime(tmp_path)
    smoke = subprocess.CompletedProcess(["java"], 0, "P2Rank 2.5.1\n", "")
    with (
        patch("biotoolskit_runner.p2rank._java_runtime", return_value=("/usr/bin/java", 21, "openjdk version 21")),
        patch("biotoolskit_runner.p2rank._run_p2rank", return_value=smoke) as run,
    ):
        status = p2rank.check_p2rank(tmp_path)
    assert status["version"] == "2.5.1"
    assert status["java_major"] == 21
    assert status["java_startup_verified"] is True
    run.assert_called_once_with(tmp_path.resolve(), ["-v"], timeout_seconds=45)


def test_p2rank_check_rejects_bundle_missing_application_jar(tmp_path: Path):
    (tmp_path / "prank").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    (tmp_path / ".biotoolskit-p2rank-version").write_text("2.5.1\n", encoding="utf-8")
    with patch("biotoolskit_runner.p2rank._java_runtime", return_value=("/usr/bin/java", 21, "openjdk version 21")):
        with pytest.raises(p2rank.P2RankNotInstalledError, match="p2rank.jar"):
            p2rank.check_p2rank(tmp_path)


def test_p2rank_check_reports_main_class_startup_failure(tmp_path: Path):
    _make_fake_p2rank_runtime(tmp_path)
    smoke = subprocess.CompletedProcess(
        ["java"], 1, "", "Could not find or load main class cz.siret.prank.program.Main"
    )
    with (
        patch("biotoolskit_runner.p2rank._java_runtime", return_value=("/usr/bin/java", 21, "openjdk version 21")),
        patch("biotoolskit_runner.p2rank._run_p2rank", return_value=smoke),
    ):
        with pytest.raises(p2rank.P2RankNotInstalledError, match="startup check failed"):
            p2rank.check_p2rank(tmp_path)


def test_p2rank_java_classpath_uses_platform_separator(tmp_path: Path):
    _make_fake_p2rank_runtime(tmp_path)
    with (
        patch.object(p2rank, "os", SimpleNamespace(name="nt")),
        patch("biotoolskit_runner.p2rank._java_runtime", return_value=("C:/Java/bin/java.exe", 17, "openjdk version 17")),
    ):
        command = p2rank._p2rank_java_command(tmp_path, ["-v"])
    classpath = command[command.index("-cp") + 1]
    assert ";" in classpath
    assert "p2rank.jar" in classpath
    assert "lib" in classpath and classpath.endswith("*")
    assert command[-1] == "-v"


def test_p2rank_capability_returns_install_guidance_when_missing(monkeypatch):
    with patch("biotoolskit_runner.p2rank._installed_root", side_effect=p2rank.P2RankNotInstalledError("Run install-p2rank")):
        with pytest.raises(p2rank.P2RankNotInstalledError, match="install-p2rank"):
            p2rank.check_p2rank()



def _sas_point_line(serial: int, pocket: int, x: float, y: float, z: float, score: float) -> str:
    return (
        f"HETATM{serial:5d} {'C':4s} {'SAS':3s} {'A'}{pocket:4d}    "
        f"{x:8.3f}{y:8.3f}{z:8.3f}{1.00:6.2f}{score:6.2f}          C\n"
    )


def _write_fake_p2rank_outputs(source: Path, output_directory: Path) -> None:
    output_directory.mkdir(parents=True, exist_ok=True)
    (output_directory / f"{source.name}_predictions.csv").write_text(
        "name,rank\npocket1,1\n", encoding="utf-8"
    )
    data_directory = output_directory / "visualizations" / "data"
    data_directory.mkdir(parents=True, exist_ok=True)
    point_file = data_directory / f"{source.name}_points.pdb.gz"
    with gzip.open(point_file, "wt", encoding="ascii") as handle:
        handle.write(_sas_point_line(1, 1, 4.0, 14.0, 24.0, 0.91))
        handle.write(_sas_point_line(2, 1, 16.0, 26.0, 36.0, 0.72))
        handle.write(_sas_point_line(3, 0, 100.0, 100.0, 100.0, 0.99))


def test_p2rank_251_sas_points_pdb_is_converted_to_ranked_csv(tmp_path: Path):
    points_pdb_gz = tmp_path / "protein_points.pdb.gz"
    points_csv = tmp_path / "points.csv"
    with gzip.open(points_pdb_gz, "wt", encoding="ascii") as handle:
        handle.write(_sas_point_line(1, 2, 1.0, 2.0, 3.0, 0.87))
        handle.write(_sas_point_line(2, 0, 10.0, 20.0, 30.0, 0.99))

    count = p2rank._convert_sas_points_pdb_gz(points_pdb_gz, points_csv)

    assert count == 1
    with points_csv.open("r", encoding="utf-8", newline="") as handle:
        rows = list(csv.DictReader(handle))
    assert rows == [{"x": "1.000", "y": "2.000", "z": "3.000", "score": "0.8700", "pocket": "2"}]


def test_p2rank_sas_points_conversion_rejects_files_without_ranked_points(tmp_path: Path):
    points_pdb_gz = tmp_path / "protein_points.pdb.gz"
    points_csv = tmp_path / "points.csv"
    with gzip.open(points_pdb_gz, "wt", encoding="ascii") as handle:
        handle.write(_sas_point_line(1, 0, 1.0, 2.0, 3.0, 0.87))

    with pytest.raises(p2rank.P2RankExecutionError, match="no points assigned"):
        p2rank._convert_sas_points_pdb_gz(points_pdb_gz, points_csv)
    assert not points_csv.exists()


def test_p2rank_251_command_uses_visualization_points_on_posix(tmp_path: Path):
    root = tmp_path / "p2rank"
    root.mkdir()
    _make_fake_p2rank_runtime(root)
    source = tmp_path / "protein.pdb"
    source.write_text("ATOM test\n", encoding="ascii")
    output = tmp_path / "output"
    captured = {}

    def fake_run(command, **kwargs):
        captured["command"] = command
        _write_fake_p2rank_outputs(source, output)
        return subprocess.CompletedProcess(command, 0, "P2Rank finished", "")

    with (
        patch.object(p2rank, "os", SimpleNamespace(name="posix")),
        patch("biotoolskit_runner.p2rank._installed_root", return_value=root),
        patch("biotoolskit_runner.p2rank._java_runtime", return_value=("/usr/bin/java", 21, "openjdk version 21")),
        patch("biotoolskit_runner.p2rank._java_runtime", return_value=("/usr/bin/java", 17, "openjdk version 17")),
        patch("biotoolskit_runner.p2rank.subprocess.run", side_effect=fake_run),
    ):
        prediction, points, _ = p2rank.run_p2rank_prediction(source, output, max_pockets=8)

    command = captured["command"]
    classpath = command[command.index("-cp") + 1]
    assert ":" in classpath
    assert "p2rank.jar" in classpath
    assert "lib" in classpath and classpath.endswith("*")
    assert "-export_points" not in command
    assert "-export_points_format" not in command
    assert "-pred_max_pockets" not in command
    assert command[command.index("-visualizations") + 1] == "1"
    assert prediction.is_file()
    assert points.is_file()
    with points.open("r", encoding="utf-8", newline="") as handle:
        rows = list(csv.DictReader(handle))
    assert len(rows) == 2
    assert {row["pocket"] for row in rows} == {"1"}


def test_p2rank_251_command_uses_visualization_points_on_windows(tmp_path: Path):
    root = tmp_path / "p2rank"
    root.mkdir()
    _make_fake_p2rank_runtime(root)
    source = tmp_path / "protein.pdb"
    source.write_text("ATOM test\n", encoding="ascii")
    output = tmp_path / "output"

    def fake_run(command, **kwargs):
        _write_fake_p2rank_outputs(source, output)
        return subprocess.CompletedProcess(command, 0, "P2Rank finished", "")

    with (
        patch.object(p2rank, "os", SimpleNamespace(name="nt")),
        patch("biotoolskit_runner.p2rank._installed_root", return_value=root),
        patch("biotoolskit_runner.p2rank._java_runtime", return_value=("/usr/bin/java", 21, "openjdk version 21")),
        patch("biotoolskit_runner.p2rank._java_runtime", return_value=("C:/Java/bin/java.exe", 17, "openjdk version 17")),
        patch("biotoolskit_runner.p2rank.subprocess.run", side_effect=fake_run) as run,
    ):
        prediction, points, _ = p2rank.run_p2rank_prediction(source, output, max_pockets=8)

    command = run.call_args.args[0]
    classpath = command[command.index("-cp") + 1]
    assert ";" in classpath
    assert "p2rank.jar" in classpath
    assert "lib" in classpath and classpath.endswith("*")
    assert command[0] == "C:/Java/bin/java.exe"
    assert "cz.siret.prank.program.Main" in command
    assert "-export_points" not in command
    assert "-pred_max_pockets" not in command
    assert command[command.index("-visualizations") + 1] == "1"
    assert prediction.is_file()
    assert points.is_file()



def test_managed_conda_environment_includes_java_17_for_p2rank():
    environment_file = Path(__file__).resolve().parents[1] / "environment.yml"
    environment_text = environment_file.read_text(encoding="utf-8")
    assert "  - openjdk=17\n" in environment_text


def test_windows_first_install_provisions_and_verifies_java_17():
    installer_file = Path(__file__).resolve().parents[1] / "install_windows.ps1"
    installer_text = installer_file.read_text(encoding="utf-8")
    assert "Microsoft.OpenJDK.17" in installer_text
    assert "Get-JavaMajorVersion" in installer_text
    assert "java -version" in installer_text
