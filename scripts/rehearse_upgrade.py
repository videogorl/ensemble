#!/usr/bin/env python3
"""Build and check two Ensemble versions on an isolated iPhone simulator."""

import argparse
import hashlib
import json
import plistlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from contextlib import closing, contextmanager
from pathlib import Path
from uuid import UUID

ROOT = Path(__file__).resolve().parents[1]
LOCK = Path.home() / ".t3/bin/device-lock"
BUNDLE = "com.videogorl.ensemble"
CLI = "/Applications/Device MCP.app/Contents/MacOS/device-mcp-cli"


def build(ref, destination):
    revision = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", ref + "^{commit}"], cwd=ROOT, text=True
    ).strip()
    destination.mkdir()
    print(f"Building {ref} ({revision[:10]})", flush=True)
    with tempfile.TemporaryDirectory(dir=destination) as tmp:
        checkout = Path(tmp) / "source"
        subprocess.run(["git", "clone", "-q", "--shared", "--no-checkout", ROOT, checkout], check=True)
        subprocess.run(["git", "checkout", "-q", "--detach", revision], cwd=checkout, check=True)
        with (destination / "build.log").open("w") as log:
            subprocess.run([
                sys.executable, ROOT / "scripts/build_serial.py", "-workspace", "Ensemble.xcworkspace",
                "-scheme", "Ensemble", "-destination", "generic/platform=iOS Simulator",
                f"SYMROOT={tmp}/products", "build"
            ], cwd=checkout, stdout=log, stderr=subprocess.STDOUT, check=True)
        app = Path(tmp) / "products/Debug-iphonesimulator/Ensemble.app"
        info = plistlib.loads((app / "Info.plist").read_bytes())
        if info["CFBundleIdentifier"] != BUNDLE or info["DTPlatformName"] != "iphonesimulator":
            raise ValueError("Expected the Ensemble iOS simulator app")
        shutil.move(app, destination / app.name)
    metadata = dict(commit=revision, version=info["CFBundleShortVersionString"], build=info["CFBundleVersion"])
    (destination / "build.json").write_text(json.dumps(metadata, indent=2) + "\n")
    print(metadata, flush=True)


def device(udid, *args):
    result = subprocess.run([CLI, *args, "--device", udid, "--json"], capture_output=True, text=True, timeout=120)
    data = json.loads(result.stdout or result.stderr)
    if result.returncode or "error" in data:
        raise RuntimeError(data.get("error", {}).get("message", "Device MCP command failed"))
    return data


def simulator_data(udid):
    return Path.home() / "Library/Developer/CoreSimulator/Devices" / udid / "data/Containers"


def installed(udid):
    apps = device(udid, "apps", "list", "--user")["apps"]
    versions = [a["version"] for a in apps if a["bundleId"] == BUNDLE]
    for info in simulator_data(udid).glob("Bundle/Application/*/Ensemble.app/Info.plist"):
        values = plistlib.loads(info.read_bytes())
        if values["CFBundleIdentifier"] == BUNDLE and versions == [values["CFBundleShortVersionString"]]:
            return versions[0], values["CFBundleVersion"]
    if versions:
        raise RuntimeError("Cannot verify the installed Ensemble build")
    return None


def identity(metadata):
    return metadata["version"], metadata["build"]


def install(udid, folder):
    device(udid, "apps", "install", folder / "Ensemble.app")
    if installed(udid) != identity(json.loads((folder / "build.json").read_text())):
        raise RuntimeError("Unexpected installed build")


def launch(udid, offline=False):
    args = ["--env", "ENSEMBLE_AUTOMATION_SIMULATE_OFFLINE=YES"] if offline else []
    device(udid, "apps", "launch", BUNDLE, "--relaunch", *args)
    device(udid, "wait-for", "Feed", "--timeout", "60")


def digest(rows):
    checksum = hashlib.sha256()
    count = 0
    for row in rows:
        count += 1
        checksum.update(json.dumps(row, separators=(",", ":")).encode() + b"\n")
    return {"count": count, "sha256": checksum.hexdigest()}


