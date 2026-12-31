#!/usr/bin/env python3
"""Signs the macOS download and has Apple check it, so that a Mac opens it.

    macos_sign.py sign <app or dmg>
    macos_sign.py notarize <dmg>

`build/macos.sh` calls it when MACOS_CERTIFICATE_P12_BASE64 is set. The setup is
in docs/releasing.md, "The macOS signature". Runs on macOS.
"""
import base64
import json
import os
import pathlib
import secrets
import subprocess
import sys
import tempfile
import time

ENTITLEMENTS = pathlib.Path(__file__).parents[2] / "macos/Runner/Release.entitlements"

# What codesign looks for in the certificate's name. No other kind of
# certificate is accepted for a download from outside the App Store.
IDENTITY = "Developer ID Application"

# How often a request to Apple is tried, and the seconds between two of them.
TRIES = 3
PAUSE = 30

# After this many seconds the DMG is published without Apple's answer.
PATIENCE = 15 * 60


def refuse(why):
    print(f"::error::The macOS download is not ready: {why}", file=sys.stderr)
    raise SystemExit(1)


def settings(*names):
    missing = [name for name in names if not os.environ.get(name)]
    if missing:
        refuse(f"{', '.join(missing)} not set. See docs/releasing.md, \"The macOS signature\".")
    return [os.environ[name] for name in names]


def attempt(*command, tries=1, **options):
    """Runs [command], again when it fails and there are [tries] left."""
    for left in reversed(range(tries)):
        done = subprocess.run(command, **options)
        if done.stdout:
            print(done.stdout, flush=True)
        if not done.returncode or not left:
            return done
        print(f"That failed ({done.returncode}). Trying again in {PAUSE} seconds.", flush=True)
        time.sleep(PAUSE)


def run(*command, **options):
    done = attempt(*command, **options)
    if done.returncode:
        name = " ".join(command[1:3] if command[0] == "xcrun" else command[:2])
        refuse(f"{name} failed ({done.returncode}). What it said is above.")
    return done.stdout


def sign(path, work):
    certificate, password = settings("MACOS_CERTIFICATE_P12_BASE64", "MACOS_CERTIFICATE_PASSWORD")
    p12 = work / "certificate.p12"
    p12.write_bytes(base64.b64decode(certificate))

    # A keychain of its own, so that this works on somebody's Mac too and leaves
    # nothing there. Deleting it also takes it out of the search list.
    keychain = work / "signing.keychain-db"
    lock = secrets.token_hex(16)
    listed = run("security", "list-keychains", "-d", "user", stdout=subprocess.PIPE, text=True)
    run("security", "create-keychain", "-p", lock, keychain)
    try:
        run("security", "set-keychain-settings", keychain)
        run("security", "unlock-keychain", "-p", lock, keychain)
        run("security", "import", p12, "-k", keychain, "-P", password, "-T", "/usr/bin/codesign")
        # Without this codesign asks for the password in a window.
        run(
            "security", "set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", lock, keychain,
            stdout=subprocess.DEVNULL,
        )
        run(
            "security", "list-keychains", "-d", "user", "-s", keychain,
            *(line.strip().strip('"') for line in listed.splitlines()),
        )

        def codesign(target, *options):
            # The timestamp comes from a server of Apple's.
            run(
                "codesign", "--force", "--timestamp", "--keychain", keychain,
                "--sign", IDENTITY, *options, target, tries=TRIES,
            )

        if path.suffix == ".app":
            # From the inside out: the app's signature covers the others.
            for nested in sorted((path / "Contents/Frameworks").glob("*")):
                codesign(nested, "--options", "runtime")
            codesign(path, "--options", "runtime", "--entitlements", ENTITLEMENTS)
        else:
            codesign(path)
    finally:
        run("security", "delete-keychain", keychain)
    run("codesign", "--verify", "--deep", "--strict", path)
    print(f"Signed {path.name}.")


def notarize(dmg, work):
    key_text, key_id, issuer = settings(
        "MACOS_NOTARY_KEY_P8", "MACOS_NOTARY_KEY_ID", "APP_STORE_CONNECT_ISSUER_ID"
    )
    key = work / "key.p8"
    key.write_text(key_text)

    login = ("--key", key, "--key-id", key_id, "--issuer", issuer)

    def ask(command, subject):
        return json.loads(
            run(
                "xcrun", "notarytool", command, subject, *login, "--output-format", "json",
                tries=TRIES, stdout=subprocess.PIPE, text=True,
            )
        )

    number = ask("submit", dmg)["id"]
    # Not `notarytool wait`: it ends the same way when the time is up and when
    # the connection breaks.
    deadline = time.monotonic() + PATIENCE
    while (status := ask("info", number)["status"]) == "In Progress":
        if time.monotonic() >= deadline:
            print(
                f"::warning::{dmg.name} is published without Apple's answer (submission "
                f"{number}). It opens once Apple has accepted it, with the internet "
                "the first time. If Apple refuses it, it never does."
            )
            return
        time.sleep(PAUSE)

    if status != "Accepted":
        attempt("xcrun", "notarytool", "log", number, *login)
        refuse(f"Apple's answer is {status}. The reasons are above.")

    if attempt("xcrun", "stapler", "staple", dmg, tries=TRIES).returncode:
        print(
            f"::warning::Apple accepted {dmg.name}, but the answer could not be put into "
            "it. It opens, with the internet the first time."
        )
    else:
        print(f"Apple checked {dmg.name}.")


def main():
    commands = {"sign": sign, "notarize": notarize}
    if len(sys.argv) != 3 or sys.argv[1] not in commands:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    with tempfile.TemporaryDirectory() as work:
        commands[sys.argv[1]](pathlib.Path(sys.argv[2]), pathlib.Path(work))


if __name__ == "__main__":
    main()
