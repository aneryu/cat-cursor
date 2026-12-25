import AppKit
import CoreAudio
import QuartzCore

/// Hides the real arrow system-wide. A background app needs this window-server property for the hide to stick.
enum SystemPointer {
    private typealias Conn = @convention(c) () -> Int32
    private typealias SetProp = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private static var hidden = 0
    private static let ready: Bool = {
        let h = dlopen(nil, RTLD_NOW)
        guard let a = dlsym(h, "_CGSDefaultConnection") ?? dlsym(h, "CGSMainConnectionID"), let b = dlsym(h, "CGSSetConnectionProperty") else { return false }
        let c = unsafeBitCast(a, to: Conn.self)()
        return unsafeBitCast(b, to: SetProp.self)(c, c, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }()
    private static let isVisible: (@convention(c) () -> UInt32)? = dlsym(dlopen(nil, RTLD_NOW), "CGCursorIsVisible").map { unsafeBitCast($0, to: (@convention(c) () -> UInt32).self) }
    static var visible: Bool { (isVisible?() ?? 1) != 0 }

    static func hide() {
        guard ready else { return }
        if hidden == 0 { if CGDisplayHideCursor(CGMainDisplayID()) == .success { hidden = 1 } }
        else if visible {       // macOS brings the arrow back when apps activate: release our hide and take it again
            CGDisplayShowCursor(CGMainDisplayID()); CGDisplayHideCursor(CGMainDisplayID())
        }
    }
    static func show() { if hidden > 0 { CGDisplayShowCursor(CGMainDisplayID()); hidden = 0 } }
}

enum SystemVolume {
    static func defaultDevice() -> AudioDeviceID? {
        var dev = AudioDeviceID(0), n = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &dev) == noErr ? dev : nil
    }
    static func read(_ device: AudioDeviceID? = nil) -> Float? {
        guard let dev = device ?? defaultDevice() else { return nil }
        var v = Float32(0), n = UInt32(4)
        var a = AudioObjectPropertyAddress(mSelector: AudioObjectPropertySelector(0x766D7663) /* 'vmvc' main volume */, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &n, &v) == noErr else { return nil }
        var mute = UInt32(0); n = 4
        a.mSelector = kAudioDevicePropertyMute
        if AudioObjectGetPropertyData(dev, &a, 0, nil, &n, &mute) == noErr, mute == 1 { return 0 }
        return v
    }
}

/// Event-driven CoreAudio volume watcher: 0% CPU when volume keys aren't being pressed, instant response when they are.
final class VolumeWatcher {
    private var dev: AudioDeviceID = 0
    private var last: Float?
    private var devBlock: AudioObjectPropertyListenerBlock?
    private var volBlock: AudioObjectPropertyListenerBlock?
    private var onChange: ((Float) -> Void)?

    func start(_ handler: @escaping (Float) -> Void) {
        stop()
        onChange = handler
        last = SystemVolume.read()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let db: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.attachCurrentDevice() }
        devBlock = db
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, db)
        attachCurrentDevice()
    }

    private func attachCurrentDevice() {
        detachDevice()
        guard let d = SystemVolume.defaultDevice() else { return }
        dev = d
        let vb: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, let v = SystemVolume.read(self.dev) else { return }
            if let o = self.last, abs(o - v) > 0.004 { self.onChange?(v) }
            self.last = v
        }
        volBlock = vb
        for sel in [AudioObjectPropertySelector(0x766D7663), kAudioDevicePropertyMute] {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(d, &a, DispatchQueue.main, vb)
        }
    }

    private func detachDevice() {
        guard dev != 0, let vb = volBlock else { return }
        for sel in [AudioObjectPropertySelector(0x766D7663), kAudioDevicePropertyMute] {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(dev, &a, DispatchQueue.main, vb)
        }
        dev = 0; volBlock = nil
    }

    func stop() {
        detachDevice()
        if let db = devBlock {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, db)
            devBlock = nil
        }
        onChange = nil
    }
}

