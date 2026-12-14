#!/usr/bin/env python3
"""Runs the built MississipeerSyncAgent end to end; never opens the owner's sync state.

Every helper runs with its own home folder, inside a sandbox that cannot read the owner's
Mississipeer folder and can reach only this Mac. Most scenarios replace the engine with a
recorder, so every argument and REST call is seen. `--trace FILE` saves what was recorded,
without the random parts, so that two helper builds can be compared with `diff`.
"""
import argparse
import base64
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
import uuid
import xml.etree.ElementTree as ET

PEER = "P56IOI7-MZJNU2Y-IQGDREY-DM2MGTI-MGL3BXN-PQ6W5BM-TBBZ4TJ-XZWICQ2"
LOCAL = "MFZWI3D-BONSGYC-YLTMRWG-C43ENR5-QXGZDMM-FZWI3DP-BONSGYY-LTMRWAD"

RECORDER = r'''#!/usr/bin/python3
import http.server, json, os, sys, time, urllib.parse
log, mode, real = os.environ["RECORDER_LOG"], os.environ.get("RECORDER_MODE", ""), os.environ["RECORDER_REAL"]
def record(**entry):
    entry["at"] = time.time()
    with open(log, "a") as f: f.write(json.dumps(entry) + "\n")
args = sys.argv[1:]
if args == ["--version"]:
    print('syncthing %s "Recorder" (go1) x' % ("v2.1.20" if mode == "wrong-version" else "v2.1.2")); sys.exit()
record(run=args, key="STGUIAPIKEY" in os.environ, pid=os.getpid())
if args[0] == "generate": os.execv(real, [real] + args)
if mode == "crash": time.sleep(1); sys.exit(3)
port = int([a for a in args if a.startswith("--gui-address=")][0].rsplit(":", 1)[1])
started = time.time()
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self):
        url = urllib.parse.urlsplit(self.path)
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        record(call=self.command + " " + url.path, query=urllib.parse.parse_qsl(url.query),
               body=json.loads(body) if body else None,
               key=self.headers.get("X-API-Key") == os.environ["STGUIAPIKEY"])
        since = dict(urllib.parse.parse_qsl(url.query)).get("since")
        result = {
            "/rest/system/status": {"myID": "LOCAL", "uptime": int(time.time() - started)},
            "/rest/system/connections": {"connections": {"PEER": {"connected": True, "paused": False, "address": "192.0.2.1:22000"}}},
            "/rest/config/devices": [{"deviceID": "LOCAL", "name": "Mac"}, {"deviceID": "PEER", "name": "Peer", "addresses": ["dynamic"], "paused": False}],
            "/rest/config/folders": [{"id": "media&1", "label": "Media", "type": "sendreceive", "paused": False, "devices": [{"deviceID": "LOCAL"}, {"deviceID": "PEER"}]}], "/rest/cluster/pending/devices": {}, "/rest/cluster/pending/folders": {},
            "/rest/db/status": {"globalBytes": 100, "inSyncBytes": 50, "globalFiles": 3, "globalDirectories": 1},
            "/rest/events": [{"id": 5, "type": "DeviceConnected", "data": {"id": "PEER", "deviceName": "Peer Mac"}}] if since == "0" else [],
        }.get(url.path, {})
        data = json.dumps(result).replace("LOCAL", "%s").replace("PEER", "%s").encode()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
        if url.path == "/rest/system/shutdown": os._exit(0)
    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = answer
http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
'''.replace('.replace("LOCAL", "%s").replace("PEER", "%s")', f'.replace("LOCAL", "{LOCAL}").replace("PEER", "{PEER}")')

SANDBOX = '''(version 1)
(allow default)
(deny file-read-data file-write* (subpath "{owner}"))
(deny network-outbound)
(allow network-outbound (remote ip "localhost:*"))
(deny network-inbound)
(allow network-inbound (local ip "localhost:*"))
'''

# The stand-in for the app: starts the helper with its own process identifier.
PARENT = '''import os, subprocess, sys, time
p = subprocess.Popen([sys.argv[1], "--app-session-parent", str(os.getpid())])
print(p.pid, flush=True)
time.sleep(600)
'''