def database(udid):
    roots = simulator_data(udid).glob("Data/Application/*/Library/Application Support/Ensemble.sqlite")
    stores = [p for p in roots if plistlib.loads(
        (p.parents[2] / ".com.apple.mobile_container_manager.metadata.plist").read_bytes()
    )["MCMMetadataIdentifier"] == BUNDLE]
    if len(stores) != 1:
        raise RuntimeError("Expected one persistent Ensemble database")
    return stores[0]


def store_model(udid, folder):
    version_file = folder / "Ensemble.app/EnsemblePersistence_EnsemblePersistence.bundle/Ensemble.momd/VersionInfo.plist"
    models = plistlib.loads(version_file.read_bytes())
    expected = models["NSManagedObjectModel_CurrentVersionName"]
    with closing(sqlite3.connect(database(udid).as_uri() + "?mode=ro", uri=True)) as db:
        metadata = plistlib.loads(db.execute("SELECT Z_PLIST FROM Z_METADATA").fetchone()[0])
    if models["NSManagedObjectModel_VersionHashes"][expected] != metadata["NSStoreModelVersionHashes"]:
        raise RuntimeError(f"Store did not open with {expected}")
    return expected


def require_signed_out_icloud(udid):
    accounts = simulator_data(udid).parent / "Library/Accounts/Accounts3.sqlite"
    with closing(sqlite3.connect(accounts.as_uri() + "?mode=ro", uri=True)) as db:
        if db.execute("""
            SELECT 1 FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON a.ZACCOUNTTYPE=t.Z_PK
            WHERE t.ZIDENTIFIER='com.apple.account.AppleAccount' LIMIT 1
        """).fetchone():
            raise RuntimeError("Choose a simulator signed out of iCloud")


def audio_hash(path):
    with path.open("rb") as audio:
        return hashlib.file_digest(audio, "sha256").hexdigest()


def snapshot(udid):
    store = database(udid)
    prefs = plistlib.loads((store.parents[1] / f"Preferences/{BUNDLE}.plist").read_bytes())
    result = {}
    for key in ("plex_client_identifier", "enabledTabs", "accentColor"):
        if key in prefs:
            result[key] = hashlib.sha256(plistlib.dumps(prefs[key])).hexdigest()
    with closing(sqlite3.connect(store.as_uri() + "?mode=ro", uri=True)) as db:
        db.execute("BEGIN")
        if db.execute("SELECT 1 FROM ZCDPENDINGMUTATION LIMIT 1").fetchone():
            raise RuntimeError("Pending server edits. Stopping before the next launch.")
        if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise RuntimeError("SQLite integrity check failed")
        result["sources"] = digest(db.execute("SELECT ZCOMPOSITEKEY FROM ZCDMUSICSOURCE ORDER BY 1"))
        for entity in ("ARTIST", "ALBUM", "TRACK", "PLAYLIST"):
            result[entity.lower()] = digest(db.execute(
                f"SELECT ZSOURCECOMPOSITEKEY, ZRATINGKEY FROM ZCD{entity} ORDER BY 1, 2"
            ))
        result["playlist_order"] = digest(db.execute("""
            SELECT p.ZSOURCECOMPOSITEKEY, p.ZRATINGKEY, COALESCE(m.ZTRACKRATINGKEY, t.ZRATINGKEY)
            FROM ZCDPLAYLISTTRACK m JOIN ZCDPLAYLIST p ON m.ZPLAYLIST = p.Z_PK
            LEFT JOIN ZCDTRACK t ON m.ZTRACK = t.Z_PK
            ORDER BY 1, 2, m.ZORDER, 3
        """))
        downloads = store.parents[2] / "Documents/Downloads"
        files = db.execute("""
            SELECT ZSOURCECOMPOSITEKEY, ZRATINGKEY, ZLOCALFILEPATH FROM ZCDTRACK
            WHERE ZLOCALFILEPATH IS NOT NULL AND ZLOCALFILEPATH != '' ORDER BY 1, 2
        """)
        result["downloads"] = digest((source, key, audio_hash(downloads / Path(name).name))
                                     for source, key, name in files)
    return result