private struct CursorSig: Equatable {
    var w: CGFloat = 0, h: CGFloat = 0, hx: CGFloat = 0, hy: CGFloat = 0
    init() {}
    init(_ c: NSCursor) { w = c.image.size.width; h = c.image.size.height; hx = c.hotSpot.x; hy = c.hotSpot.y }
}

func overlayWindow(_ size: CGSize, level: Int) -> NSWindow {
    let w = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.ignoresMouseEvents = true; w.hidesOnDeactivate = false; w.isReleasedWhenClosed = false
    w.displaysWhenScreenProfileChanges = false
    w.level = NSWindow.Level(level); w.animationBehavior = .none
    w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    return w
}

final class Overlay: NSObject {
    let follower = Follower()
    private let cat = CatView(frame: .zero)
    private let win = overlayWindow(CGSize(width: 100, height: 100), level: 2001)
    private let dotWin = overlayWindow(CGSize(width: 64, height: 64), level: 2002)
    private let dot = CALayer(), glyph = CALayer()
    private let volumeWatcher = VolumeWatcher()
    private var link: CADisplayLink?, idleTimer: Timer?, idleInterval: TimeInterval = 0
    private var before: CFTimeInterval = 0, slow: Double = 0, tick = 0
    private var counts: (UInt32, UInt32, UInt32) = (0, 0, 0), keys: UInt32 = 0, typingHidden = false, fade: CGFloat = 1
    private var scroll: CGFloat = 0, monitors: [Any] = [], volumeEvent: Float?, busyUntil: CFTimeInterval = 0, menuOpen = false, observers: [NSObjectProtocol] = []
    private var arrowSig = CursorSig(), glyphSig = CursorSig()
    private let pollQueue = DispatchQueue(label: "local.catcursor.poll", qos: .utility)
    private var pollInFlight = false
    private var lastWinOrigin = CGPoint(x: -1e5, y: -1e5), lastWinSize = CGSize.zero
    private var lastDotOrigin = CGPoint(x: -1e5, y: -1e5)
    private var lastWinAlpha: CGFloat = -1, dotShown = false
    private var dotSpin: CGFloat = 0, lastPointer = CGPoint.zero, lastDotScale: CGFloat = 1
    private var dotSpriteKey = ""
    let yarn = Yarn()
    /// Self-test only: replaces the real mouse.
    var script: ((Double) -> MouseSample?)?
    private var scriptT = 0.0
    private(set) var running = false
    var model: Model!

