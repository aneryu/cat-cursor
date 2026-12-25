import AppKit
import QuartzCore

private final class FXLayer: CALayer {
    var paint: ((CGContext) -> Void)?
    override func draw(in c: CGContext) { c.scaleBy(x: bounds.width / CGFloat(canvasW), y: bounds.height / CGFloat(canvasH)); paint?(c) }
}

/// Draws one live character. Used by the cursor overlay and by the big preview.
final class CatView: NSView {
    private let container = CALayer()
    private let metal = CAMetalLayer(), sticker = CALayer(), stickerShadow = CAShapeLayer(), fx = FXLayer()
    private var rigFrame = RigFrame()
    private var fxShown = false
    private var isPicMode = false
    private var currentScale: CGFloat = 1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        metal.device = Renderer.shared.device; metal.pixelFormat = .bgra8Unorm; metal.isOpaque = false; metal.framebufferOnly = true
        metal.maximumDrawableCount = 2; metal.allowsNextDrawableTimeout = true
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        stickerShadow.fillColor = NSColor(white: 0, alpha: 0.13).cgColor
        let noAnim: [String: CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "hidden": NSNull(), "path": NSNull()]
        container.actions = noAnim
        container.anchorPoint = CGPoint(x: CGFloat(originU.x / canvasW), y: CGFloat(originU.y / canvasH))
        layer!.addSublayer(container)
        for l in [metal, stickerShadow, sticker, fx] as [CALayer] { l.actions = noAnim; container.addSublayer(l) }
        sticker.isHidden = true; stickerShadow.isHidden = true; fx.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Scales the whole character around its feet on the GPU without resizing the window or reallocating Metal drawables.
    func setVisualScale(_ scale: CGFloat) {
        guard abs(scale - currentScale) > 0.001 else { return }
        currentScale = scale
        container.transform = abs(scale - 1) < 0.001 ? CATransform3DIdentity : CATransform3DMakeScale(scale, scale, 1)
    }

    private func arrange(isPic: Bool) {
        let k = window?.backingScaleFactor ?? 2
        let targetDrawable = isPic ? CGSize(width: 1, height: 1) : CGSize(width: round(bounds.width * k), height: round(bounds.height * k))
        guard metal.frame != bounds || metal.drawableSize != targetDrawable else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        container.bounds = bounds
        container.position = CGPoint(x: bounds.width * CGFloat(originU.x / canvasW), y: bounds.height * CGFloat(originU.y / canvasH))
        metal.frame = bounds; metal.contentsScale = k; metal.drawableSize = targetDrawable
        fx.frame = bounds; fx.contentsScale = k
        CATransaction.commit()
    }

    func render(_ a: Animator, _ s: Style, bones: Bool = false) {
        guard bounds.width > 4 else { return }
        let pic = s.animal == .picture
        arrange(isPic: pic)
        let needFX = Effects.active(a) || (bones && !pic)
        if pic != isPicMode {
            isPicMode = pic
            CATransaction.begin(); CATransaction.setDisableActions(true)
            metal.isHidden = pic; sticker.isHidden = !pic; stickerShadow.isHidden = !pic
            if !pic { sticker.contents = nil }
            CATransaction.commit()
        }
        buildRig(a.pose, style: s, heading: a.heading + a.spin, eyes: a.eyes, spinner: a.act == .loading ? frac(a.time * 1.1) : -1, time: a.time, needBones: bones && !pic, into: &rigFrame)
        if pic {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            drawSticker(a, s)
            CATransaction.commit()
        } else {
            Renderer.shared.draw(rigFrame, in: metal)
        }
        if needFX {
            if !fxShown { fx.isHidden = false }
            let frameCopy = rigFrame
            fx.paint = { Effects.draw($0, a, frameCopy, s, bones: bones && !pic) }
            fx.setNeedsDisplay()
            fx.displayIfNeeded()
        } else if fxShown {
            // Release the Retina FXLayer backing bitmap immediately when no effects are active
            fx.paint = nil
            fx.contents = nil
            fx.isHidden = true
        }
        fxShown = needFX
    }

    private func drawSticker(_ a: Animator, _ s: Style) {
        let u = bounds.width / CGFloat(canvasW), t = CGFloat(a.t), T = CGFloat(a.time), w = CGFloat(a.phase) * 2 * .pi
        let img = Sticker.image(s); if sticker.contents as AnyObject? !== img { sticker.contents = img }
        let left: CGFloat = cos(a.heading) <= 0 ? 1 : -1
        var x: CGFloat = 0, y: CGFloat = 0, rot: CGFloat = 0, sx: CGFloat = 1, sy: CGFloat = 1
        switch a.act {
        case .walk, .drag: y = abs(sin(w)) * 9; rot = sin(w) * 0.12; sy = 1 + sin(w * 2) * 0.05; sx = 2 - sy
        case .run: y = abs(sin(w)) * 16; rot = left * 0.2 + sin(w) * 0.08; sy = 1 + abs(sin(w)) * 0.1; sx = 2 - sy
        case .leftPaw, .rightPaw, .bothPaws: let k = t < 0.07 ? t / 0.07 : max(0, 1 - (t - 0.07) / 0.3); sy = 1 - 0.25 * k; sx = 1 + 0.2 * k; rot = left * 0.18 * k
        case .fall: rot = t < 0.8 ? t / 0.8 * 4 * .pi : .pi * 0.5 * left * min(1, max(0, (2.6 - t) * 3)); y = t < 0.8 ? 8 : 0
        case .purr: rot = sin(T * 12) * 0.12; x = sin(T * 40) * 0.8
        case .roll: rot = CGFloat(a.rollAngle) * left
        case .sleep: let k = min(1, t * 2); sy = 1 - 0.28 * k + sin(T * 1.6) * 0.03; sx = 1 + 0.14 * k
        case .meow: sy = 1 + sin(min(1, t) * .pi) * 0.14; sx = 2 - sy
        case .stretch, .wake: sx = 1 + sin(min(1, t) * .pi) * 0.22; sy = 2 - sx
        case .loading: rot = sin(T * 3) * 0.15
        default: sy = 1 + sin(T * 2.4) * 0.025; sx = 2 - sy
        }
        let D: CGFloat = 78 * u
        stickerShadow.path = CGPath(ellipseIn: CGRect(x: 122 * u - 28 * u * sx, y: 50 * u, width: 60 * u * sx, height: 16 * u), transform: nil)
        sticker.bounds = CGRect(x: 0, y: 0, width: D, height: D)
        let spin = a.act == .roll || a.act == .fall
        sticker.anchorPoint = CGPoint(x: 0.5, y: spin ? 0.5 : (s.imageFile == nil ? 0.2 : 0.08))
        sticker.position = CGPoint(x: (120 + x) * u, y: (58 + y) * u + (spin ? D * 0.42 : 0))
        sticker.transform = CATransform3DScale(CATransform3DMakeRotation(rot, 0, 0, 1), sx, sy, 1)
    }
}
