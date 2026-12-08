#!/usr/bin/env python3
"""Build, install, or launch Ensemble's opt-in iOS simulator hot reload session.

Use a dedicated simulator and a trusted Git worktree. Once: `prepare --udid <UUID>`. Then either
`launch --run-dir <run-dir>`, or from a Device MCP client: `install`, pass the raw launch-env.json
values as launch_app.environment with relaunch: true, then `warmup`. Wait for "Warmup complete"
before the first edit.

After saving a Swift file, run `scripts/wait_for_hot_reload.py --run-dir <run-dir> <file.swift>` for
reload timing, compiler errors or a timeout (events.jsonl, build.log and Build.xcresult are in the
run directory), then confirm the UI. A reload recreates the scene, so navigation state can reset.

Reloads: layout and styling that keep view types, existing method bodies, logic that runs on the
next call. Rebuild for stored properties, enum cases, signatures, generics, changed view types,
assets, Package.swift, macros, and for final PR verification.
"""

import argparse
import filecmp
import json
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from uuid import UUID

from hot_reload_link import relink_command
from wait_for_hot_reload import events


SCRIPTS = Path(__file__).resolve().parent
ROOT = SCRIPTS.parent
BUNDLE = "com.videogorl.ensemble"
RELEASE = "3.0.3"
REVISION = "a74f69ece85789c565760a8fca2d6eb8bea57eda"
SIMCTL = ("xcrun", "simctl")


def run(*command, log=None, timeout=300, env=None):
    if log is not None:
        with log.open("w") as output:
            result = subprocess.run(command, cwd=ROOT, text=True, stdout=output,
                                    stderr=subprocess.STDOUT, timeout=timeout, env=env)
        if result.returncode:
            raise RuntimeError(f"{command[0]} failed. See {log}.")
        return ""
    result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, timeout=timeout, env=env)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or result.stdout.strip() or f"{command[0]} failed.")
    return result.stdout.strip()


