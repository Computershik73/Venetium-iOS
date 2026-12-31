#!/usr/bin/env python3
# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
"""Signs a package for the copies of Venetium that update themselves.

    sign-update.py PACKAGE.deb [--key FILE]

writes PACKAGE.deb.sig, which goes to the release on GitHub beside the package
(engine/venetium_ios/installer/update_note.h says what is in it). The key is
~/.venetium/update-key.pem, Ed25519's private one, or --key's (made with "openssl
genpkey -algorithm ed25519"): it is never in the repository. What was signed is
checked at once with the public key that the engine is built with. Needs OpenSSL 3.
"""

import argparse
import hashlib
import io
import os
import re
import subprocess
import sys
import tarfile
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PUBLIC = os.path.join(ROOT, "engine", "venetium_ios", "installer",
                      "update_key.h")
# (The second: iOS 11 and later, 64 bits.)
PACKAGES = ("ru.computershik.venetium", "ru.computershik.venetium.ios11")


def control_of(deb):
    """The package's control file, as a dictionary."""
    if deb[:8] != b"!<arch>\n":
        sys.exit("not a package")
    at = 8
    while at + 60 <= len(deb):
        name = deb[at:at + 16].decode().strip().rstrip("/")
        size = int(deb[at + 48:at + 58])
        body = deb[at + 60:at + 60 + size]
        if name.startswith("control.tar"):
            with tarfile.open(fileobj=io.BytesIO(body)) as tar:
                for member in tar:
                    if member.name.lstrip("./") == "control":
                        text = tar.extractfile(member).read().decode("utf-8")
                        return dict(re.findall(r"^([\w-]+): *(.*)$", text,
                                               re.M))
        at += 60 + size + size % 2
    sys.exit("no control file in the package")


def openssl(*arguments):
    return subprocess.run(["openssl", *arguments], check=True,
                          stdout=subprocess.PIPE).stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("package")
    parser.add_argument("--key", default=os.path.join(
        os.path.expanduser("~"), ".venetium", "update-key.pem"))
    options = parser.parse_args()

    with open(options.package, "rb") as file:
        deb = file.read()
    control = control_of(deb)
    version = control.get("Version", "")
    if control.get("Package") not in PACKAGES or not re.fullmatch(
            r"[0-9.]{1,63}", version):
        sys.exit("not a package of Venetium's: %s %s" %
                 (control.get("Package"), version))
    note = ("venetium-update 1\nversion %s\nsize %d\nsha256 %s\n" %
            (version, len(deb), hashlib.sha256(deb).hexdigest())).encode()

    with open(PUBLIC, encoding="utf-8") as file:
        text = file.read()
    public = bytes(int(digits, 16) for digits in
                   re.findall(r"0x([0-9a-f]{2})\b", text))
    with tempfile.TemporaryDirectory() as folder:
        message = os.path.join(folder, "note")
        signature = os.path.join(folder, "signature")
        key = os.path.join(folder, "public.der")
        with open(message, "wb") as file:
            file.write(note)
        openssl("pkeyutl", "-sign", "-rawin", "-inkey", options.key, "-in",
                message, "-out", signature)
        # (Ed25519's public keys all begin so in DER.)
        with open(key, "wb") as file:
            file.write(bytes.fromhex("302a300506032b6570032100") + public)
        try:
            openssl("pkeyutl", "-verify", "-rawin", "-pubin", "-keyform",
                    "DER", "-inkey", key, "-in", message, "-sigfile",
                    signature)
        except subprocess.CalledProcessError:
            sys.exit("the key is not the one the engine is built with "
                     "(update_key.h)")
        with open(signature, "rb") as file:
            signed = file.read()
    out = options.package + ".sig"
    with open(out, "wb") as file:
        file.write(note + b"signature " + signed.hex().encode() + b"\n")
    print("%s: version %s, %d bytes" % (out, version, len(deb)))


if __name__ == "__main__":
    main()
