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

ENTITLEMENTS = pathlib.Path(__file__).parents[2] / "macos/Runner/Release.entitlements"

# What codesign looks for in the certificate's name. No other kind of
# certificate is accepted for a download from outside the App Store.
IDENTITY = "Developer ID Application"

# Apple usually needs a few minutes, but the first builds of a new account are
# reported to take a day or more. The other platforms do not wait for that.
PATIENCE = "15m"


def refuse(why):
    print(f"::error::The macOS download is not ready: {why}", file=sys.stderr)
    raise SystemExit(1)


def settings(*names):
    missing = [name for name in names if not os.environ.get(name)]
    if missing:
        refuse(f"{', '.join(missing)} not set. See docs/releasing.md, \"The macOS signature\".")
    return [os.environ[name] for name in names]


def run(*command, **options):
    done = subprocess.run([str(part) for part in command], **options)
    if done.returncode:
        refuse(f"{command[0]} {command[1]} failed ({done.returncode}). What it said is above.")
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
        )  # fmt: skip
        run(
            "security", "list-keychains", "-d", "user", "-s", keychain,
            *(line.strip().strip('"') for line in listed.splitlines()),
        )  # fmt: skip

        def codesign(target, *options):
            run(
                "codesign", "--force", "--timestamp", "--keychain", keychain,
                "--sign", IDENTITY, *options, target,
            )  # fmt: skip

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
        "APP_STORE_CONNECT_KEY_P8", "APP_STORE_CONNECT_KEY_ID", "APP_STORE_CONNECT_ISSUER_ID"
    )
    key = work / "key.p8"
    key.write_text(key_text)

    def notarytool(command, *options):
        return (
            "xcrun", "notarytool", command, *options,
            "--key", key, "--key-id", key_id, "--issuer", issuer,
        )  # fmt: skip

    def ask(command, *options):
        answer = run(*notarytool(command, *options, "--output-format", "json"), stdout=subprocess.PIPE)
        return json.loads(answer)

    number = ask("submit", dmg)["id"]
    # Only waits: its exit code is not documented, so what came of it is asked.
    subprocess.run([str(part) for part in notarytool("wait", number, "--timeout", PATIENCE)])
    status = ask("info", number)["status"]
    if status in ("Invalid", "Rejected"):
        run(*notarytool("log", number))
        refuse(f"Apple's answer is {status}. The reasons are above.")

    attached = status == "Accepted" and not subprocess.run(["xcrun", "stapler", "staple", str(dmg)]).returncode
    if attached:
        print(f"Apple checked {dmg.name}.")
    else:
        print(
            f"::warning::{dmg.name} is published without Apple's answer inside ({status}, "
            f"submission {number}). A Mac asks Apple itself then, so the app opens "
            "once Apple has accepted it, and needs the internet the first time."
        )


def main():
    commands = {"sign": sign, "notarize": notarize}
    if len(sys.argv) != 3 or sys.argv[1] not in commands:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    with tempfile.TemporaryDirectory() as work:
        commands[sys.argv[1]](pathlib.Path(sys.argv[2]), pathlib.Path(work))


if __name__ == "__main__":
    main()