    override init() {
        super.init()
        win.contentView = cat
        let v = NSView(); v.wantsLayer = true; dotWin.contentView = v
        let noAnim: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "hidden": NSNull()]
        dot.actions = noAnim; glyph.actions = noAnim
        dot.position = CGPoint(x: 32, y: 32)
        dot.shadowOpacity = 0.30; dot.shadowRadius = 1.6; dot.shadowOffset = CGSize(width: 0, height: -0.5)
        glyph.isHidden = true
        v.layer!.addSublayer(dot); v.layer!.addSublayer(glyph)
    }

    /// Pre-renders the tiny pointer sprite (mini yarn ball or dot) once per style/colour change.
    private func updateDotSprite() {
        let style = model.pointerStyle
        let accent = model.current.accent
        let key = "\(style.rawValue)|\(accent)"
        guard key != dotSpriteKey else { return }
        dotSpriteKey = key
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if style == .dot {
            dot.contents = nil
            dot.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
            dot.cornerRadius = 4.5
            dot.borderWidth = 1.5
            dot.borderColor = NSColor.white.cgColor
            dot.backgroundColor = NSColor(white: 0.25, alpha: 0.95).cgColor
            dot.transform = CATransform3DIdentity
        } else {
            dot.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
            dot.cornerRadius = 0; dot.borderWidth = 0; dot.backgroundColor = nil
            dot.contentsScale = 2
            dot.contents = Self.makeMiniYarn(hex: accent)
        }
        CATransaction.commit()
    }

    private static func makeMiniYarn(hex: String) -> CGImage? {
        let px = 40
        guard let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: 2, y: 2)
        let center = CGPoint(x: 10, y: 10), r: CGFloat = 5.4
        let base = NSColor(hex: hex).usingColorSpace(.sRGB) ?? NSColor(hex: "EAB73C")
        let dark = NSColor(srgbRed: base.redComponent * 0.60, green: base.greenComponent * 0.56, blue: base.blueComponent * 0.50, alpha: 1).cgColor
        let light = NSColor(srgbRed: min(1, base.redComponent * 1.18 + 0.14), green: min(1, base.greenComponent * 1.16 + 0.12), blue: min(1, base.blueComponent * 1.10 + 0.08), alpha: 0.85).cgColor

        // Cute tiny trailing yarn wisp sticking out slightly from the ball
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: center.x + r * 0.65, y: center.y - r * 0.55))
        tail.addCurve(
            to: CGPoint(x: center.x + r + 3.4, y: center.y - r * 0.85),
            control1: CGPoint(x: center.x + r + 1.1, y: center.y - r * 1.15),
            control2: CGPoint(x: center.x + r + 2.2, y: center.y - r * 0.20)
        )
        c.setLineCap(.round)
        c.addPath(tail); c.setStrokeColor(NSColor(hex: "FAFAF7").cgColor); c.setLineWidth(3.2); c.strokePath()

        // Crisp white sticker outline
        c.setFillColor(NSColor(hex: "FAFAF7").cgColor)
        c.fillEllipse(in: CGRect(x: center.x - r - 1.5, y: center.y - r - 1.5, width: (r + 1.5) * 2, height: (r + 1.5) * 2))

        // Coloured yarn wisp on top of white outline
        c.addPath(tail); c.setStrokeColor(base.cgColor); c.setLineWidth(1.35); c.strokePath()

        // Yarn ball base clipped to circle
        c.saveGState()
        c.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        c.clip()
        c.setFillColor(base.cgColor)
        c.fill(CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))

        // Top-left soft specular highlight
        c.setFillColor(light)
        c.fillEllipse(in: CGRect(x: center.x - r * 0.9, y: center.y - r * 0.1, width: r * 1.25, height: r * 1.15))

        // Coiled yarn thread arcs in 3 overlapping bundles
        c.translateBy(x: center.x, y: center.y)
        c.setStrokeColor(dark)
        c.setLineWidth(0.95)
        c.setLineCap(.round)
        for (ang, count) in [(0.45, 3), (-0.95, 3), (2.15, 2)] as [(CGFloat, Int)] {
            c.saveGState()
            c.rotate(by: ang)
            for i in 0..<count {
                let y = -1.6 + CGFloat(i) * 2.1
                c.move(to: CGPoint(x: -r, y: y - 1.5))
                c.addQuadCurve(to: CGPoint(x: r * 0.9, y: y - 0.8), control: CGPoint(x: 0, y: y + 3.0))
                c.strokePath()
            }
            c.restoreGState()
        }
        c.restoreGState()
        return c.makeImage()
    }

    func start() {
        guard !running else { return }
        running = true; before = 0
        lastWinSize = .zero; lastWinOrigin = CGPoint(x: -1e5, y: -1e5); lastDotOrigin = CGPoint(x: -1e5, y: -1e5)
        lastWinAlpha = -1; dotShown = false
        counts = readCounts(); keys = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        arrowSig = CursorSig(NSCursor.arrow); glyphSig = CursorSig()
        follower.jump(to: CGPoint(x: NSEvent.mouseLocation.x + 60, y: NSEvent.mouseLocation.y + 30))
        win.orderFrontRegardless()
        let onScroll: (NSEvent) -> Void = { [weak self] e in
            guard let self else { return }
            self.scroll += e.scrollingDeltaY == 0 ? e.scrollingDeltaX : e.scrollingDeltaY
            self.wakeUp()
        }
        let onWake: (NSEvent) -> Void = { [weak self] _ in
            self?.wakeUp()
        }
        let wakeMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: onScroll) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { onScroll($0); return $0 }) { monitors.append(l) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: wakeMask, handler: onWake) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: wakeMask, handler: { onWake($0); return $0 }) { monitors.append(l) }
        if script == nil {
            volumeWatcher.start { [weak self] v in
                self?.volumeEvent = v
                self?.wakeUp()
            }
        }
        let nc = NSWorkspace.shared.notificationCenter
        observers = [nc.addObserver(forName: NSWorkspace.willLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.busyUntil = CACurrentMediaTime() + 12; self?.wakeUp() },
                     nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.busyUntil = min(self?.busyUntil ?? 0, CACurrentMediaTime() + 0.8) },
                     nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                         guard let self, self.model.hidePointer, self.script == nil else { return }
                         SystemPointer.hide()
                     }]
        makeLink()
    }
    func stop() {
        guard running else { return }
        running = false; link?.invalidate(); link = nil
        idleTimer?.invalidate(); idleTimer = nil; idleInterval = 0
        volumeWatcher.stop()
        monitors.forEach(NSEvent.removeMonitor); monitors = []
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver); observers = []
        win.orderOut(nil); dotWin.orderOut(nil); dotShown = false; yarn.remove(); SystemPointer.show()
    }
    private func wakeUp() {
        guard running else { return }
        if model.hidePointer, script == nil { SystemPointer.hide() }
        if idleTimer != nil { idleTimer?.invalidate(); idleTimer = nil; idleInterval = 0 }
        if let l = link, l.isPaused { before = 0; l.isPaused = false }
    }
    private func enterIdleMode(interval: TimeInterval) {
        guard running, script == nil else { return }
        if let l = link, !l.isPaused { l.isPaused = true }
        if interval <= 0 {
            idleTimer?.invalidate(); idleTimer = nil; idleInterval = 0
            return
        }
        guard abs(idleInterval - interval) > 0.005 || idleTimer == nil else { return }
        idleTimer?.invalidate()
        idleInterval = interval
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.stepFrame(now: CACurrentMediaTime())
        }
        t.tolerance = interval * 0.25
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }
    private func makeLink() {
        link?.invalidate()
        link = win.displayLink(target: self, selector: #selector(frame(_:)))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link?.add(to: .main, forMode: .common)       // .common keeps the cat alive while menus are open
    }

    private func readCounts() -> (UInt32, UInt32, UInt32) {
        (
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown),
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown),
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
        )
    }

    private func sample() -> MouseSample {
        var m = MouseSample(); m.p = NSEvent.mouseLocation
        let b = NSEvent.pressedMouseButtons; m.left = b & 1 != 0; m.right = b & 2 != 0; m.other = b & 4 != 0
        let c = readCounts()
        m.leftClicks = Int(c.0 &- counts.0); m.rightClicks = Int(c.1 &- counts.1); m.otherClicks = Int(c.2 &- counts.2); counts = c
        m.scroll = scroll; scroll = 0; m.volume = volumeEvent; volumeEvent = nil
        m.busy = CACurrentMediaTime() < busyUntil; m.small = menuOpen
        return m
    }

    /// Runs only when active (zero background IPC while idle or sleeping).
    private func slowPoll() {
        // Replace all system cursor shapes when enabled; otherwise pass through text, hand, and resize glyphs.
        if model.replaceAllCursors {
            if !glyph.isHidden || dot.isHidden {
                glyphSig = CursorSig()
                CATransaction.begin(); CATransaction.setDisableActions(true)
                glyph.isHidden = true; glyph.contents = nil; dot.isHidden = false
                CATransaction.commit()
            }
        } else if model.showDot, follower.idle < 1.0, let c = NSCursor.currentSystem {
            let sig = CursorSig(c)
            if sig != glyphSig {
                glyphSig = sig
                CATransaction.begin(); CATransaction.setDisableActions(true)
                if sig == arrowSig { glyph.isHidden = true; glyph.contents = nil; dot.isHidden = false }
                else {
                    var r = CGRect(origin: .zero, size: c.image.size)
                    glyph.contents = c.image.cgImage(forProposedRect: &r, context: nil, hints: [.ctm: NSAffineTransform(transform: AffineTransform(scale: 2))])
                    glyph.frame = CGRect(x: 32 - c.hotSpot.x, y: 32 - (c.image.size.height - c.hotSpot.y), width: c.image.size.width, height: c.image.size.height)
                    glyph.isHidden = false; dot.isHidden = true
                }
                CATransaction.commit()
            }
        }
        // Skip expensive WindowServer window-list scan completely when idle and no menu is open.
        guard (follower.idle < 1.5 || menuOpen), !pollInFlight else { return }
        pollInFlight = true
        pollQueue.async { [weak self] in
            autoreleasepool {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                let isMenu = list.contains { ($0[kCGWindowLayer as String] as? Int) == 101 }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.pollInFlight = false
                    self.menuOpen = isMenu
                }
            }
        }
    }

    @objc private func frame(_ l: CADisplayLink) {
        stepFrame(now: l.timestamp)
    }

    private func stepFrame(now: CFTimeInterval) {
        autoreleasepool {
            let maxDt = idleTimer != nil ? 0.3 : 0.05
            let dt = before == 0 ? 1 / 60.0 : min(maxDt, max(0.001, now - before)); before = now
            tick += 1; slow += dt
            if slow > 0.4 { slow = 0; if script == nil { slowPoll() } }
            var m: MouseSample
            if let s = script { scriptT += dt; guard let x = s(scriptT) else { NSApp.terminate(nil); return }; m = x } else { m = sample() }

            if model.hidePointer, script == nil { if (tick & 7) == 0 { SystemPointer.hide() } } else { SystemPointer.show() }
            let k = CGFloat(model.size) / 100
            follower.size = k; follower.allowSleep = model.naps
            follower.dragMode = yarn.isGrabbed ? .normal : model.dragMode
            let wasP = follower.pos
            follower.step(dt, m)
            if script == nil, let c = follower.cue { model.sound(c) }

            // Step aside while typing, like the normal pointer does, and clear the view while dragging.
            if model.hideTyping {
                if follower.idle < 0.05 {
                    typingHidden = false
                } else if follower.idle > 0.3 && (idleTimer != nil || (tick & 3) == 0) {
                    let kc = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
                    if kc != keys { keys = kc; typingHidden = true; wakeUp() }
                }
            } else {
                typingHidden = false
            }
            fade += ((typingHidden ? 0 : 1) - fade) * CGFloat(1 - exp(-10 * dt))
            let dragAlpha: CGFloat
            if yarn.isGrabbed { dragAlpha = 1 }
            else {
                switch model.dragMode {
                case .fade: dragAlpha = 1 - 0.74 * follower.dragBlend
                case .hide: dragAlpha = 1 - follower.dragBlend
                case .normal: dragAlpha = 1
                }
            }
            let targetAlpha = fade * dragAlpha * CGFloat(model.opacity)
            if abs(targetAlpha - lastWinAlpha) > 0.003 {
                lastWinAlpha = targetAlpha
                win.alphaValue = targetAlpha
            }

            // Keep window & Metal drawable size constant; scale on the GPU via CatView.setVisualScale to avoid reallocations.
            let sz = CGSize(width: round(CGFloat(canvasW) * k), height: round(CGFloat(canvasH) * k))
            let o = CGPoint(x: round(follower.pos.x - CGFloat(originU.x) * k), y: round(follower.pos.y - CGFloat(originU.y) * k))
            if lastWinSize != sz {
                lastWinSize = sz; lastWinOrigin = o
                win.setFrame(CGRect(origin: o, size: sz), display: false)
            } else if lastWinOrigin != o {
                lastWinOrigin = o
                win.setFrameOrigin(o)
            }
            cat.setVisualScale(follower.shrink)
            if targetAlpha > 0.01 {
                cat.render(follower.anim, model.current)
            }

            let showDot = (model.showDot || (follower.dragging && model.dragMode == .hide)) && model.hidePointer && !typingHidden
            if showDot { updateDotSprite() }
            if showDot != dotShown {
                dotShown = showDot
                if showDot { dotWin.orderFrontRegardless() } else { dotWin.orderOut(nil) }
            }
            let dotOrigin = CGPoint(x: round(m.p.x - 32), y: round(m.p.y - 32))
            if showDot {
                if lastDotOrigin != dotOrigin {
                    lastDotOrigin = dotOrigin
                    dotWin.setFrameOrigin(dotOrigin)
                }
                if model.pointerStyle == .yarn && !dot.isHidden {
                    let dx = m.p.x - lastPointer.x, dy = m.p.y - lastPointer.y
                    let targetScale: CGFloat = m.left ? 0.84 : 1.0
                    let moved = abs(dx) > 0.1 || abs(dy) > 0.1 || abs(m.scroll) > 0.05
                    if moved { dotSpin -= (dx - dy * 0.45) * 0.085 + m.scroll * 0.09 }
                    let scaleChanged = abs(targetScale - lastDotScale) > 0.005
                    if scaleChanged { lastDotScale += (targetScale - lastDotScale) * CGFloat(1 - exp(-22 * dt)) }
                    if moved || scaleChanged {
                        var t = CATransform3DMakeRotation(dotSpin, 0, 0, 1)
                        if abs(lastDotScale - 1) > 0.005 { t = CATransform3DScale(t, lastDotScale, lastDotScale, 1) }
                        dot.transform = t
                    }
                }
            }
            lastPointer = m.p
            yarn.step(dt, pointer: m.p, held: m.left, catDrag: false)

            guard script == nil else { return }

            // True 0% CPU sleep while hidden during typing: pause both CADisplayLink and idle timer until mouse/scroll/volume.
            if typingHidden && targetAlpha <= 0.005 && !yarn.moving {
                enterIdleMode(interval: 0)
                return
            }

            // Hand off from 60Hz CADisplayLink to coalesced low-power Timer when stationary (10Hz idle/sit, 4Hz deep sleep).
            let fading = abs(fade - (typingHidden ? 0 : 1)) > 0.01
            let moving = hypot(follower.pos.x - wasP.x, follower.pos.y - wasP.y) > 0.08
            let active = follower.idle < 0.7 || moving || fading || yarn.moving || follower.dragging || follower.anim.act.duration != nil || m.busy
            if active {
                if idleTimer != nil { wakeUp() }
            } else if follower.anim.act == .sleep && follower.idle > 45 {
                enterIdleMode(interval: 0.25)   // 4 Hz deep sleep
            } else {
                enterIdleMode(interval: 0.10)   // 10 Hz calm idle / sit
            }
        }
    }

    var windowNumber: Int { win.windowNumber }
}

