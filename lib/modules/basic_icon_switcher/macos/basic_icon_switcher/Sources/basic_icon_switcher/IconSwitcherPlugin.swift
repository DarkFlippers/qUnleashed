import FlutterMacOS
import AppKit

public class IconSwitcherPlugin: NSObject, FlutterPlugin {

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "basic_icon_switcher", binaryMessenger: registrar.messenger)
        let instance = IconSwitcherPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "changeIcon":
            handleChangeIcon(call, result: result)
        case "resetIcon":
            handleResetIcon(result: result)
        case "getCurrentIcon":
            result(nil)
        case "isSupported":
            result(true)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func handleChangeIcon(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any] else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "Arguments are not a dictionary.", details: nil))
            return
        }

        guard let iconData = args["iconData"] as? FlutterStandardTypedData else {
            result(FlutterError(code: "INVALID_ARGUMENTS", message: "iconData (Uint8List) is required on macOS.", details: nil))
            return
        }

        // The probe's `apply`, step for step: the icon changes by swapping
        // the bundle's icon file, never by drawing. The bytes are the festive
        // PNG the app's assets carry; written as the bundle's icon file, the
        // system's own drawing of it - squircle, edge light and glass
        // included - is what the bundle wears, on screen and across
        // relaunches, exactly the way the probe's bundle does. The tile is
        // never handed a drawing of its own: that would replace the system's
        // treatment with the raw pixels. All it is asked to do is redraw -
        // [apply] asks it twice, now and on the next runloop pass.
        guard let icns = icnsContainer(from: iconData.data), !liveIconHolds(icns) else {
            result(true)
            return
        }
        backupShippedIconIfNeeded()
        swapIcon(to: icns)
        apply()
        result(true)
    }

    private func handleResetIcon(result: @escaping FlutterResult) {
        // Back to the shipped icon. An earlier swap set the bundle's shipped
        // icon aside, and that set-aside is what reset puts back while it
        // exists - it is the icon this very bundle shipped, the file the swap
        // replaced, and the loose file outranks the asset catalog everywhere
        // it is read from, so a reset that asked the catalog first would read
        // the swapped icon back and find the tile already wearing it. Only a
        // bundle that never swapped has no set-aside, and there the catalog
        // answers: asked for by name its representations are not bitmap reps
        // at all, the same shape `icon(forFile:)` answers with, so its
        // drawing is drawn into a 512 px bitmap instead. The loose file is
        // the Dock's source - CFBundleIconFile names it - and a fresh build's
        // copy of it is actool's drawing of the catalog, the same shipped
        // icon, so the two answers agree until a swap makes them differ.
        // Either way the same steps follow: the probe's apply.
        let target = FileManager.default.contents(atPath: originalIconPath)
            ?? shippedIconPng().flatMap(icnsContainer(from:))
        guard let target, !liveIconHolds(target) else {
            result(true)
            return
        }
        swapIcon(to: target)
        apply()
        result(true)
    }

    /// The shipped icon, the asset catalog's drawing of it, as PNG bytes.
    /// Asked for by name the catalog's representations are not bitmap reps
    /// at all - the same shape `icon(forFile:)` answers with - so the drawing
    /// is drawn into a 512 px bitmap instead of filtered out of them. This
    /// is the only redraw the file makes, and only for the two moments that
    /// need bytes the system has not handed over yet: the first swap's
    /// set-aside, and a reset on a bundle that never swapped.
    private func shippedIconPng() -> Data? {
        guard let image = NSImage(named: "AppIcon") else { return nil }
        return drawPNG(image, 512)
    }

    private var bundlePath: String { Bundle.main.bundlePath }

    private var liveIconPath: String {
        bundlePath + "/Contents/Resources/AppIcon.icns"
    }

    private var originalIconPath: String {
        bundlePath + "/Contents/Resources/AppIcon.original.icns"
    }

    /// The first swap is the one that has something to put back: keep a copy
    /// of the bundle's shipped icon, so reset has a file to restore. The
    /// shipped drawing is the asset catalog's, and asked for by name its
    /// representations are not bitmap reps at all - the same shape
    /// `icon(forFile:)` answers with - so it is drawn into a 512 px bitmap
    /// instead of filtered out of them. The loose-file copy is the second
    /// choice, for a build whose catalog cannot be read; a first swap whose
    /// live file is an earlier session's swapped icon then sets the swapped
    /// icon aside, which is why it comes second and not first.
    private func backupShippedIconIfNeeded() {
        guard !FileManager.default.fileExists(atPath: originalIconPath) else { return }
        if let image = NSImage(named: "AppIcon"),
           let png = drawPNG(image, 512),
           let icns = icnsContainer(from: png) {
            try? icns.write(to: URL(fileURLWithPath: originalIconPath))
            return
        }
        if FileManager.default.fileExists(atPath: liveIconPath) {
            try? FileManager.default.copyItem(
                at: URL(fileURLWithPath: liveIconPath),
                to: URL(fileURLWithPath: originalIconPath))
        }
    }

    /// Draws [image] at [px] pixels square into a bitmap rep and returns the
    /// PNG bytes. Any NSImage can be drawn - filtering representations
    /// instead gets nothing from the named catalog image, whose reps are
    /// not bitmap reps.
    private func drawPNG(_ image: NSImage, _ px: Int) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// The probe's step 1: the file swap. The bytes go into the file the
    /// bundle's icon is read from - wrapped in an icns container first,
    /// because that is what the file is: `CFBundleIconFile` names an
    /// `.icns`, and raw PNG bytes under that name parse as nothing, leaving
    /// the tile with the empty "unknown file" drawing. The fresh mtime goes
    /// on the BUNDLE, not on the icon file: the icon cache is keyed by the
    /// bundle's mtime - a swap with a fresh file mtime answered with the old
    /// drawing, the touched bundle with the new one, on every single swap
    /// (the probe proved it with alternating fingerprints). This is the
    /// probe's `setAttributes`, on `bundlePath`.
    private func swapIcon(to icns: Data) {
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: liveIconPath))
        try? icns.write(to: URL(fileURLWithPath: liveIconPath))
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: bundlePath)
    }

    /// Wraps [png] in an icns container, the probe's structure exactly: the
    /// `'icns'` magic with the total size, a `'TOC'` block - one directory
    /// entry, the `'ic09'` OSType and the block's length, the 8-byte header
    /// included - then the `'ic09'` block itself: the PNG's bytes, untouched.
    /// The image is not redrawn at other sizes and not re-encoded: the bytes
    /// the app's assets carry go into the container as they are, and the
    /// system scales them for whatever tile size it draws. Every `.icns` the
    /// probe wore was built this way - `TOC` plus one `ic09`, and nothing
    /// else - and those tiles were the ones that worked.
    private func icnsContainer(from png: Data) -> Data? {
        guard png.count > 24 else { return nil }
        let blockLen = png.count + 8
        var toc = Data("TOC ".utf8)
        var tocLen = UInt32(16).bigEndian
        withUnsafeBytes(of: &tocLen) { toc.append(contentsOf: $0) }
        toc.append(Data("ic09".utf8))
        var entryLen = UInt32(blockLen).bigEndian
        withUnsafeBytes(of: &entryLen) { toc.append(contentsOf: $0) }
        var block = Data("ic09".utf8)
        withUnsafeBytes(of: &entryLen) { block.append(contentsOf: $0) }
        block.append(png)
        var magic = Data("icns".utf8)
        var total = UInt32(8 + toc.count + block.count).bigEndian
        withUnsafeBytes(of: &total) { magic.append(contentsOf: $0) }
        return magic + toc + block
    }

    /// The probe's `current` guard, in bytes: does the live file already
    /// hold [target]? If it does, the switch writes nothing at all - not the
    /// icon, not the mtime, not LaunchServices - because the bundle already
    /// wears the target and the system already draws it. This is what makes
    /// a relaunch with the saved choice cost no writes, and a second press
    /// of the same button cost nothing.
    private func liveIconHolds(_ target: Data) -> Bool {
        guard let live = FileManager.default.contents(atPath: liveIconPath) else { return false }
        return live == target
    }

    /// The probe's steps 2-6 as one synchronous pass: lift any custom icon
    /// (only when one is there - lifting it is a write of its own and there
    /// is no point repeating it on empty ground); re-register the bundle in
    /// LaunchServices, which resets the icon caches both the Dock and
    /// `NSWorkspace.icon(forFile:)` read from - the in-proc call is enough,
    /// status 0 and a fresh readback on every swap, and the `lsregister`
    /// subprocess is the same call with a fork and an async tail; send the
    /// `save` signal - the one System Settings sends when Icon & Widget
    /// Style changes, and the one the Dock uses to drop its cached tile -
    /// BEFORE the redraw, so the Dock drops the cache before redrawing from
    /// the stale one; and redraw the tile twice, now and on the next
    /// runloop pass. The tile is never handed the readback drawing: asked
    /// about the bundle, `icon(forFile:)` answers with a 32 px drawing whose
    /// representations are not bitmap reps at all, and the tile wears it
    /// blurry. Left unset, the tile wears the bundle's icon file - the one
    /// just swapped in, at every size - drawn with the system's own
    /// treatment, which is also how it wears across relaunches.
    private func apply() {
        if FileManager.default.fileExists(atPath: bundlePath + "/Icon\r") {
            NSWorkspace.shared.setIcon(nil, forFile: bundlePath)
        }
        LSRegisterURL(URL(fileURLWithPath: bundlePath) as CFURL, true)
        if let cls = NSClassFromString("SLSIconAppearanceConfiguration"),
           let config = (cls as AnyObject).perform(
               NSSelectorFromString("fetchCurrentIconAppearanceConfiguration"))?
               .takeUnretainedValue() {
            _ = config.perform(NSSelectorFromString("save"))
        }
        NSApplication.shared.dockTile.display()
        DispatchQueue.main.async { NSApplication.shared.dockTile.display() }
    }
}
