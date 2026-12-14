#!/usr/bin/env python3
"""Disposable v2.1.2 two-peer gate; never opens the owner's sync state."""
import argparse
import datetime
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time
import urllib.parse
import urllib.request
import uuid
import xml.etree.ElementTree as ET


def main():
    project = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", type=Path)
    args = parser.parse_args()
    binary = project / "Vendor/Syncthing/syncthing"
    version = subprocess.check_output([str(binary), "--version"], text=True)
    if version.split()[1] != "v2.1.2":
        raise RuntimeError("pinned version required")
    derived = project / ".build/DerivedDataAgentCLI"
    cli = args.cli or derived / "Build/Products/Debug/mississipeerctl"
    if args.cli is None:
        subprocess.run(["xcodebuild", "-quiet", "build", "-project", str(project / "Mississipeer.xcodeproj"),
                        "-scheme", "mississipeerctl", "-configuration", "Debug",
                        "-destination", "generic/platform=macOS", "-derivedDataPath", str(derived),
                        "CODE_SIGNING_ALLOWED=NO"], check=True)
    os.umask(0o077)
    scratch = project / ".build/agent-cli-integration"
    scratch.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(dir=scratch))
    processes = []
    checks = []

    def check(condition, name):
        if not condition:
            raise RuntimeError(name)
        checks.append(name)
        print("agent-cli integration: PASS " + name, flush=True)

    def stop(peer):
        peer["process"].terminate()
        try:
            peer["process"].wait(timeout=30)
        except subprocess.TimeoutExpired:
            raise RuntimeError("disposable engine shutdown deadline after " + str(len(checks)) + " checks") from None

    def port():
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            return sock.getsockname()[1]

    def timestamp():
        return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    def write_json(path, value):
        temporary = path.with_suffix(".tmp")
        temporary.write_text(json.dumps(value), encoding="utf-8")
        temporary.chmod(0o600)
        temporary.replace(path)

    def request(peer, route, method="GET", body=None, query=None):
        url = "http://127.0.0.1:%s%s" % (peer["api"], route)
        if query:
            url += "?" + urllib.parse.urlencode(query)
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method,
            headers={"X-API-Key": peer["key"], "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=30) as response:
            data = response.read()
            return json.loads(data) if data else None

    def start(peer):
        process = subprocess.Popen([str(binary), "serve", "--home=" + str(peer["home"]),
            "--no-browser", "--no-restart", "--no-upgrade"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        processes.append(process)
        peer["process"] = process
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            try:
                peer["id"] = request(peer, "/rest/system/status")["myID"]
                break
            except Exception:
                if process.poll() is not None:
                    raise RuntimeError("disposable engine exited")
                time.sleep(0.1)
        else:
            raise RuntimeError("disposable engine startup deadline")
        write_json(peer["state"] / "runtime.json", {
            "apiBaseURL": "http://127.0.0.1:%s" % peer["api"], "apiKey": peer["key"],
            "processIdentifier": process.pid, "version": "v2.1.2", "startedAt": timestamp()})

    def make_peer(name):
        base = root / name
        base.mkdir()
        home, folder, state = base / "home", base / "folder", base / "state"
        folder.mkdir()
        state.mkdir()
        peer = dict(home=home, folder=folder, state=state, api=port(), sync=port(),
                    key=uuid.uuid4().hex, folder_id=str(uuid.uuid4()))
        subprocess.run([str(binary), "generate", "--home=" + str(home), "--no-port-probing"],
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
        for key, value in {"globalAnnounceEnabled": "false", "localAnnounceEnabled": "false",
            "relaysEnabled": "false", "natEnabled": "false", "crashReportingEnabled": "false",
            "urAccepted": "-1", "autoUpgradeIntervalH": "0"}.items():
            element = options.find(key)
            if element is None:
                element = ET.SubElement(options, key)
            element.text = value
        config.write(home / "config.xml", encoding="utf-8", xml_declaration=True)
        start(peer)
        return peer

    def invoke(peer, command, expected=0):
        write_json(peer["state"] / "heartbeat.json", {"processIdentifier": peer["process"].pid, "updatedAt": timestamp()})
        environment = dict(os.environ, MISSISSIPEER_AGENT_SYNC_DIRECTORY=str(peer["state"]))
        try:
            result = subprocess.run([str(cli)] + command, env=environment, capture_output=True,
                                    text=True, timeout=45)
        except subprocess.TimeoutExpired:
            raise RuntimeError("CLI deadline expired: " + command[0] + " after " + str(len(checks)) + " checks") from None
        if result.returncode != expected:
            code = json.loads(result.stdout).get("error", "unknown")
            raise RuntimeError("CLI command exit: " + command[0] + " expected " + str(expected) + " got " + str(result.returncode) + " (" + code + ")")
        return json.loads(result.stdout)

    try:
        a, b = make_peer("a"), make_peer("b")
        for local, remote in [(a, b), (b, a)]:
            request(local, "/rest/config/devices/" + remote["id"], "PUT", {
                "deviceID": remote["id"], "name": "Disposable", "addresses": ["tcp://127.0.0.1:%s" % remote["sync"]]})
            request(local, "/rest/config/folders/agent-integration", "PUT", {
                "id": "agent-integration", "label": "Disposable", "path": str(local["folder"]),
                "type": "sendreceive", "paused": local is b, "rescanIntervalS": 3600,
                "fsWatcherEnabled": False, "devices": [{"deviceID": local["id"]}, {"deviceID": remote["id"]}]})
            write_json(local["state"] / "configuration.json", {"version": 2, "folders": [{
                "id": local["folder_id"], "syncthingFolderID": "agent-integration", "name": "Disposable",
                "localURL": local["folder"].as_uri(), "mode": "sendReceive",
                "sharedWithSyncthingDeviceIDs": [remote["id"]], "isControlFolder": False,
                "isPaused": local is b, "createdAt": timestamp()}]})

        content = b"hello"
        (a["folder"] / "file.txt").write_bytes(content)
        checkpoint = ["checkpoint", "--folder", a["folder_id"], "--file", "file.txt"]
        token = invoke(a, checkpoint)["revision"]
        check(invoke(a, checkpoint)["revision"] == token, "unchanged checkpoint reuses stable private revision")
        wait = ["wait-until-synced", "--revision", token]
        check(invoke(a, wait + ["--timeout", "0.2"], expected=2)["error"] == "timeout",
              "paused peer cannot acknowledge revision")
        check(invoke(a, ["pause", "--path", str(a["folder"])])["applied"], "pause applied through CLI")
        check(json.loads((a["state"] / "configuration.json").read_text())["folders"][0]["isPaused"],
              "pause persisted in managed configuration")
        check(invoke(a, ["resume", "--folder", a["folder_id"]])["applied"], "resume applied through CLI")
        invoke(b, ["resume", "--folder", b["folder_id"]])
        check(invoke(a, wait + ["--timeout", "20"])["state"] == "synced", "exact revision acknowledged by peer")
        check((b["folder"] / "file.txt").read_bytes() == content, "peer bytes match source")

        info = invoke(a, ["status", "--path", str(a["folder"]), "--file", "file.txt"])
        encoded = json.dumps(info)
        if not info["folders"][0]["files"]:
            raise RuntimeError("file status failed: " + info["folders"][0].get("error", "unknown"))
        check(all(value not in encoded for value in [a["id"], b["id"], str(root), a["key"], "file.txt"]),
              "status output redacts private identifiers and paths")
        check(bool(info["folders"][0]["files"][0]["acknowledgedPeers"]), "file status reports acknowledgement")

        multi = bytes([7]) * (128 * 1024 + 19)
        (a["folder"] / "empty.bin").write_bytes(b"")
        (a["folder"] / "multi.bin").write_bytes(multi)
        byte_revision = invoke(a, ["checkpoint", "--folder", a["folder_id"],
            "--file", "empty.bin", "--file", "multi.bin"])["revision"]
        check(invoke(a, ["wait-until-synced", "--revision", byte_revision, "--timeout", "20"])["state"] == "synced",
              "empty and multiple-block indexed hashes verified against bytes")
        check((b["folder"] / "empty.bin").read_bytes() == b"", "empty peer file matches")
        check((b["folder"] / "multi.bin").read_bytes() == multi, "multiple-block peer file matches")

        path = a["folder"] / "file.txt"
        old_stat = path.stat()
        path.write_bytes(b"world")
        os.utime(path, ns=(old_stat.st_atime_ns, old_stat.st_mtime_ns))
        check(invoke(a, wait + ["--timeout", "1"], expected=4)["error"] == "unindexedChange",
              "unscanned same-size timestamp-preserving edit rejected")
        os.utime(path, ns=(old_stat.st_atime_ns, old_stat.st_mtime_ns + 1_000_000_000))
        new_token = invoke(a, checkpoint)["revision"]
        check(new_token != token, "changed content gets a new revision")
        check(invoke(a, wait + ["--timeout", "1"], expected=4)["error"] == "superseded",
              "superseded revision cannot succeed")
        invoke(a, ["wait-until-synced", "--revision", new_token, "--timeout", "20"])
        check((b["folder"] / "file.txt").read_bytes() == b"world", "updated peer bytes match")

        path.unlink()
        deletion = invoke(a, checkpoint)["revision"]
        check(invoke(a, ["wait-until-synced", "--revision", deletion, "--timeout", "20"])["state"] == "synced",
              "deletion revision acknowledged")
        check(not (b["folder"] / "file.txt").exists(), "peer deletion matches explicit user deletion")

        # Holds and project skip rules (DEC-0040).
        def paused(peer):
            return request(peer, "/rest/config/folders/agent-integration")["paused"]

        def eventually(condition, name, seconds=30):
            deadline = time.monotonic() + seconds
            while not condition():
                if time.monotonic() > deadline:
                    raise RuntimeError(name)
                time.sleep(0.2)
            check(True, name)

        def hook(peer, event, cwd, session="claude-session"):
            write_json(peer["state"] / "heartbeat.json", {"processIdentifier": peer["process"].pid, "updatedAt": timestamp()})
            environment = dict(os.environ, MISSISSIPEER_AGENT_SYNC_DIRECTORY=str(peer["state"]))
            environment.pop("CLAUDE_PROJECT_DIR", None)
            result = subprocess.run([str(cli), "claude-hook"], env=environment, capture_output=True, text=True, timeout=45,
                input=json.dumps({"session_id": session, "cwd": str(cwd), "hook_event_name": event, "tool_input": {"x": 1}}))
            if result.returncode != 0 or result.stdout or result.stderr:
                raise RuntimeError("hook was not silent: " + event)

        (a["folder"] / "shared.txt").write_bytes(b"one")
        base = invoke(a, ["checkpoint", "--folder", a["folder_id"], "--file", "shared.txt"])["revision"]
        invoke(a, ["wait-until-synced", "--revision", base, "--timeout", "20"])
        hold = invoke(a, ["hold", "--path", str(a["folder"]), "--agent", "One"])
        check(hold["applied"] and paused(a), "hold pauses the engine folder")
        check(not json.loads((a["state"] / "configuration.json").read_text())["folders"][0]["isPaused"],
              "hold leaves the owner's pause setting alone")
        invoke(a, ["hold", "--folder", a["folder_id"], "--hold", "second", "--agent", "Two"])
        (a["folder"] / "shared.txt").write_bytes(b"half")
        (b["folder"] / "from-b.txt").write_bytes(b"incoming")
        request(b, "/rest/db/scan", "POST", query={"folder": "agent-integration"})
        time.sleep(3)
        check((b["folder"] / "shared.txt").read_bytes() == b"one" and not (a["folder"] / "from-b.txt").exists(),
              "nothing is sent or received while held")
        (a["folder"] / "shared.txt").write_bytes(b"finished")
        invoke(a, ["release", "--hold", hold["hold"]])
        check(paused(a), "folder stays still while another agent works")
        check(invoke(a, ["resume", "--folder", a["folder_id"]], expected=3)["error"] == "folderHeld",
              "resume cannot end another agent's hold")
        check(invoke(a, ["release", "--hold", "second"])["applied"] and not paused(a), "last release resumes sync")
        eventually(lambda: (b["folder"] / "shared.txt").read_bytes() == b"finished"
                   and (a["folder"] / "from-b.txt").exists(), "finished work and waiting changes sync after release")
        check(not [p for peer in (a, b) for p in peer["folder"].rglob("*sync-conflict*")],
              "holding and releasing creates no conflict copies")
        check(invoke(a, ["renew", "--hold", "second"], expected=4)["error"] == "holdNotFound", "a released hold cannot be renewed")

        hook(a, "UserPromptSubmit", a["folder"])
        check(paused(a), "Claude Code prompt holds the folder")
        hook(a, "PreToolUse", a["folder"])
        hook(a, "Stop", a["folder"])
        check(not paused(a), "Claude Code stop releases it")
        hook(a, "UserPromptSubmit", root, session="elsewhere")
        check("elsewhere" not in (a["state"] / "agent-holds.json").read_text(), "hook ignores folders that are not synced")

        # The names come from the app's source, so this engine judges the shipped rules.
        rules = (project / "Shared/ProjectFolderRules.swift").read_text(encoding="utf-8")
        shipped = re.findall(r'"([^"]+)"', re.search(r"generatedNames = \[(.*?)\]", rules, re.S).group(1)
                             + re.search(r"generatedPaths = \[(.*?)\]", rules, re.S).group(1))
        if "node_modules" not in shipped or ".claude/worktrees" not in shipped:
            raise RuntimeError("could not read the shipped rules")
        request(a, "/rest/db/ignores", "POST", {"ignore": [".git"] + shipped + ["/app/dist \\[1\\]"]},
                query={"folder": "agent-integration"})
        skipped = ["app/" + name + "/inner/file" for name in [".git"] + shipped] + [
            ".git/HEAD", "node_modules/x", ".claude/worktrees/w/file", "app/dist [1]/out"]
        kept = ["app/main.swift", "app/build/real.txt", "app/.gitignore", ".claude/settings.json", "other/dist [1]/out"]
        for name in skipped + kept:
            target = a["folder"] / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(name.encode())
        request(a, "/rest/db/scan", "POST", query={"folder": "agent-integration"})
        eventually(lambda: all((b["folder"] / name).exists() for name in kept), "project files reach the peer")
        check(not any((b["folder"] / name).exists() for name in skipped), "Git data and generated files do not")
        shutil.rmtree(b["folder"] / "app")
        request(b, "/rest/db/scan", "POST", query={"folder": "agent-integration"})
        eventually(lambda: not (a["folder"] / "app/main.swift").exists(), "peer deletion of a project file arrives")
        time.sleep(2)
        check(all((a["folder"] / name).exists() for name in skipped), "a peer deleting the project never deletes skipped files")

        def folder_errors():
            return request(a, "/rest/folder/errors", query={"folder": "agent-integration"}).get("errors") or []
        eventually(lambda: bool(folder_errors()), "the kept folder is reported instead of silently dropped")
        shutil.rmtree(a["folder"] / "app")
        request(a, "/rest/db/scan", "POST", query={"folder": "agent-integration"})
        eventually(lambda: not folder_errors(), "removing the kept files clears the report", seconds=90)

        stop(a)
        start(a)
        check(invoke(a, ["wait-until-synced", "--revision", deletion, "--timeout", "20"])["state"] == "synced",
              "revision survives local engine restart")
        stop(b)
        check(invoke(a, ["wait-until-synced", "--revision", deletion, "--timeout", "0.2"], expected=2)["error"] == "timeout",
              "offline peer cannot reuse cached acknowledgement")
        invoke(a, ["forget-revision", "--revision", token])
        check(not (a["state"] / "AgentRevisions" / (token + ".json")).exists(), "private revision can be forgotten")
    finally:
        for process in processes:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=10)
        shutil.rmtree(root)
    print("agent-cli integration: %d checks passed; owned processes stopped; scratch removed" % len(checks))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Exception payloads can contain URLs, paths or API keys. They are not evidence.
        detail = str(error) if isinstance(error, RuntimeError) else type(error).__name__
        print("agent-cli integration: FAILED (%s)" % detail)
        raise SystemExit(1)
