#!/usr/bin/env python3
"""Build portable NearPane Relay packages for public server hosts."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED


root = Path(__file__).resolve().parents[1]
systems = ("windows", "linux", "macos")
architectures = {"x86_64": "amd64", "aarch64": "arm64"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("--go", default="go")
    parser.add_argument("--output", type=Path, required=True)
    options = parser.parse_args()
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", options.version):
        parser.error("expected a version such as 2.2.0")
    out = options.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="nearpane-relay-") as directory:
        work = Path(directory)
        for system in systems:
            for architecture, go_arch in architectures.items():
                name = "NearPaneRelay.exe" if system == "windows" else "nearpane-relay"
                binary = work / name
                subprocess.run(
                    [
                        options.go, "build", "-trimpath", "-buildvcs=false",
                        "-ldflags", f"-s -w -X main.version={options.version}",
                        "-o", binary, ".",
                    ],
                    cwd=root / "relay",
                    env={
                        **os.environ,
                        "CGO_ENABLED": "0",
                        "GOOS": "darwin" if system == "macos" else system,
                        "GOARCH": go_arch,
                    },
                    check=True,
                )
                archive = out / f"nearpane-relay-{options.version}-{system}-{architecture}.zip"
                with ZipFile(archive, "x", ZIP_DEFLATED) as package:
                    package.write(binary, name)
                    package.write(root / "docs" / "relay.md", "使用说明.md")
                    package.write(root / "LICENCE", "LICENCE")
                    if system == "windows":
                        package.writestr(
                            "Start-Relay.cmd",
                            '@echo off\r\ncd /d "%~dp0"\r\n"%~dp0NearPaneRelay.exe"\r\nif errorlevel 1 pause\r\n',
                        )
                binary.unlink()
                print(archive)


if __name__ == "__main__":
    main()
