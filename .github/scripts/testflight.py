#!/usr/bin/env python3
"""Sends the iOS app that a run built to TestFlight.

    testflight.py <ipa> <version> <build number>

The IPA is the unsigned one the GitHub release carries. Nothing is built again,
so the build on TestFlight has the same number, and its crashes find the debug
symbols that Sentry already has.

Xcode signs it with a certificate Apple keeps, so neither a certificate nor a
profile is stored here - only a key for App Store Connect. The setup is in
docs/releasing.md, "TestFlight". The decision is ADR 0021. Runs on macOS.
"""
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile

ENTITLEMENTS = pathlib.Path(__file__).parents[2] / "ios/Runner/Runner.entitlements"

SETTINGS = (
    "APPLE_TEAM_ID",
    "APP_STORE_CONNECT_KEY_ID",
    "APP_STORE_CONNECT_ISSUER_ID",
    "APP_STORE_CONNECT_KEY_P8",
)


def refuse(why):
    print(f"::error::Not uploaded to TestFlight: {why}", file=sys.stderr)
    raise SystemExit(1)


def run(*command, **options):
    done = subprocess.run([str(part) for part in command], **options)
    if done.returncode:
        refuse(f"{command[0]} failed ({done.returncode}). What it said is above.")
    return done.stdout


def unpack(ipa, into):
    """The one app inside [ipa], unpacked."""
    run("unzip", "-q", ipa, "-d", into)
    apps = list((into / "Payload").glob("*.app"))
    if len(apps) != 1:
        refuse(f"{ipa} has {len(apps)} apps in it, not one.")
    return apps[0]


def check_numbers(app, version, number):
    """Refuses an app that is not the build this run published."""
    info = plistlib.loads((app / "Info.plist").read_bytes())
    found = (info["CFBundleShortVersionString"], info["CFBundleVersion"])
    if found != (version, number):
        refuse(
            f"the app is {found[0]} ({found[1]}), and this run built {version} ({number}). "
            "If only some jobs of a release were re-run, choose Re-run all jobs."
        )
    return info


def archive_of(app, info, into):
    """Wraps [app] in the archive that Xcode takes a finished build from.

    The app is signed first, with no identity, because Xcode reads what an app
    may do from its signature: from an unsigned one it makes a build that can
    receive no notification, and says nothing.
    """
    archive = into / "Runner.xcarchive"
    products = archive / "Products/Applications"
    products.mkdir(parents=True)
    app = app.rename(products / app.name)

    for nested in sorted((app / "Frameworks").glob("*")):
        run("codesign", "--force", "--sign", "-", nested)
    run("codesign", "--force", "--sign", "-", "--entitlements", ENTITLEMENTS, app)

    properties = {
        key: info[key]
        for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion")
    }
    properties["ApplicationPath"] = f"Applications/{app.name}"
    (archive / "Info.plist").write_bytes(
        plistlib.dumps({"ArchiveVersion": 2, "ApplicationProperties": properties})
    )
    return archive


def export(archive, destination, into, key):
    """Signs [archive] for the App Store, and uploads it or writes an IPA."""
    options = into / f"{destination}.plist"
    options.write_bytes(
        plistlib.dumps(
            {
                "method": "app-store-connect",
                "destination": destination,
                "teamID": os.environ["APPLE_TEAM_ID"],
                "signingStyle": "automatic",
                # Xcode raises the number by default when Apple has seen it, and
                # then the same build is called one thing here and another there.
                "manageAppVersionAndBuildNumber": False,
                # They went to Sentry when the app was built.
                "uploadSymbols": False,
            }
        )
    )
    exported = into / destination
    run(
        "xcodebuild", "-exportArchive",
        "-archivePath", archive,
        "-exportOptionsPlist", options,
        "-exportPath", exported,
        "-allowProvisioningUpdates",
        "-authenticationKeyPath", key,
        "-authenticationKeyID", os.environ["APP_STORE_CONNECT_KEY_ID"],
        "-authenticationKeyIssuerID", os.environ["APP_STORE_CONNECT_ISSUER_ID"],
    )  # fmt: skip
    return exported


def check_signed(app, version, number):
    """Refuses a signed app that lost its notifications or its number."""
    check_numbers(app, version, number)
    signature = run(
        "codesign", "--display", "--entitlements", "-", "--xml", app, stdout=subprocess.PIPE
    )
    push = plistlib.loads(signature).get("aps-environment") if signature else None
    if push != "production":
        refuse(
            f"the signed app has aps-environment {push}, not production, so it could "
            "receive no notification. Check that Push Notifications is on for the App "
            "ID on developer.apple.com."
        )


def main():
    if len(sys.argv) != 4:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    ipa, version, number = sys.argv[1:]
    missing = [name for name in SETTINGS if not os.environ.get(name)]
    if missing:
        refuse(f"{', '.join(missing)} not set. The setup is in docs/releasing.md, \"TestFlight\".")

    with tempfile.TemporaryDirectory() as folder:
        work = pathlib.Path(folder)
        key = work / "key.p8"
        key.write_text(os.environ["APP_STORE_CONNECT_KEY_P8"])

        app = unpack(ipa, work / "built")
        archive = archive_of(app, check_numbers(app, version, number), work)

        # Looked at before it is sent: a number that has been uploaded once
        # cannot be used again.
        signed = export(archive, "export", work, key)
        ipas = list(signed.glob("*.ipa"))
        if len(ipas) != 1:
            refuse(f"Xcode wrote {len(ipas)} signed apps, not one.")
        check_signed(unpack(ipas[0], work / "signed"), version, number)

        export(archive, "upload", work, key)
    print(f"Sent {version} ({number}) to App Store Connect.")


if __name__ == "__main__":
    main()