@contextmanager
def simulator(udid, owner):
    load = subprocess.check_output(["sysctl", "-n", "vm.loadavg"], text=True)
    if float(load.strip("{ }\n").split()[0]) > 100:
        raise RuntimeError("Mac is too busy to run a simulator")
    lock = [LOCK, "acquire", "sim-" + udid, owner, "45"]
    subprocess.run(lock, check=True)
    try:
        listing = json.loads(subprocess.check_output([CLI, "simulators", "list", "--json"]))
        sims = listing["devices"] + listing["otherSimulators"]
        sim = next((s for s in sims if s.get("udid") == udid and s["kind"] == "simulator"
                    and s["platform"] == "iOS" and s["model"].startswith("iPhone")), None)
        if not sim or sim["state"] != "shut_down":
            raise RuntimeError("Choose a shut-down iPhone simulator by UDID")
        subprocess.run([LOCK, "track", "sim-" + udid, owner, udid], check=True)
        subprocess.run([CLI, "simulators", "start", udid, "--json"], check=True, timeout=180)
        yield sim
    finally:
        subprocess.run([LOCK, "release", "sim-" + udid, owner], check=True)


def save_report(directory, report):
    (directory / "report.json").write_text(json.dumps(report, indent=2) + "\n")


def require_library(baseline):
    if "plex_client_identifier" not in baseline:
        raise RuntimeError("No persistent Plex client identifier")
    if not baseline["track"]["count"] or not baseline["sources"]["count"]:
        raise RuntimeError("A synced Plex library is required. The old app is still installed.")


def check(udid, directory, report):
    def record(stage):
        device(udid, "apps", "terminate", BUNDLE)
        side = "old" if stage in ("baseline", "old_relaunch") else "new"
        if installed(udid) != identity(report[side]):
            raise RuntimeError(f"Wrong app at {stage}")
        report[side]["model"] = store_model(udid, directory / side)
        state = snapshot(udid)
        report[stage] = state
        print(stage, {k: v["count"] for k, v in state.items() if isinstance(v, dict)}, flush=True)
        save_report(directory, report)
        return state

    if "upgrade" in report:
        baseline = report["baseline"]
        after = report["upgrade"]
    else:
        baseline = record("baseline")
        if report["local_only"]:
            if "accentColor" not in baseline or baseline["sources"]["count"]:
                raise RuntimeError("Local check needs a custom accent and no connected libraries")
        else:
            require_library(baseline)
        launch(udid, offline=True)
        if record("old_relaunch") != baseline:
            raise RuntimeError("The baseline changed on relaunch. Let the old app finish syncing.")
        require_signed_out_icloud(udid)
        install(udid, directory / "new")
        launch(udid, offline=True)
        after = record("upgrade")
    if after.get("plex_client_identifier") != baseline.get("plex_client_identifier"):
        raise RuntimeError("Plex client identity changed on upgrade")
    if not report["local_only"]:
        launch(udid)
        sync(udid)
        report["refresh"] = "Full sync returned and library timestamps advanced. Individual playlist outcomes unavailable."
    launch(udid, offline=True)
    final = record("relaunch")
    changes = {stage: sorted(k for k in baseline if state.get(k) != baseline[k])
               for stage, state in (("upgrade", after), ("relaunch", final))}
    report["changes"] = changes
    report["untested"] = [key for key in ("playlist_order", "downloads") if not baseline[key]["count"]]
    if report["local_only"]:
        report["untested"].extend(["Plex account", "library contents", "sync"])
    report["result"] = "REVIEW" if any(changes.values()) else "PASS: stored data matched"
    save_report(directory, report)
    print(report["result"], changes, "Untested:", report["untested"])
    return int(any(changes.values()))


