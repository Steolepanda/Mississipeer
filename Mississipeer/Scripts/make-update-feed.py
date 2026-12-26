#!/usr/bin/env python3
"""Writes the signed update feed for one packaged beta (DEC-0050).

It reads the version from the app inside the ZIP, refuses a ZIP that installed betas could not
update to, signs the ZIP and the feed with Sparkle's tool, and checks both signatures.

Usage, after Scripts/bootstrap-sparkle.sh and Scripts/build-local-test-zip.sh:
    Scripts/make-update-feed.py --zip Mississipeer-0.2.0-beta.3-mac.zip \\
        --url https://github.com/OWNER/Mississipeer/releases/download/TAG/FILE.zip \\
        --label "0.2.0 beta 3" --notes notes.txt --previous live-beta.xml --out beta.xml

The private key comes from the login Keychain unless --key-file is given. Omit --previous only
for the very first feed.
"""

import argparse
import os
import plistlib
import subprocess
import sys
import xml.etree.ElementTree as ET
import zipfile
from email.utils import formatdate

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(SCRIPTS)
SIGN_UPDATE = os.path.join(os.path.dirname(PROJECT), ".build", "sparkle", "output", "bin", "sign_update")
SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
KEYCHAIN_ACCOUNT = "mississipeer-beta"


def fail(message):
    raise SystemExit("error: " + message)


def app_info(path):
    with zipfile.ZipFile(path) as archive:
        names = [n for n in archive.namelist() if n.count("/") == 2 and n.endswith(".app/Contents/Info.plist")]
        if len(names) != 1:
            fail("the ZIP must hold exactly one app at its top level")
        return plistlib.loads(archive.read(names[0]))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--zip", required=True)
    parser.add_argument("--url", required=True, help="where the ZIP will be downloaded from")
    parser.add_argument("--label", required=True, help='version shown to people, e.g. "0.2.0 beta 3"')
    parser.add_argument("--notes", required=True, help="plain-text release notes")
    parser.add_argument("--previous", help="the feed that is live now")
    parser.add_argument("--out", required=True)
    parser.add_argument("--key-file", help="private key file, instead of the Keychain")
    parser.add_argument("--channel", default=os.path.join(PROJECT, "BetaUpdates.plist"))
    args = parser.parse_args()

    if os.path.basename(args.url) != os.path.basename(args.zip):
        fail("the URL does not end in the ZIP's file name")
    with open(args.channel, "rb") as handle:
        channel = plistlib.load(handle)
    info = app_info(args.zip)
    # An app from another channel would give the Mac a new device identity.
    if info.get("MississipeerLocalTestBuild") is not True:
        fail("this is not a Local Test package, so betas must not update to it")
    for key in ("SUFeedURL", "SUPublicEDKey"):
        if not channel.get(key) or info.get(key) != channel[key]:
            fail("the app's {} is not the beta channel's; it could not update again".format(key))
    build = info["CFBundleVersion"]
    if not build.isdigit():
        fail("CFBundleVersion must be a whole number")
    if args.previous:
        live = [int(e.text) for e in ET.parse(args.previous).iter("{%s}version" % SPARKLE)]
        if live and int(build) <= max(live):
            fail("build {} is not newer than the live build {}".format(build, max(live)))

    key = ["--ed-key-file", args.key_file] if args.key_file else ["--account", KEYCHAIN_ACCOUNT]

    def sign_tool(*arguments):
        result = subprocess.run([SIGN_UPDATE, *key, *arguments], capture_output=True, text=True)
        if result.returncode != 0:
            sys.stderr.write(result.stdout + result.stderr)
            fail("sign_update failed")
        return result.stdout.strip()

    signature = sign_tool("-p", args.zip)
    sign_tool("--verify", args.zip, signature)

    ET.register_namespace("sparkle", SPARKLE)
    rss = ET.Element("rss", {"version": "2.0"})
    root = ET.SubElement(rss, "channel")
    ET.SubElement(root, "title").text = "Mississipeer beta"
    item = ET.SubElement(root, "item")
    ET.SubElement(item, "title").text = args.label
    ET.SubElement(item, "pubDate").text = formatdate()
    ET.SubElement(item, "{%s}version" % SPARKLE).text = build
    ET.SubElement(item, "{%s}shortVersionString" % SPARKLE).text = args.label
    ET.SubElement(item, "{%s}minimumSystemVersion" % SPARKLE).text = info["LSMinimumSystemVersion"]
    with open(args.notes, encoding="utf-8") as handle:
        ET.SubElement(item, "description", {"{%s}format" % SPARKLE: "plain-text"}).text = handle.read().strip()
    ET.SubElement(item, "enclosure", {
        "url": args.url,
        "length": str(os.path.getsize(args.zip)),
        "type": "application/octet-stream",
        "{%s}edSignature" % SPARKLE: signature,
    })
    ET.indent(rss)
    ET.ElementTree(rss).write(args.out, encoding="utf-8", xml_declaration=True)
    sign_tool(args.out)
    sign_tool("--verify", args.out)
    print("Wrote {} for build {} ({})".format(args.out, build, args.label))


if __name__ == "__main__":
    main()
