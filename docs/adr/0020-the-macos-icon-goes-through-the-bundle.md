# 0020. The macOS launcher icon changes through the bundle, not through code

Status: Accepted (2026-12-19). Implemented:
`lib/modules/basic_icon_switcher/macos/basic_icon_switcher/Sources/basic_icon_switcher/IconSwitcherPlugin.swift`,
with the `basic_icon_switcher` dependency moved from pub.dev to a path
dependency in `pubspec.yaml`, and the three build configurations in
`macos/Runner.xcodeproj/project.pbxproj` carrying an empty
`ASSETCATALOG_COMPILER_APPICON_NAME` (decision 4 below).

## Context

The holiday icon feature hands macOS the festive PNG and sets it as
`applicationIconImage`. The Dock tile then wears a flat square: the tile of
a running app draws `applicationIconImage` as it stands, with none of the
system's treatment - no squircle, no edge light, no glass - that every other
tile has. And switching it live did not work at all: the file in the bundle
swapped, the tile stood untouched, across launches.

The probe app (`.sources/iconmacos/probe_window.swift`, built as
`ProbeWindow.app`, kept as a nit of its own) shows the mechanism that works.
Its bundle carries the icon as a file
(`Contents/Resources/AppIcon.icns`, named by `CFBundleIconFile`), and both
of its buttons do the same five things:

1. swap the bundle's icon file - `removeItem` + `copyItem`, then a fresh
   mtime, because `copyItem` preserves the old one and the icon cache may
   then read the file as unchanged;
2. `NSWorkspace.setIcon(nil, forFile:)`, lifting any custom icon;
3. `lsregister -f` on the bundle, resetting the icon caches both the Dock
   and `NSWorkspace.icon(forFile:)` read from;
4. `dockTile.display()` twice, immediately and on the next runloop pass,
   without waiting for the re-registration;
5. when the re-registration finishes, hand the system's own drawing of the
   file - `NSWorkspace.icon(forFile:)`, squircle and glass included - to the
   surface that shows it, send the `SLSIconAppearanceConfiguration.save`
   signal System Settings sends when Icon & Widget Style changes, and redraw
   the tile once more.

The system draws the icon in the probe, and both buttons switch the tile.
The code never draws or shapes anything: the artwork arrives as bytes from
the app's assets, and the file swap is what changes the icon.

## Decision

### 1. The plugin's macOS handler does the probe's steps, in one synchronous pass

`changeIcon` wraps the PNG bytes it is handed in an icns container and
writes them into the bundle's `AppIcon.icns`, sets the **bundle's** mtime
fresh - the icon cache is keyed by the bundle's mtime, proved by the
probe's alternating fingerprints: a swap with a fresh file mtime answered
with the old drawing, the touched bundle with the new one, on every single
swap - lifts any custom icon (only when one is there: lifting it is a
write of its own, and there is no point repeating it on empty ground),
re-registers the bundle with the in-proc `LSRegisterURL` (the same call
the `lsregister` subprocess makes, without the fork and the async tail),
sends the `SLSIconAppearanceConfiguration.save` signal - the one System
Settings sends when Icon & Widget Style changes, and the one the Dock uses
to drop its cached tile - BEFORE the redraw, so the Dock drops the cache
before redrawing from the stale one, and redraws the tile twice, now and
on the next runloop pass. When the live file already holds the bytes the
switch would write, nothing is written at all - the probe's `current`
guard, in bytes - so a relaunch with the saved choice costs no writes.

The tile is never handed a readback drawing: asked about the bundle,
`icon(forFile:)` answers with a 32 px drawing whose representations are
not bitmap reps at all, and the tile wears it blurry. Left unset, it wears
the bundle's icon file - the one just swapped in, at every size - drawn
with the system's own treatment, which is also how it wears across
relaunches. The probe shows its readback in a window's image view; the
app has no such surface, and the Dock tile, which is the surface that
matters, must not be handed the blurry one.

`resetIcon` puts the file an earlier swap set aside back, if there is one,
and runs the same steps - the probe's `toUnleashed`. With nothing set aside,
as in a build that has never swapped, the reset asks the asset catalog for
the shipped drawing - its own `AppIcon.icns`, which actool writes into the
bundle beside the car - and swaps it in, so the tile falls back to the
bundle: the shipped icon, drawn by the system. The first swap backs the
shipped icon up - the loose file if there is one, the asset catalog's own
drawing if there is not - so there is always a file to put back.

### 2. The plugin is vendored, not hosted

The fix lives in the plugin's Swift, and a hosted package cannot carry it.
`lib/modules/basic_icon_switcher` is the published 1.0.1 plus that Swift;
the dependency is a path dependency, and the directory sits beside the other
vendored packages under `lib/modules/`. The other five platforms run the
published code unchanged - the vendored copy differs from 1.0.1 in one file.

### 3. No artwork in code

No icns is generated, hardcoded or committed. The festive icon is the PNG
the app's assets carry (`assets/pic/app/`), handed to Swift as bytes; the
shipped icon is the asset catalog's. The code changes which file the bundle
reads, the way the probe does - it never modifies the icon itself.

### 4. The bundle declares no car app icon

The three configurations carry an empty
`ASSETCATALOG_COMPILER_APPICON_NAME`, so the compiled car holds no app
icon and the bundle wears the file `CFBundleIconFile` names - exactly the
probe's bundle, which carries no car either. With the name set, the Dock
tile read the car's icon over the loose file, and the tile wore the
catalog's drawing forever while the swap died behind the car: tapping the
festive icon wrote the file and moved nothing on screen, and tapping back
was a no-op the other way. The user saw the normal icon and never the
festive one, on a build whose Swift was already the probe's step for step.
The probe had no car, and its buttons worked; the app's bundle now matches
the probe where it matters.

## Alternatives considered

- **`applicationIconImage` from the PNG bytes** (the committed 1.0.1
  behaviour): a flat square, no system treatment, and the tile never
  follows a live switch. This was the bug.
- **A generated `AppIcon.icns` committed to the repository** (the first
  attempt at the fix): the artwork was hardcoded in code, the thing the
  user forbade, and it still did not move the tile on its own.
- **Patching the hosted plugin upstream and waiting for a release**: the
  fix would sit in a fork's shadow until 1.0.2 ships; the path dependency
  carries it now, and the vendored copy is one file of 1.0.1.