/// A ball of yarn that lives on the screen. Drag it, throw it, or let the cat bump into it.
final class Yarn: NSObject {
    private var win: NSWindow?, view: YarnView?
    private var c = CGPoint.zero, v = CGVector.zero, spin: CGFloat = 0, grabbed = false, lastP = CGPoint.zero
    private let r: CGFloat = 17
    var moving: Bool { win != nil && (grabbed || hypot(v.dx, v.dy) > 3) }
    var present: Bool { win != nil }
    var isGrabbed: Bool { win != nil && grabbed }

    func toss(from p: CGPoint) {
        if win == nil {
            let w = overlayWindow(CGSize(width: 64, height: 64), level: 2000); w.ignoresMouseEvents = false
            let y = YarnView(frame: CGRect(x: 0, y: 0, width: 64, height: 64)); y.owner = self
            w.contentView = y; win = w; view = y
        }
        c = CGPoint(x: p.x, y: p.y); v = CGVector(dx: .random(in: 380...620) * (Bool.random() ? 1 : -1), dy: .random(in: -300...300))
        win?.orderFrontRegardless(); place()
    }
    func remove() { win?.orderOut(nil); win = nil; view = nil }
    func grab() { grabbed = true; v = .zero }
    private func place() { win?.setFrameOrigin(CGPoint(x: c.x - 32, y: c.y - 32)) }

