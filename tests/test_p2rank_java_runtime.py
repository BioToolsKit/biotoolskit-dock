from __future__ import annotations

import subprocess
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import pytest

from biotoolskit_runner import p2rank


def _fake_p2rank_bundle(root: Path) -> None:
    (root / "bin").mkdir(parents=True, exist_ok=True)
    (root / "bin" / "p2rank.jar").write_bytes(b"application-jar")
    library = root / "bin" / "lib"
    library.mkdir(parents=True, exist_ok=True)
    (library / "dependency.jar").write_bytes(b"dependency-jar")


def _java_version_result(command: list[str], **kwargs) -> subprocess.CompletedProcess[str]:
    java_path = command[0].replace("\\", "/")
    if "/jdk-17" in java_path:
        return subprocess.CompletedProcess(command, 0, "", 'openjdk version "17.0.21"')
    return subprocess.CompletedProcess(command, 0, "", 'java version "1.8.0_491"')


def test_java_runtime_prefers_openjdk17_when_java8_is_first_on_path(tmp_path: Path):
    java8 = tmp_path / "legacy-jre" / "bin" / "java.exe"
    java8.parent.mkdir(parents=True)
    java8.write_text("", encoding="ascii")

    java17 = tmp_path / "Program Files" / "Microsoft" / "jdk-17.0.21" / "bin" / "java.exe"
    java17.parent.mkdir(parents=True)
    java17.write_text("", encoding="ascii")

    fake_os = SimpleNamespace(
        name="nt",
        environ={
            "JAVA_HOME": str(java8.parent.parent),
            "ProgramFiles": str(tmp_path / "Program Files"),
            "LOCALAPPDATA": str(tmp_path / "AppData"),
        },
    )

    with (
        patch.object(p2rank, "os", fake_os),
        patch("biotoolskit_runner.p2rank.shutil.which", return_value=str(java8)),
        patch("biotoolskit_runner.p2rank.subprocess.run", side_effect=_java_version_result),
    ):
        selected_java, major, _ = p2rank._java_runtime()

    assert selected_java == str(java17)
    assert major == 17


def test_java_runtime_rejects_java8_when_java17_is_missing(tmp_path: Path):
    java8 = tmp_path / "legacy-jre" / "bin" / "java.exe"
    java8.parent.mkdir(parents=True)
    java8.write_text("", encoding="ascii")
    fake_os = SimpleNamespace(name="nt", environ={"JAVA_HOME": str(java8.parent.parent)})

    with (
        patch.object(p2rank, "os", fake_os),
        patch("biotoolskit_runner.p2rank.shutil.which", return_value=str(java8)),
        patch("biotoolskit_runner.p2rank.subprocess.run", side_effect=_java_version_result),
    ):
        with pytest.raises(p2rank.P2RankNotInstalledError, match="Java 17 or later"):
            p2rank._java_runtime()


def test_windows_p2rank_command_uses_java_home_instead_of_path_java8(tmp_path: Path):
    root = tmp_path / "P2Rank"
    _fake_p2rank_bundle(root)

    java8 = tmp_path / "legacy-jre" / "bin" / "java.exe"
    java8.parent.mkdir(parents=True)
    java8.write_text("", encoding="ascii")
    java17 = tmp_path / "Program Files" / "Microsoft" / "jdk-17.0.21" / "bin" / "java.exe"
    java17.parent.mkdir(parents=True)
    java17.write_text("", encoding="ascii")
    fake_os = SimpleNamespace(name="nt", environ={"JAVA_HOME": str(java17.parent.parent)})

    with (
        patch.object(p2rank, "os", fake_os),
        patch("biotoolskit.p2rank.not_used", return_value=None),
    ):
        command = p2rank._p2rank_java_command(root, ["-v"])

    assert command[0] == str(java17)
    classpath = command[command.index("-cp") + 1]
    assert ";" in classpath
    assert "p2rank.jar" in classpath
    assert "lib" in classpath and classpath.endswith("*")


def test_linux_p2rank_command_uses_validated_conda_java_when_java_home_is_old(tmp_path: Path):
    root = tmp_path / "P2Rank"
    _fake_p2rank_bundle(root)

    java8 = tmp_path / "legacy-jre" / "bin" / "java"
    java8.parent.mkdir(parents=True)
    java8.write_text("", encoding="ascii")
    conda_java17 = tmp_path / "conda-env" / "bin" / "java"
    conda_java17.parent.mkdir(parents=True)
    conda_java17.write_text("", encoding="ascii")
    fake_os = SimpleNamespace(name="posix", environ={"JAVA_HOME": str(java8.parent.parent)})

    def version_result(command, **kwargs):
        if command[0] == str(java8):
            return subprocess.CompletedProcess(command, 0, "", 'java version "1.8.0_491"')
        return subprocess.CompletedProcess(command, 0, "", 'openjdk version "17.0.18"')

    with (
        patch.object(p2rank, "os", fake_os),
        patch("biotoolskit_runner.p2rank.shutil.which", return_value=str(conda_java17)),
        patch("biotoolskit_runner.p2rank.subprocess.run", side_effect=version_result),
    ):
        command = p2rank._p2rank_java_command(root, ["-v"])

    assert command[0] == str(conda_java17)
    classpath = command[command.index("-cp") + 1]
    assert ":" in classpath
    assert "p2rank.jar" in classpath
    assert "lib" in classpath and classpath.endswith("*")


def test_linux_p2rank_command_uses_validated_conda_java_when_java_home_is_old(tmp_path: Path):
    root = tmp_path / "P2Rank"
    _fake_p2rank_bundle(root)

    java8 = tmp_path / "legacy-jre" / "bin" / "java"
    java8.parent.mkdir(parents=True)
    java8.write_text("", encoding="ascii")
    conda_java17 = tmp_path / "conda-env" / "bin" / "java"
    conda_java17.parent.mkdir(parents=True)
    conda_java17.write_text("", encoding="ascii")
    fake_os = SimpleNamespace(name="posix", environ={"JAVA_HOME": str(java8.parent.parent)})

    def version_result(command, **kwargs):
        if command[0] == str(java8):
            return subprocess.CompletedProcess(command, 0, "", 'java version "1.8.0_491"')
        return subprocess.CompletedProcess(command, 0, "", 'openjdk version "17.0.18"')

    with (
        patch.object(p2rank, "os", fake_os),
        patch("biotoolskit_runner.p2rank.shutil.which", return_value=str(conda_java17)),
        patch("biotoolskit_runner.p2rank.subprocess.run", side_effect=version_result),
    ):
        command = p2rank._p2rank_java_command(root, ["-v"])

    assert command[0] == str(conda_java17)
    classpath = command[command.index("-cp") + 1]
    assert ":" in classpath
    assert "p2rank.jar" in classpath
    assert "lib" in classpath and classpath.endswith("*")


def test_broken_existing_p2rank_is_not_reported_as_already_installed(tmp_path: Path):
    destination = tmp_path / "P2Rank"
    destination.mkdir()
    (destination / "prank").write_text("launcher placeholder", encoding="ascii")
    (destination / ".biotoolskit-p2rank-version").write_text("2.5.1\n", encoding="utf-8")
    with (
        patch("biotoolskit_runner.p2rank._java_info", return_value=(17, "openjdk version 17")),
        patch("biotoolskit_runner.p2rank.check_p2rank", side_effect=p2rank.P2RankNotInstalledError("main class missing")),
        patch("biotoolskit_runner.p2rank._release_asset", side_effect=RuntimeError("download should start")),
    ):
        with pytest.raises(RuntimeError, match="download should start"):
            p2rank.install_p2rank(destination)
