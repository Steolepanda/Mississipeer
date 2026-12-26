#!/usr/bin/env python3
"""Two disposable v2.1.2 engines that both start with a copy of a folder (DEC-0048).

Shows that matching files are not sent again, that a file which differs is kept
on both sides, that a file only one side has is never removed, and that skipped
items stay apart. Loopback only; never opens the owner's sync state.
"""
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
import uuid
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor

PROJECT = Path(__file__).resolve().parent.parent
BINARY = PROJECT / "Vendor/Syncthing/syncthing"
RULES = ".git\nbuild\n"
BIG = os.urandom(6_000_000)
processes = []


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def request(peer, route, method="GET", body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request("http://127.0.0.1:%s%s" % (peer["api"], route), data=data, method=method,
                                 headers={"X-API-Key": peer["key"], "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as response:
        data = response.read()
        return json.loads(data) if data else None


def make_peer(root, name):
    home = root / name
    peer = dict(home=home, folder=root / (name + "-folder"), api=port(), sync=port(), key=uuid.uuid4().hex)
    subprocess.run([str(BINARY), "generate", "--home=" + str(home), "--no-port-probing"],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    config = ET.parse(home / "config.xml")
    for element in list(config.getroot().findall("folder")):
        config.getroot().remove(element)
    gui = config.getroot().find("gui")
    gui.set("tls", "false")
    gui.find("address").text = "127.0.0.1:%s" % peer["api"]
    gui.find("apikey").text = peer["key"]
    options = config.getroot().find("options")
    for element in list(options.findall("listenAddress")):
        options.remove(element)
    ET.SubElement(options, "listenAddress").text = "tcp://127.0.0.1:%s" % peer["sync"]
    for key, value in {"globalAnnounceEnabled": "false", "localAnnounceEnabled": "false", "relaysEnabled": "false",
                       "natEnabled": "false", "crashReportingEnabled": "false", "urAccepted": "-1",
                       "autoUpgradeIntervalH": "0", "reconnectionIntervalS": "5"}.items():
        element = options.find(key)
        if element is None:
            element = ET.SubElement(options, key)
        element.text = value
    config.write(home / "config.xml", encoding="utf-8", xml_declaration=True)
    process = subprocess.Popen([str(BINARY), "serve", "--home=" + str(home), "--no-browser", "--no-restart",
                                "--no-upgrade"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    processes.append(process)
    for _ in range(300):
        try:
            peer["id"] = request(peer, "/rest/system/status")["myID"]
            return peer
        except Exception:
            time.sleep(0.1)
    raise RuntimeError("engine startup deadline")


def write(folder, path, data, modified):
    file = folder / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_bytes(data)
    os.utime(file, (modified, modified))


def scenario(root, first_mode, second_mode):
    failures = []

    def check(condition, name):
        print("existing copy %s to %s: %s %s" % (first_mode, second_mode, "PASS" if condition else "FAIL", name), flush=True)
        if not condition:
            failures.append(name)

    root.mkdir()
    a, b = make_peer(root, "a"), make_peer(root, "b")
    old, new = time.time() - 9_000, time.time() - 5_000
    for peer in (a, b):
        write(peer["folder"], "same.bin", BIG, old)
        write(peer["folder"], ".stignore", RULES.encode(), old)
    write(a["folder"], "redated.bin", BIG[::-1], old)
    write(b["folder"], "redated.bin", BIG[::-1], new)
    write(a["folder"], "here-newer.txt", b"source", old)
    write(b["folder"], "here-newer.txt", b"edited on the second Mac", new)
    write(a["folder"], "there-newer.txt", b"newer source", new)
    write(b["folder"], "there-newer.txt", b"old", old)
    write(a["folder"], "only-a.txt", b"a", old)
    write(b["folder"], "only-b.txt", b"b", old)
    for peer, text in ((a, b"a"), (b, b"b")):
        write(peer["folder"], ".git/HEAD", text, old)
        write(peer["folder"], "build/out", text, old)

    # The device first: the engine drops an unknown device from a folder.
    for local, remote, mode in ((a, b, first_mode), (b, a, second_mode)):
        request(local, "/rest/config/devices/" + remote["id"], "PUT", {
            "deviceID": remote["id"], "name": "Disposable", "addresses": ["tcp://127.0.0.1:%s" % remote["sync"]]})
        request(local, "/rest/config/folders/copy", "PUT", {
            "id": "copy", "label": "Copy", "path": str(local["folder"]), "type": mode, "rescanIntervalS": 3600,
            "fsWatcherEnabled": False, "devices": [{"deviceID": local["id"]}, {"deviceID": remote["id"]}]})

    def settled():
        for peer in (a, b):
            status = request(peer, "/rest/db/status?folder=copy")
            if status["state"] != "idle" or status["needTotalItems"] or not status["globalFiles"]:
                return False
        return (b["folder"] / "only-a.txt").exists()

    deadline, quiet = time.monotonic() + 40, 0
    while time.monotonic() < deadline and quiet < 4:
        quiet = quiet + 1 if settled() else 0
        time.sleep(0.5)
    check(quiet >= 4, "both sides settle")
    received = [sum(c["inBytesTotal"] for c in request(p, "/rest/system/connections")["connections"].values()) for p in (a, b)]
    check(max(received) < 1_000_000, "matching files are not sent again (%d and %d bytes)" % tuple(received))
    listing = {p["home"].name: sorted(str(f.relative_to(p["folder"])) for f in p["folder"].rglob("*") if f.is_file()) for p in (a, b)}
    print(first_mode, second_mode, json.dumps(listing), flush=True)

    def texts(peer):
        return {f.read_bytes() for f in peer["folder"].glob("*.txt")}

    check({b"source", b"newer source", b"edited on the second Mac", b"old"} <= texts(b), "second Mac keeps both versions of a file that differs")
    check({b"source", b"newer source"} <= texts(a), "first Mac keeps its own versions")
    check((b["folder"] / "only-b.txt").read_bytes() == b"b", "a file only the second Mac has stays")
    check((a["folder"] / "only-a.txt").exists(), "a file only the first Mac has stays")
    check((a["folder"] / "only-b.txt").exists() == (first_mode == "sendreceive" and second_mode == "sendreceive"),
          "it reaches the first Mac only when both send and receive")
    for peer, text in ((a, b"a"), (b, b"b")):
        check((peer["folder"] / ".git/HEAD").read_bytes() == text and (peer["folder"] / "build/out").read_bytes() == text,
              "skipped items are untouched")
    return failures


def main():
    if subprocess.check_output([str(BINARY), "--version"], text=True).split()[1] != "v2.1.2":
        raise RuntimeError("pinned version required")
    scratch = PROJECT / ".build/existing-copy"
    scratch.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(dir=scratch))
    try:
        with ThreadPoolExecutor() as pool:
            runs = [pool.submit(scenario, root / name, first, second) for name, first, second in
                    (("receive", "sendonly", "receiveonly"), ("two-way", "sendreceive", "sendreceive"))]
            return 1 if [failure for run in runs for failure in run.result()] else 0
    finally:
        for process in processes:
            process.terminate()
        for process in processes:
            process.wait(timeout=30)
        shutil.rmtree(root, ignore_errors=True)


sys.exit(main())