    func step(_ dt: Double, pointer p: CGPoint, held: Bool, catDrag: Bool) {
        guard win != nil else { return }
        let d = CGFloat(dt), pv = CGVector(dx: (p.x - lastP.x) / d, dy: (p.y - lastP.y) / d); lastP = p
        if grabbed {
            if held {
                v.dx += (pv.dx - v.dx) * 0.35; v.dy += (pv.dy - v.dy) * 0.35
                spin -= (p.x - c.x) / r; c = p
            } else { grabbed = false; let s = hypot(v.dx, v.dy); if s > 1600 { v.dx *= 1600 / s; v.dy *= 1600 / s } }
        } else {
            let ox = c.x - p.x, oy = c.y - p.y, dd = hypot(ox, oy), sp = hypot(pv.dx, pv.dy)
            if !held, dd < r + 4, sp > 420 { let n = max(dd, 1), push = min(700, sp * 0.45); v = CGVector(dx: ox / n * push * 0.4 + pv.dx / sp * push, dy: oy / n * push * 0.4 + pv.dy / sp * push) }
            c.x += v.dx * d; c.y += v.dy * d; spin -= v.dx * d / r
            let f = CGFloat(exp(-1.5 * dt)); v.dx *= f; v.dy *= f
            if hypot(v.dx, v.dy) < 3 { v = .zero }
            let scr = (NSScreen.screens.first { $0.frame.contains(c) } ?? NSScreen.screens.min { a, b in hypot(a.frame.midX - c.x, a.frame.midY - c.y) < hypot(b.frame.midX - c.x, b.frame.midY - c.y) })?.visibleFrame ?? .zero
            let b = scr.insetBy(dx: r, dy: r)
            if c.x < b.minX { c.x = b.minX; v.dx = abs(v.dx) * 0.7 }; if c.x > b.maxX { c.x = b.maxX; v.dx = -abs(v.dx) * 0.7 }
            if c.y < b.minY { c.y = b.minY; v.dy = abs(v.dy) * 0.7 }; if c.y > b.maxY { c.y = b.maxY; v.dy = -abs(v.dy) * 0.7 }
        }
        if moving { place(); view?.spin = spin; view?.needsDisplay = true }
    }
}