def wait(condition, timeout, name):
    deadline = time.time() + timeout
    while time.time() < deadline:
        value = condition()
        if value:
            return value
        time.sleep(0.1)
    raise RuntimeError("deadline: " + name)


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    # A finished child nobody collected still answers to a signal.
    state = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


def port_is_free(port):
    """The helper's own test. A port closed moments ago still counts as busy."""
    with socket.socket() as probe:
        try:
            probe.bind(("127.0.0.1", port))
        except OSError:
            return False
    return True


class Home:
    def __init__(self, suite, name):
        self.suite, self.name = suite, name
        self.root = suite.root / name
        self.sync = self.root / "Library/Application Support/Mississipeer/Sync"
        self.sync.mkdir(parents=True)
        self.log = self.root / "recorder.jsonl"
        self.helpers = []

    def start(self, helper, mode="", session=True):
        environment = dict(os.environ, CFFIXED_USER_HOME=str(self.root), HOME=str(self.root), RECORDER_LOG=str(self.log),
                           RECORDER_MODE=mode, RECORDER_REAL=str(self.suite.engine))
        command = ["/usr/bin/sandbox-exec", "-f", str(self.suite.profile)]
        executable = str(helper / "Contents/MacOS/MississipeerSyncAgent")
        command += ["/usr/bin/python3", "-c", PARENT, executable] if session else [executable]
        process = subprocess.Popen(command, env=environment, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        self.suite.processes.append(process)
        pid = int(process.stdout.readline()) if session else process.pid
        self.helpers.append(pid)
        return process, pid

    def read(self, name):
        try:
            return json.loads((self.sync / name).read_text())
        except (FileNotFoundError, json.JSONDecodeError):
            return None

    def runtime(self):
        return self.read("runtime.json")

    def entries(self):
        return [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def launches(self):
        return [e for e in self.entries() if e.get("run", [""])[0] == "serve"]

    def calls(self, path):
        return [e for e in self.entries() if e.get("call", "").endswith(path)]

    def rest(self, path):
        runtime = self.runtime()
        request = urllib.request.Request(runtime["apiBaseURL"] + path, headers={"X-API-Key": runtime["apiKey"]})
        return json.load(urllib.request.urlopen(request, timeout=10))

    def configure(self, background):
        media = self.root / "Media"
        media.mkdir(exist_ok=True)
        (media / "a.sync-conflict-1.txt").write_text("x")
        folder = {"localURL": media.as_uri(), "mode": "sendReceive", "sharedWithSyncthingDeviceIDs": [PEER],
                  "createdAt": "2026-01-01T00:00:00Z", "isPaused": False}
        document = {
            "version": 1, "preferences": {"backgroundSyncEnabled": background, "isHomeHub": False,
                                          "remoteConnectivityEnabled": True, "onboardingCompleted": True},
            "controlFolderID": "control", "pendingShareOperations": [], "shares": [], "folderGroups": ["only the app knows this"],
            # Seen long ago, so the first pass removes it and rewrites this file.
            "provisionalShareDevices": [{"syncthingDeviceID": LOCAL, "name": "Gone", "discoveredAt": "2026-01-01T00:00:00Z",
                                         "lastSeenAt": "2026-01-01T00:00:00Z"}],
            "folders": [
                dict(folder, id=str(uuid.UUID(int=1)).upper(), syncthingFolderID="media&1", name="Media", isControlFolder=False),
                dict(folder, id=str(uuid.UUID(int=2)).upper(), syncthingFolderID="control", name="Control", isControlFolder=True)],
            "pairedDevices": [{"id": str(uuid.UUID(int=3)).upper(), "name": "Peer", "role": "Player Device", "platform": "macOS",
                               "syncthingDeviceID": PEER, "capabilities": ["syncthing"], "trustState": "trusted",
                               "connectionState": "unknown", "hostedBytes": 0}]}
        (self.sync / "configuration.json").write_text(json.dumps(document))
        (self.sync / "local-test-identity.json").write_text(json.dumps(
            {"id": str(uuid.UUID(int=4)).upper(), "privateKey": base64.b64encode(bytes(range(32))).decode()}))

    def hold(self):
        now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        (self.sync / "agent-holds.json").write_text(json.dumps({"version": 1, "resuming": [], "overrides": [], "holds": [
            {"folder": str(uuid.UUID(int=1)).upper(), "session": "test", "agent": "Test", "startedAt": now, "renewedAt": now}]}))

    def clean(self, text):
        """Replaces what is random or local in recorded text."""
        settings = self.read("daemon-settings.json") or {}
        text = str(text)
        for key in ("apiKey", "guiUser", "guiPassword"):
            if settings.get(key):
                text = text.replace(settings[key], f"<{key}>")
        for key in ("guiPort", "syncPort"):
            if settings.get(key):
                text = re.sub(rf"\b{settings[key]}\b", f"<{key}>", text)
        # The same folder has two names on macOS; the longer one goes first.
        for path in (str(self.root), str(self.root).removeprefix("/private")):
            text = text.replace(path, "<home>")
        return text.replace(socket.gethostname(), "<host>")

    def configuration(self):
        """The engine's configuration file, as sorted text."""
        root = ET.parse(self.sync / "Syncthing/config.xml").getroot()
        lines = []

        def walk(element, path):
            attributes = " ".join(f"{k}={v}" for k, v in sorted(element.attrib.items()))
            lines.append(f"{path} [{attributes}] {(element.text or '').strip()}")
            for child in element:
                walk(child, f"{path}/{child.tag}")

        walk(root, root.tag)
        text = re.sub(r"[A-Z2-7]{7}(-[A-Z2-7]{7}){7}", "<device>", "\n".join(lines))
        text = re.sub(r"(gui/(password|apikey) \[\]) .*", r"\1 <random>", text)
        text = re.sub(r"(device \[.*name=).*?( |\])", r"\1<host>\2", text)
        text = re.sub(r"(unackedNotificationID|urUniqueID) \[\] .*", r"\1 [] <any>", text)
        return self.clean(text).splitlines()

    def files(self):
        return sorted(f"{oct(p.stat().st_mode & 0o777)} {p.relative_to(self.sync)}"
                      for p in self.sync.rglob("*") if p.is_file() and "index" not in str(p) and ".tmp." not in p.name)


class Suite:
    def __init__(self, helper, engine, root):
        self.engine, self.root = engine, root
        self.processes, self.homes, self.checks, self.trace = [], [], 0, {}
        self.profile = root / "isolated.sb"
        self.profile.write_text(SANDBOX.format(owner=Path.home() / "Library/Application Support/Mississipeer"))
        self.real = self.copy(helper, "Real")
        self.recorder = self.copy(helper, "Recorder")
        target = self.recorder / "Contents/Resources/Syncthing/syncthing"
        target.unlink()
        target.write_text(RECORDER)
        target.chmod(0o755)

    def copy(self, helper, name):
        destination = self.root / name / helper.name
        shutil.copytree(helper, destination, symlinks=True)
        plist = destination / "Contents/Info.plist"
        info = plistlib.loads(plist.read_bytes())
        # Use an identity file. The Keychain holds the owner's real one.
        info["MississipeerLocalTestBuild"] = True
        plist.write_bytes(plistlib.dumps(info))
        return destination

    def home(self, name):
        home = Home(self, name)
        self.homes.append(home)
        return home

    def check(self, condition, name):
        if not condition:
            raise RuntimeError(name)
        self.checks += 1
        print("sync-agent: PASS " + name, flush=True)

    def passes(self, home):
        """The calls between heartbeat and sleep, for the first two passes after start-up."""
        result = []
        for entry in home.entries():
            if "run" in entry:
                result.append({"run": [home.clean(a) for a in entry["run"]], "key": entry["key"]})
            elif entry["call"] != "GET /rest/noauth/health":
                result.append({"call": entry["call"], "query": entry["query"], "body": json.loads(home.clean(json.dumps(entry["body"]))),
                               "key": entry["key"]})
        second = [i for i, e in enumerate(result) if e.get("call") == "GET /rest/events"][1]
        return result[:second + 1]

    def first_start_and_restart(self):
        home = self.home("first")
        home.configure(background=False)
        home.hold()
        _, pid = home.start(self.recorder)
        wait(home.runtime, 60, "first runtime")
        wait(lambda: len(home.calls("/rest/events")) >= 3, 40, "three passes")
        runtime, heartbeat, settings = home.runtime(), home.read("heartbeat.json"), home.read("daemon-settings.json")
        serve = home.launches()[0]
        self.check(runtime["processIdentifier"] == serve["pid"] == heartbeat["processIdentifier"], "runtime and heartbeat name the engine")
        self.check(runtime["version"] == "v2.1.2" and runtime["syncPort"] == settings["syncPort"], "runtime has the measured version and port")
        self.check(8385 <= settings["guiPort"] <= 8585 and 22001 <= settings["syncPort"] <= 22999, "ports are in Mississipeer's ranges")
        self.check(all(e["key"] for e in home.entries() if "call" in e and "noauth" not in e["call"]), "every call is authenticated")
        manifest = json.loads(next((home.sync / "Control/manifests").glob("*.json")).read_text())
        for volatile in ("emittedAt", "displayName"):
            manifest["manifest"][volatile] = "<any>"
        manifest["signature"] = len(base64.b64decode(manifest["signature"]))
        document = home.read("configuration.json")
        self.check(document["provisionalShareDevices"] == [] and document["folderGroups"] == ["only the app knows this"]
                   and all(folder["isPaused"] is False for folder in document["folders"]),
                   "rewriting the app's configuration keeps what only the app knows")
        times = [e["at"] for e in home.calls("/rest/events")]
        self.check(all(4.9 < b - a < 6.5 for a, b in zip(times, times[1:])), "a pass runs every 5 s")
        self.trace["first start"] = {
            "calls": self.passes(home), "configuration": home.configuration(), "files": home.files(),
            "app configuration": json.loads(home.clean((home.sync / "configuration.json").read_text().replace("\\/", "/"))),
            "runtime": sorted(runtime), "heartbeat": sorted(heartbeat), "settings": sorted(settings), "manifest": manifest,
            "runtime text": re.sub(r'"(startedAt|processIdentifier)" : .*?(,?)\n', r'"\1" : <any>\2\n',
                                   home.clean((home.sync / "runtime.json").read_text().replace("\\/", "/")))}
        os.kill(pid, signal.SIGTERM)
        wait(lambda: not alive(pid), 20, "helper ends after SIGTERM")
        self.check(not alive(serve["pid"]) and not home.runtime() and not home.read("heartbeat.json"), "SIGTERM stops the engine and removes its files")

        # Hostile or old settings in the engine's file are put back; folders stay.
        config = home.sync / "Syncthing/config.xml"
        tree = ET.parse(config)
        options = tree.getroot().find("options")
        options.find("relaysEnabled").text = "false"
        options.find("autoUpgradeIntervalH").text = "12"
        options.remove(options.find("urAccepted"))
        for extra in ("tcp://192.0.2.9:1", "default"):
            ET.SubElement(options, "listenAddress").text = extra
        ET.SubElement(tree.getroot(), "folder", {"id": "kept", "label": "Kept", "path": "/nowhere"})
        tree.write(config)
        home.log.unlink()
        self.wait_for_ports(settings)
        _, pid = home.start(self.recorder)
        wait(home.runtime, 60, "second runtime")
        self.check(home.read("daemon-settings.json") == settings, "a restart keeps keys and ports")
        self.check(any("id=kept" in line for line in home.configuration()), "a restart keeps folders")
        wait(lambda: len(home.calls("/rest/events")) >= 2, 40, "two passes")
        self.trace["restart"] = {"calls": self.passes(home), "configuration": home.configuration()}

        # A killed helper leaves its engine behind; the next one ends it first.
        engine = home.launches()[-1]["pid"]
        os.kill(pid, signal.SIGKILL)
        self.check(alive(engine), "a killed helper leaves its engine")
        for process in self.processes:
            process.kill()
        home.log.unlink()
        _, pid = home.start(self.recorder)
        wait(lambda: home.launches() and home.launches()[-1]["pid"] != engine, 60, "new engine")
        self.check(not alive(engine) and home.entries()[0]["call"] == "POST /rest/system/shutdown", "the next helper ends the engine left behind")
        self.trace["left behind"] = [e.get("call") or e["run"][0] for e in home.entries()][:2]
        self.stop(pid)

    def busy_ports(self):
        home = self.home("busy")
        home.configure(background=False)
        _, pid = home.start(self.recorder)
        wait(home.runtime, 60, "runtime")
        before = home.read("daemon-settings.json")
        self.stop(pid)
        self.wait_for_ports(before)
        blockers = []
        for port in (before["guiPort"], before["syncPort"]):
            blocker = socket.socket()
            blocker.bind(("127.0.0.1", port))
            blockers.append(blocker)
        _, pid = home.start(self.recorder)
        wait(home.runtime, 60, "runtime on other ports")
        after = home.read("daemon-settings.json")
        # The first free port, which may be a lower one that was still closing before.
        print(f"sync-agent: ports {before['guiPort']}, {before['syncPort']} -> {after['guiPort']}, {after['syncPort']}")
        self.check(after["guiPort"] != before["guiPort"] and after["syncPort"] != before["syncPort"]
                   and 8385 <= after["guiPort"] <= 8585 and 22001 <= after["syncPort"] <= 22999, "busy ports are replaced")
        self.check({k: v for k, v in after.items() if "Port" not in k} == {k: v for k, v in before.items() if "Port" not in k},
                   "replacing a port keeps the keys")
        self.check(any(f"tcp://0.0.0.0:<syncPort>" in line for line in home.configuration()), "the engine file follows the new port")
        for blocker in blockers:
            blocker.close()
        self.stop(pid)

    def failures(self):
        home = self.home("crash")
        home.configure(background=False)
        _, pid = home.start(self.recorder, mode="crash")
        wait(lambda: len(home.launches()) >= 4, 60, "four launches")
        times = [e["at"] for e in home.launches()]
        # Each run lasts about 1 s, plus up to 2 s to start and notice.
        gaps = [b - a for a, b in zip(times, times[1:])]
        self.check(all(delay + 0.9 < gap < delay + 4 for delay, gap in zip((2, 4, 8), gaps)), "crashes are retried after 2, 4 and 8 s")
        self.trace["crash"] = (home.sync / "agent-error.log").read_text().split(" ", 1)[1]
        self.stop(pid)

        home = self.home("version")
        home.configure(background=False)
        _, pid = home.start(self.recorder, mode="wrong-version")
        error = wait(lambda: (home.sync / "agent-error.log").exists() and (home.sync / "agent-error.log").read_text(), 60, "version error")
        self.check(not home.entries(), "another engine version is never run")
        self.trace["wrong version"] = error.split(" ", 1)[1]
        self.stop(pid)

    def login_item(self):
        home = self.home("login")
        home.configure(background=False)
        process, _ = home.start(self.recorder, session=False)
        process.wait(timeout=10)
        self.check(not home.entries() and not home.runtime(), "a login item does nothing while background sync is off")
        home.configure(background=True)
        process, pid = home.start(self.recorder, session=False)
        wait(home.runtime, 60, "login item runtime")
        home.configure(background=False)
        process.wait(timeout=20)
        self.check(not home.runtime() and not alive(home.launches()[0]["pid"]), "a login item stops when background sync is turned off")

    def older_helper(self):
        home = self.home("legacy")
        home.configure(background=False)

        def beat():
            stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            (home.sync / "heartbeat.json").write_text(json.dumps({"processIdentifier": 1, "updatedAt": stamp}))

        beat()
        _, pid = home.start(self.recorder)
        for _ in range(5):
            time.sleep(5)
            beat()
        self.check(not home.launches(), "a helper waits while an older helper without the lock is alive")
        wait(home.launches, 60, "takeover")
        self.check(True, "it takes over once that heartbeat stops")
        self.stop(pid)

    def real_handover(self):
        home = self.home("real")
        home.configure(background=False)
        _, first = home.start(self.real)
        wait(home.runtime, 90, "real engine")
        runtime = home.runtime()
        identity = home.rest("/rest/system/status")["myID"]
        self.check(home.rest("/rest/system/version")["version"] == "v2.1.2", "the real engine answers")
        options = json.loads(home.clean(json.dumps(home.rest("/rest/config/options"))))
        options["urUniqueId"] = "<any>"
        self.trace["real engine"] = {"options": options, "configuration": home.configuration(),
                                     "gui": sorted(home.rest("/rest/config/gui"))}
        parent, second = home.start(self.real)
        time.sleep(12)
        self.check(alive(second) and home.runtime() == runtime, "a second helper waits and changes nothing")
        os.kill(first, signal.SIGTERM)
        # One read: the first helper deletes the file as it leaves.
        wait(lambda: (home.runtime() or runtime)["processIdentifier"] != runtime["processIdentifier"], 60, "handover")
        self.check(home.rest("/rest/system/status")["myID"] == identity, "the second helper takes over with the same device ID")
        self.check(not alive(runtime["processIdentifier"]), "the first engine has ended")
        engine = home.runtime()["processIdentifier"]
        parent.kill()
        parent.wait()
        wait(lambda: not alive(second) and not alive(engine), 30, "end with the app")
        self.check(not home.runtime(), "helper and engine end when the app is killed")

    def wait_for_ports(self, settings):
        wait(lambda: port_is_free(settings["guiPort"]) and port_is_free(settings["syncPort"]), 90, "ports are free again")

    def stop(self, pid):
        if alive(pid):
            os.kill(pid, signal.SIGTERM)
        wait(lambda: not alive(pid), 45, "helper stops")

    def close(self):
        for pid in [pid for home in self.homes for pid in home.helpers]:
            if alive(pid):
                os.kill(pid, signal.SIGTERM)
        time.sleep(2)
        for process in self.processes:
            process.kill()
        # Only engines started from this run's own folder.
        for line in subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True).stdout.splitlines():
            pid, command = line.strip().split(" ", 1)
            if str(self.root) in command and int(pid) != os.getpid():
                os.kill(int(pid), signal.SIGKILL)


def main():
    project = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser()
    parser.add_argument("--helper", type=Path, help="a built MississipeerSyncAgent.app; built here if left out")
    parser.add_argument("--trace", type=Path, help="write the recorded behaviour here")
    args = parser.parse_args()
    helper = args.helper
    if helper is None:
        derived = project / ".build/DerivedDataSyncAgent"
        subprocess.run(["xcodebuild", "-quiet", "build", "-project", str(project / "Mississipeer.xcodeproj"),
                        "-scheme", "Mississipeer", "-configuration", "Debug", "-destination", "platform=macOS,arch=arm64",
                        "-derivedDataPath", str(derived), "CODE_SIGNING_ALLOWED=NO"], check=True)
        helper = derived / "Build/Products/Debug/MississipeerSyncAgent.app"
    # Short, because the sandbox and the engine both see resolved paths.
    root = Path(os.path.realpath(tempfile.mkdtemp(prefix="sync-agent-")))
    suite = Suite(helper.resolve(), project / "Vendor/Syncthing/syncthing", root)
    try:
        suite.first_start_and_restart()
        suite.busy_ports()
        suite.failures()
        suite.login_item()
        suite.older_helper()
        suite.real_handover()
    finally:
        suite.close()
        shutil.rmtree(root, ignore_errors=True)
    if args.trace:
        args.trace.write_text(json.dumps(suite.trace, indent=1, sort_keys=True) + "\n")
    print(f"sync-agent: {suite.checks} checks passed")


if __name__ == "__main__":
    sys.exit(main())