def json_file(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n")


def build_injector(directory, architecture):
    rules = SCRIPTS / "hot-reload"
    checkout = directory / "InjectionLite"
    run("git", "clone", "-c", "advice.detachedHead=false", "--depth", "1", "--branch", RELEASE,
        "https://github.com/johnno1962/InjectionLite.git", str(checkout), log=directory / "engine-source.log")
    if run("git", "-C", str(checkout), "rev-parse", "HEAD") != REVISION:
        raise RuntimeError("InjectionLite's tag differs from the pinned revision.")
    run("git", "-C", str(checkout), "apply", "--unidiff-zero", str(rules / "InjectionLite.patch"))
    shutil.copyfile(rules / "HotReloadSession.swift", checkout / "Sources/InjectionLite/HotReloadSession.swift")
    shutil.copyfile(rules / "Package.resolved", checkout / "Package.resolved")
    sdk = Path(run("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"))
    frameworks = sdk.parents[1] / "Library/Frameworks"
    command = ("xcrun", "swift", "build", "--package-path", str(checkout), "--product", "InjectionLite",
               "--configuration", "debug", "--triple", f"{architecture}-apple-ios17.0-simulator",
               "--sdk", str(sdk), "-Xcc", f"-F{frameworks}", "-Xswiftc", f"-F{frameworks}",
               "--force-resolved-versions", "--jobs", "2")
    run(*command, log=directory / "engine-build.log")
    products = Path(run(*command, "--show-bin-path"))
    library = directory / "libEnsembleHotReload.dylib"
    shutil.copyfile(products / "libInjectionLite.dylib", library)
    run("codesign", "--force", "--sign", "-", str(library))


def index_commands(build_log, architecture):
    commands = []
    files = {}
    with build_log.open(errors="replace") as log:
        for line in log:
            if "/swift-frontend -frontend -c " not in line or " -primary-file " not in line:
                continue
            argv = shlex.split(line)
            if not argv[0].endswith("/swift-frontend") or "-target" not in argv:
                continue
            target = argv[argv.index("-target") + 1]
            if not target.startswith(f"{architecture}-apple-ios") or not target.endswith("-simulator"):
                continue
            sources = [Path(argv[index + 1]) for index, flag in enumerate(argv[:-1]) if flag == "-primary-file"]
            sources = [path for path in sources if path.is_relative_to(ROOT)
                       and path.suffix == ".swift" and path.name != "Package.swift"
                       and path.is_file() and path.resolve() == path]
            if sources:
                for path in sources:
                    files[str(path)] = len(commands)
                commands.append(line.strip())

    if str(ROOT / "Ensemble/App/EnsembleApp.swift") not in files or not any(
        Path(file).is_relative_to(ROOT / "Packages/EnsembleUI") for file in files
    ):
        raise RuntimeError("The build log is missing application or SwiftUI package frontend commands.")
    return {"files": files, "commands": commands}


def prepare_app_link(directory, app):
    binary = app / "Ensemble.debug.dylib"
    inputs = directory / "SimulatorLink"
    command, exported = relink_command(directory / "build.log", binary, inputs)
    if not exported:
        return
    run(*command, log=directory / "simulator-link.log")
    prepared = inputs / binary.name
    run("codesign", "--force", "--sign", "-", str(prepared))
    prepared.replace(binary)
    run("codesign", "--force", "--sign", "-", "--preserve-metadata=entitlements,flags,requirements", str(app))
    run("codesign", "--verify", "--deep", "--strict", str(app))


def prepare(args):
    udid = str(UUID(args.udid)).upper()
    devices = json.loads(run(*SIMCTL, "list", "devices", "available", "-j"))["devices"]
    if not any(device["udid"] == udid for runtime, entries in devices.items()
               if ".iOS-" in runtime for device in entries):
        raise RuntimeError(f"{udid} is not an available iOS simulator on this Mac.")
    if args.run_dir:
        directory = args.run_dir.resolve()
        # InjectionLite builds shell commands for its temporary outputs.
        if not re.fullmatch(r"/[A-Za-z0-9_./-]+", str(directory)):
            raise ValueError("Use a run directory path with letters, digits, '/', '.', '_' or '-'.")
        directory.mkdir(mode=0o700, parents=True)
    else:
        directory = Path(tempfile.mkdtemp(prefix="ensemble-hot-reload-", dir="/tmp")).resolve()

    print(f"Hot reload run directory {directory}", flush=True)
    architecture = platform.machine()
    result_bundle = directory / "Build.xcresult"
    build_log = directory / "build.log"
    run(sys.executable, str(SCRIPTS / "build_serial.py"),
        "-workspace", "Ensemble.xcworkspace", "-scheme", "Ensemble", "-configuration", "Debug",
        "-destination", f"platform=iOS Simulator,id={udid}",
        "-derivedDataPath", str(directory / "DerivedData"), "-resultBundlePath", str(result_bundle),
        "OTHER_LDFLAGS=$(inherited) -Xlinker -interposable",
        "OTHER_SWIFT_FLAGS=$(inherited) -D ENSEMBLE_HOT_RELOAD",
        "EMIT_FRONTEND_COMMAND_LINES=YES", "COMPILATION_CACHE_ENABLE_CACHING=NO",
        "SWIFT_ENABLE_EXPLICIT_MODULES=NO", "ENABLE_DEBUG_DYLIB=YES", "build", log=build_log, timeout=1800)
    index = index_commands(build_log, architecture)
    json_file(directory / "commands.json", index)
    app = directory / "DerivedData/Build/Products/Debug-iphonesimulator/Ensemble.app"
    prepare_app_link(directory, app)
    build_injector(directory, architecture)
    json_file(directory / "session.json", {"root": str(ROOT), "udid": udid, "app": str(app)})
    print(f"Built simulator app and separate dylib. Indexed {len(index['files'])} Swift files.")


def read_session(directory):
    session = json.loads((directory / "session.json").read_text())
    if Path(session["root"]) != ROOT:
        raise RuntimeError("This hot reload run belongs to a different worktree.")
    return session


def install(directory):
    session = read_session(directory)
    app = Path(session["app"])
    udid = session["udid"]
    run(*SIMCTL, "install", udid, str(app))
    installed = Path(run(*SIMCTL, "get_app_container", udid, BUNDLE, "app"))
    for name in ("Ensemble", "Ensemble.debug.dylib"):
        if (app / name).exists() and not filecmp.cmp(app / name, installed / name, shallow=False):
            raise RuntimeError(f"Installed {name} differs from the hot reload build.")

    marker_dir = ROOT / "tmp"
    marker_dir.mkdir(exist_ok=True)
    if marker_dir.resolve() != marker_dir:
        raise RuntimeError("The worktree's tmp directory resolves outside its expected path.")
    # Each install creates a fresh launch attempt and its own warmup marker.
    with tempfile.NamedTemporaryFile(prefix="ensemble-hot-reload-", suffix=".swift",
                                     dir=marker_dir, delete=False) as marker:
        marker_path = Path(marker.name)
    log = directory / "events.jsonl"
    log.unlink(missing_ok=True)
    log.touch(mode=0o600, exist_ok=False)
    environment = {
        "DYLD_INSERT_LIBRARIES": str(directory / "libEnsembleHotReload.dylib"),
        "ENSEMBLE_HOT_RELOAD_DIR": str(directory),
        "ENSEMBLE_HOT_RELOAD_ROOT": str(ROOT),
        "ENSEMBLE_HOT_RELOAD_WARMUP": str(marker_path),
        "ENSEMBLE_HOT_RELOAD_WARMUP_MTIME": str(marker_path.stat().st_mtime_ns),
    }
    json_file(directory / "launch-env.json", environment)
    return udid, environment


def launch(directory, device_mcp):
    if device_mcp:
        cli = shutil.which("device-mcp-cli") or "/Applications/Device MCP.app/Contents/MacOS/device-mcp-cli"
        if not os.access(cli, os.X_OK):
            raise RuntimeError("Device MCP CLI is unavailable. Install Device MCP or put device-mcp-cli on PATH.")
    udid, environment = install(directory)
    log = directory / "launch.log"
    if device_mcp:
        launch_args = [argument for key, value in environment.items() for argument in ("--env", f"{key}={value}")]
        run(cli, "apps", "launch", BUNDLE, "--device", udid, "--relaunch", "--no-launch",
            *launch_args, log=log)
        warmup(directory)
        # Device MCP's environment launch can leave the app behind SpringBoard.
        run(cli, "apps", "launch", BUNDLE, "--device", udid, "--no-launch", log=directory / "foreground.log")
    else:
        child_env = {f"SIMCTL_CHILD_{key}": value for key, value in environment.items()}
        run(*SIMCTL, "launch", "--terminate-running-process", udid, BUNDLE,
            env={**os.environ, **child_env}, log=log)
        warmup(directory)


def warmup(directory):
    session = read_session(directory)
    environment = json.loads((directory / "launch-env.json").read_text())
    log = directory / "events.jsonl"
    marker = Path(environment["ENSEMBLE_HOT_RELOAD_WARMUP"])
    watching = next((event for event in events(log, 30) if event.get("event") == "watching"), None)
    if watching is None:
        raise RuntimeError(f"InjectionLite did not report watching. Check the launch environment and {log}.")
    installed = Path(run(*SIMCTL, "get_app_container", session["udid"], BUNDLE, "app")) / "Ensemble"
    executable = Path(run("ps", "-p", str(watching["pid"]), "-o", "comm="))
    if installed.resolve() != executable.resolve():
        raise RuntimeError("The process that reported watching is not the installed Ensemble app.")
    if marker.exists():
        os.utime(marker, None)
    ack = next((event for event in events(log, 15)
                if event.get("event") == "warmed_up" and event.get("pid") == watching["pid"]), None)
    if ack is None:
        raise RuntimeError(f"The watcher did not acknowledge the warmup save. See {log}.")
    marker.unlink(missing_ok=True)
    print(f"Watching {ROOT}. Warmup complete. Events at {log}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("prepare", help="build the app and injector")
    build.add_argument("--udid", required=True, help="exact local iOS simulator UUID")
    build.add_argument("--run-dir", type=Path, help="new directory for this run")
    for name, description in (
        ("install", "install and write the environment for a Device MCP launch"),
        ("launch", "install, launch, and warm up"),
        ("warmup", "complete warmup after launching through Device MCP"),
    ):
        stage = commands.add_parser(name, help=description)
        stage.add_argument("--run-dir", type=Path, required=True)
        if name == "launch":
            launcher = stage.add_mutually_exclusive_group()
            launcher.add_argument("--device-mcp", action="store_true",
                                  help="launch through the running Device MCP app (default)")
            launcher.add_argument("--simctl", dest="device_mcp", action="store_false",
                                  help="explicitly launch through simctl")
            stage.set_defaults(device_mcp=True)
    args = parser.parse_args()

    try:
        if args.command == "prepare":
            prepare(args)
        else:
            directory = args.run_dir.resolve()
            if args.command == "launch":
                launch(directory, args.device_mcp)
            elif args.command == "install":
                udid, _ = install(directory)
                print(f"Launch {BUNDLE} on {udid} with the environment in {directory / 'launch-env.json'}.")
            else:
                warmup(directory)
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