final class YarnView: NSView {
    weak var owner: Yarn?
    var spin: CGFloat = 0
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { hypot(p.x - 32, p.y - 32) < 20 ? self : nil }
    override func mouseDown(with e: NSEvent) { owner?.grab() }
    override func rightMouseDown(with e: NSEvent) { owner?.remove() }
    override func draw(_ d: NSRect) {
        let c = NSGraphicsContext.current!.cgContext, r: CGFloat = 16, gold = NSColor(hex: "E5B437").cgColor, dark = NSColor(hex: "B98A1E").cgColor
        c.setFillColor(NSColor(white: 0, alpha: 0.14).cgColor); c.fillEllipse(in: CGRect(x: 20, y: 11, width: 34, height: 11))
        let tail = CGMutablePath(); tail.move(to: CGPoint(x: 38, y: 18)); tail.addCurve(to: CGPoint(x: 61, y: 15), control1: CGPoint(x: 48, y: 8), control2: CGPoint(x: 52, y: 22))
        c.setLineCap(.round)
        c.addPath(tail); c.setStrokeColor(.white); c.setLineWidth(4.6); c.strokePath()
        c.setFillColor(.white); c.fillEllipse(in: CGRect(x: 32 - r - 1.8, y: 32 - r - 1.8, width: 2 * r + 3.6, height: 2 * r + 3.6))
        c.addPath(tail); c.setStrokeColor(gold); c.setLineWidth(2); c.strokePath()
        c.translateBy(x: 32, y: 32); c.rotate(by: spin)
        c.addEllipse(in: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)); c.clip(); c.setFillColor(gold); c.fill(CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
        c.setStrokeColor(dark); c.setLineWidth(1.1)
        for (g, n) in [(0.5, 5), (-1.0, 4), (2.2, 4)] as [(CGFloat, Int)] {
            c.saveGState(); c.rotate(by: g)
            for i in 0..<n { let y = 3 + CGFloat(i) * 3.2; c.move(to: CGPoint(x: -r, y: y - 5)); c.addQuadCurve(to: CGPoint(x: r * 0.7, y: y - 3), control: CGPoint(x: 0, y: y + 7)); c.strokePath() }
            c.restoreGState()
        }
    }
}
