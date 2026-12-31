from importlib.metadata import version as distribution_version

import pytest

from biotoolskit_runner import __version__
from biotoolskit_runner.cli import build_parser


def test_prepare_receptor_cli_arguments():
    args = build_parser().parse_args([
        "prepare-receptor",
        "--input", "receptor.pdb",
        "--output", "receptor.pdbqt",
    ])
    assert args.command == "prepare-receptor"
    assert str(args.input) == "receptor.pdb"
    assert str(args.output) == "receptor.pdbqt"


def test_prepare_ligand_smiles_cli_arguments():
    args = build_parser().parse_args([
        "prepare-ligand",
        "--smiles", "CCO",
        "--name", "ethanol",
        "--output", "ethanol.pdbqt",
    ])
    assert args.command == "prepare-ligand"
    assert args.smiles == "CCO"
    assert args.name == "ethanol"
    assert args.no_optimize is False


def test_prepare_ligand_sdf_cli_arguments():
    args = build_parser().parse_args([
        "prepare-ligand",
        "--input", "ligand.sdf",
        "--output", "ligand.pdbqt",
        "--no-optimize",
    ])
    assert args.command == "prepare-ligand"
    assert str(args.input) == "ligand.sdf"
    assert args.no_optimize is True


def test_existing_dock_cli_remains_available():
    args = build_parser().parse_args([
        "dock",
        "--receptor", "receptor.pdbqt",
        "--ligand", "ligand.pdbqt",
        "--center-x", "0", "--center-y", "0", "--center-z", "0",
        "--size-x", "20", "--size-y", "20", "--size-z", "20",
    ])
    assert args.command == "dock"
    assert args.exhaustiveness == 8


def test_install_vina_cli_arguments():
    args = build_parser().parse_args(["install-vina", "--force"])
    assert args.command == "install-vina"
    assert args.force is True
    assert args.directory is None


def test_prepare_receptor_parser_selection_arguments():
    args = build_parser().parse_args([
        "prepare-receptor",
        "--input", "receptor.pdb",
        "--output", "receptor.pdbqt",
    ])
    assert args.parser == "auto"

    args = build_parser().parse_args([
        "prepare-receptor",
        "--input", "receptor.pdb",
        "--output", "receptor.pdbqt",
        "--parser", "prody",
    ])
    assert args.parser == "prody"


def test_serve_cli_defaults_to_biotoolskit_origin_and_ephemeral_port():
    args = build_parser().parse_args(["serve"])
    assert args.command == "serve"
    assert args.origin == "https://biotoolskit.github.io"
    assert args.port == 0


def test_serve_cli_accepts_explicit_development_origin():
    args = build_parser().parse_args([
        "serve",
        "--origin", "http://localhost:5173",
        "--port", "8765",
    ])
    assert args.command == "serve"
    assert args.origin == "http://localhost:5173"
    assert args.port == 8765


def test_dock_command_is_the_primary_cli_name():
    parser = build_parser()
    assert parser.prog == "biotoolskit-dock"


def test_cli_version_matches_installed_distribution_metadata(capsys):
    package_version = distribution_version("biotoolskit-dock")
    assert __version__ == package_version

    with pytest.raises(SystemExit) as exit_info:
        build_parser().parse_args(["--version"])

    assert exit_info.value.code == 0
    assert capsys.readouterr().out.strip() == f"BioToolsKit Dock {package_version}"


def test_check_cli_accepts_structure_tools_flag():
    args = build_parser().parse_args(["check", "--chemistry", "--structure"])
    assert args.command == "check"
    assert args.chemistry is True
    assert args.structure is True


def test_check_cli_reports_structure_preparation_tools(monkeypatch, capsys):
    from biotoolskit_runner import cli

    monkeypatch.setattr(cli, "resolve_vina_binary", lambda value: "vina")
    monkeypatch.setattr(cli, "get_vina_version", lambda value: "1.2.7")
    monkeypatch.setattr(
        cli, "check_chemistry_dependencies",
        lambda: {"rdkit": "2025.03.1", "meeko": "0.9.0"},
    )
    monkeypatch.setattr(
        cli, "structure_tools_status",
        lambda: {
            "receptor_repair_enabled": True,
            "ligand_state_enumeration_enabled": True,
            "pdbfixer_version": "1.12.0",
            "openmm_version": "8.6.1",
            "molscrub_version": "0.3.2",
        },
    )

    assert cli.main(["check", "--chemistry", "--structure"]) == 0
    output = capsys.readouterr().out
    assert "PDBFixer version: 1.12.0" in output
    assert "OpenMM version: 8.6.1" in output
    assert "MolScrub version: 0.3.2" in output
    assert "Receptor repair and ligand-state enumeration: available" in output