def sync(udid):
    store = database(udid)

    def timestamps():
        with closing(sqlite3.connect(store.as_uri() + "?mode=ro", uri=True)) as db:
            return dict(db.execute("SELECT ZCOMPOSITEKEY, ZLASTSYNCEDAT FROM ZCDMUSICSOURCE WHERE ZLIBRARYID != ''"))

    logs = store.parent / "Ensemble/Logs"
    log = max(logs.glob("session-*.log"), key=lambda p: p.stat().st_mtime)
    with log.open(errors="replace") as stream:
        deadline = time.monotonic() + 180
        while "AppDelegate: Startup sync complete" not in stream.read():
            if time.monotonic() >= deadline:
                raise RuntimeError("Startup sync did not finish within three minutes")
            time.sleep(1)
        before = timestamps()
        device(udid, "open-url", "ensemble://debug/sync?mode=full")
        requested = time.monotonic()
        started = False
        confirmed = False
        while time.monotonic() - requested < 300:
            lines = stream.readlines()
            if not started:
                started = any("event=syncStarted mode=full" in line for line in lines)
                if not started and not confirmed:
                    labels = {e.get("label") for e in device(udid, "elements")["elements"]}
                    if {"Open in “Ensemble”?", "Open", "Cancel"} <= labels:
                        device(udid, "tap", "--text", "Open")
                        confirmed = True
                if not started and time.monotonic() - requested > 60:
                    raise RuntimeError("Full sync did not start. Check the Ensemble URL prompt.")
            if any(marker in line for line in lines for marker in (
                "Sync failed for ", "playlist bodies unresolved", "is not proven complete"
            )):
                raise RuntimeError("Sync log reports incomplete results")
            if started and any("event=syncFinished mode=full" in line for line in lines):
                after = timestamps()
                if not before or any((after.get(key) or 0) <= (date or 0) for key, date in before.items()):
                    raise RuntimeError("Full sync returned without refreshing every library")
                return
            time.sleep(1)
    raise RuntimeError("Full sync did not finish within five minutes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, type=UUID, help="Dedicated iPhone simulator UDID")
    parser.add_argument("--from", dest="old", default="v0.3.0")
    parser.add_argument("--to", dest="new", default="HEAD")
    parser.add_argument("--reuse", type=Path, help="Reuse a run's old and new builds")
    parser.add_argument("--resume", action="store_true", help="Continue an interrupted --reuse run on the same simulator")
    parser.add_argument("--local-only", action="store_true", help="Check signed-out migration and accent persistence")
    args = parser.parse_args()
    if args.resume and not args.reuse:
        parser.error("--resume requires --reuse")
    udid = str(args.device).upper()
    directory = Path(tempfile.mkdtemp(prefix="ensemble-upgrade-"))
    print("Run directory:", directory, flush=True)
    for side in ("old", "new"):
        if args.reuse:
            (directory / side).symlink_to(args.reuse.resolve() / side)
        else:
            build(getattr(args, side), directory / side)
    report = {side: json.loads((directory / side / "build.json").read_text()) for side in ("old", "new")}
    if tuple(map(int, report["old"]["version"].split("."))) >= tuple(map(int, report["new"]["version"].split("."))):
        raise ValueError("An upgrade requires a newer candidate version")
    with simulator(udid, directory.name) as sim:
        report.update(device=udid, os=sim["osVersion"], local_only=args.local_only, result="INCOMPLETE")
        save_report(directory, report)
        require_signed_out_icloud(udid)
        current = installed(udid)
        if args.resume:
            previous = json.loads((args.reuse / "report.json").read_text())
            if previous["device"] != udid or previous["result"] != "INCOMPLETE":
                raise RuntimeError("Resume requires an incomplete run on the same simulator")
            if current == identity(report["new"]) and "upgrade" in previous:
                if any(identity(previous[side]) != identity(report[side]) for side in ("old", "new")):
                    raise RuntimeError("Builds do not match the saved snapshots")
                if args.local_only != previous["local_only"]:
                    raise RuntimeError("Resume with the same --local-only setting")
                store_model(udid, directory / "new")
                snapshot(udid)
                save_report(directory, previous)
                return check(udid, directory, previous)
            if current != identity(report["old"]):
                raise RuntimeError("Resume requires the same simulator and baseline build")
            store_model(udid, directory / "old")
            snapshot(udid)
        else:
            if current is not None:
                raise RuntimeError("Ensemble is already installed. Use a fresh simulator.")
            install(udid, directory / "old")
        launch(udid)
        if args.local_only:
            input("Change the accent color in Settings, return to Feed, then press Return. ")
        else:
            input("Link Plex, finish syncing, open a playlist and download a track. Return to Feed and press Return. ")
        subprocess.run([LOCK, "acquire", "sim-" + udid, directory.name, "45"], check=True)
        if installed(udid) != identity(report["old"]):
            raise RuntimeError("The baseline build changed")
        return check(udid, directory, report)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, RuntimeError, ValueError, sqlite3.Error, subprocess.SubprocessError) as error:
        sys.exit(str(error))
