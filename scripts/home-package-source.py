"""Switch top-level Home Manager packages between the locked nixpkgs inputs."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


REPO = Path(__file__).resolve().parent.parent
PINS = "home-package-pins.json"
FILES = ("flake.nix", "flake.lock", PINS)
MASTER_INPUT = '    nixpkgs-master.url = "github:NixOS/nixpkgs/master";\n'
INPUT_MARKER = "    # Temporary Home Manager package pins\n"
UPSTREAM_REFS = {
    "unstable": "github:NixOS/nixpkgs/nixos-unstable",
    "master": "github:NixOS/nixpkgs/master",
}

COMPARE_PACKAGES = """
let
  flake = builtins.getFlake ("path:" + builtins.getEnv "HOME_PACKAGE_PIN_FLAKE");
  pins = builtins.fromJSON (builtins.getEnv "HOME_PACKAGE_PIN_TARGETS");
  upstream = builtins.fromJSON (builtins.getEnv "HOME_PACKAGE_UPSTREAM_REFS");
  system = "x86_64-linux";
  packageSet = input: import input { inherit system; config.allowUnfree = true; };
  unstable = packageSet flake.inputs.nixpkgs;
  master = if flake.inputs ? nixpkgs-master then packageSet flake.inputs.nixpkgs-master else {};
  upstreamPackages = builtins.mapAttrs (_: ref: packageSet (builtins.getFlake ref)) upstream;
  version = packages: name:
    let
      package = packages.${name} or null;
      result = builtins.tryEval (
        if (package.type or null) == "derivation" && builtins.isString package.version
        then package.version
        else null
      );
    in if result.success then result.value else null;
in
builtins.mapAttrs (name: minimum:
  let
    unstableVersion = version unstable name;
    masterVersion = version master name;
    upstreamUnstable = version upstreamPackages.unstable name;
    upstreamMaster = version upstreamPackages.master name;
  in if upstream != {} then {
    inherit minimum;
    lockedUnstable = unstableVersion;
    inherit upstreamUnstable upstreamMaster;
    masterDiffers = if upstreamUnstable == null || upstreamMaster == null then null
      else builtins.compareVersions upstreamUnstable upstreamMaster != 0;
    upstreamUnstableMeetsMinimum = if minimum == null || upstreamUnstable == null then null
      else builtins.compareVersions upstreamUnstable minimum >= 0;
  } else {
    inherit minimum;
    unstable = unstableVersion;
    master = masterVersion;
    status =
      if minimum != null && unstableVersion != null
        && builtins.compareVersions unstableVersion minimum >= 0 then "remove"
      else if unstableVersion == null || masterVersion == null then "unknown"
      else if minimum == null then
        if builtins.compareVersions masterVersion unstableVersion > 0 then "newer" else "current"
      else "keep";
  }
) pins
"""


def git(*args, check=True, **kwargs):
    return subprocess.run(["git", *args], cwd=REPO, check=check, **kwargs)


def compare_packages(directory, pins, *, upstream=False):
    if not pins:
        return {}
    command = ["nix", "eval", "--json", "--impure"]
    if upstream:
        command.append("--refresh")
    result = subprocess.run(
        [*command, "--expr", COMPARE_PACKAGES],
        check=True,
        text=True,
        stdout=subprocess.PIPE,
        env={
            **os.environ,
            "HOME_PACKAGE_PIN_FLAKE": str(directory),
            "HOME_PACKAGE_PIN_TARGETS": json.dumps(pins),
            "HOME_PACKAGE_UPSTREAM_REFS": json.dumps(UPSTREAM_REFS if upstream else {}),
        },
    )
    return json.loads(result.stdout)


def change_source(package, source):
    lock_path = git(
        "rev-parse", "--git-path", "home-package-source.lock",
        text=True, stdout=subprocess.PIPE,
    ).stdout.strip()
    with (REPO / lock_path).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        update_pin(package, source)


def update_pin(package, source):
    pins = json.loads((REPO / PINS).read_text())
    use_master = source == "master"
    if use_master == (package in pins):
        print(f"{package} already uses {source}")
        return

    staged = git("diff", "--cached", "--quiet", "--", *FILES, check=False)
    unstaged = git("diff", "--quiet", "--", *FILES, check=False)
    if staged.returncode or unstaged.returncode:
        raise ValueError("Commit any pending pin or flake changes first.")
    original = {name: (REPO / name).read_bytes() for name in FILES}

    with tempfile.TemporaryDirectory(prefix="home-package-source-") as directory:
        scratch = Path(directory)
        for name, contents in original.items():
            (scratch / name).write_bytes(contents)

        flake = (scratch / "flake.nix").read_text()
        if flake.count(INPUT_MARKER) != 1 or flake.count(MASTER_INPUT) != int(bool(pins)):
            raise ValueError("The master input declaration does not match the pin map.")
        if use_master:
            if not pins:
                flake = flake.replace(INPUT_MARKER, INPUT_MARKER + MASTER_INPUT)
            (scratch / "flake.nix").write_text(flake)
            subprocess.run(
                ["nix", "flake", "update", "nixpkgs-master", "--flake", f"path:{scratch}"],
                cwd=REPO,
                check=True,
            )
            versions = compare_packages(scratch, {**pins, package: None})
            selected = versions[package]
            if selected["status"] != "newer":
                raise ValueError(
                    f"{package} requires a newer master package "
                    f"(unstable: {selected['unstable']}, master: {selected['master']})."
                )
            for name in pins:
                if versions[name]["master"] is None:
                    raise ValueError(f"The refreshed master cannot evaluate {name}.")
            pins[package] = selected["master"]
        else:
            del pins[package]
            if not pins:
                (scratch / "flake.nix").write_text(flake.replace(MASTER_INPUT, ""))
                subprocess.run(
                    ["nix", "flake", "lock", f"path:{scratch}"], cwd=REPO, check=True,
                )

        (scratch / PINS).write_text(json.dumps(pins, indent=2, sort_keys=True) + "\n")
        if any((REPO / name).read_bytes() != contents for name, contents in original.items()):
            raise ValueError("Pin or flake files changed during evaluation. Retry the command.")
        changed = [name for name in FILES if (scratch / name).read_bytes() != original[name]]
        try:
            for name in changed:
                (REPO / name).write_bytes((scratch / name).read_bytes())
            git("commit", "--only", "-m", f"Use {source} for Home Manager package {package}", "--", *changed)
        except (OSError, subprocess.CalledProcessError, KeyboardInterrupt):
            for name in changed:
                (REPO / name).write_bytes(original[name])
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", help="Top-level package attribute, or 'review'")
    parser.add_argument("source", nargs="?", choices=("master", "unstable"))
    parser.add_argument("--versions", action="store_true", help="Compare upstream versions")
    args = parser.parse_args()
    if args.versions:
        if args.source is not None or not valid_package(args.package):
            parser.error("--versions requires one top-level package attribute")
        pins = json.loads((REPO / PINS).read_text())
        versions = compare_packages(REPO, {args.package: pins.get(args.package)}, upstream=True)
        print(json.dumps(versions[args.package], indent=2, sort_keys=True))
        return
    if args.package == "review" and args.source is None:
        pins = json.loads((REPO / PINS).read_text())
        print(json.dumps(compare_packages(REPO, pins), indent=2, sort_keys=True))
        return
    if args.source is None or not valid_package(args.package):
        parser.error("specify a top-level package attribute and either master or unstable")
    change_source(args.package, args.source)


def valid_package(package):
    return re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_+-]*", package) is not None


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"home-package-source: {error}")
