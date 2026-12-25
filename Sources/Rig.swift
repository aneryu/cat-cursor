import Foundation
import simd

/// Canvas: 240 x 220 units, ground point of the cat at (120, 58), y up.
let canvasW: Float = 240, canvasH: Float = 220
let originU = V2(120, 58)
private let camS: Float = 0.42, camC: Float = 0.9075     // camera looks down about 25 degrees

struct Prim {               // one rounded bone with precomputed 2D cone & AABB constants (160 bytes)
    var a: SIMD4<Float>     // x, y, depth, radius
    var b: SIMD4<Float>
    var up: SIMD4<Float>    // "back of the cat" direction in view space, w = blend softness
    var info: SIMD4<Float>  // part, t0, t1, which ear (1 or -1)
    var bCone: SIMD4<Float> // body cone unit dir (dx, dy), sin, cos
    var bBox: SIMD4<Float>  // body AABB (minX, minY, maxX, maxY)
    var sh: SIMD4<Float>    // shadow end points in squashed ground space (sax, say*2.1, sbx, sby*2.1)
    var sCone: SIMD4<Float> // shadow cone unit dir (sdx, sdy), sin, cos
    var sBox: SIMD4<Float>  // shadow AABB in canvas units (minX, minY, maxX, maxY)
    var lens: SIMD4<Float>  // bodyLen (<0 if degen), bodyCL, shLen (<0 if degen), shCL
}
struct Uniforms {
    var view = SIMD4<Float>()       // px per unit, height px, prim count, time
    var headC = SIMD4<Float>(), headF = SIMD4<Float>(), headL = SIMD4<Float>(), headU = SIMD4<Float>()
    var fur = SIMD4<Float>(), fur2 = SIMD4<Float>(), eye = SIMD4<Float>(), pupil = SIMD4<Float>(), outline = SIMD4<Float>()
    var line = SIMD4<Float>(), inner = SIMD4<Float>(), acc = SIMD4<Float>()
    var p1 = SIMD4<Float>()         // pattern, outline width, eye mode, eye open
    var p2 = SIMD4<Float>()         // mouth, spinner (-1 = none), nose, eye size
    var p3 = SIMD4<Float>()         // shadow alpha, pupil size, animal, texWidth px
    var bbox = SIMD4<Float>(0, 0, canvasW, canvasH) // tight 2D bounding box in canvas units
}
enum Part: Float { case body = 0, neck, head, foreleg, forelow, hindleg, hindlow, paw, ear, tail, acc, white, muzzle }

struct RigFrame {
    var prims: [Prim] = []
    var u = Uniforms()
    var head = V2(), earTop = V2(), paw = V2()
    var bones: [[V2]] = []
}

func projectGround(_ x: Float, _ y: Float) -> V2 { V2(x, y * camS) }

func buildRig(_ pose: Pose, style s: Style, heading: Float, eyes: EyeMode, spinner: Float, time: Float, shadow: Float = 1, needBones: Bool = false) -> RigFrame {
    var out = RigFrame()
    buildRig(pose, style: s, heading: heading, eyes: eyes, spinner: spinner, time: time, shadow: shadow, needBones: needBones, into: &out)
    return out
}

func buildRig(_ pose: Pose, style s: Style, heading: Float, eyes: EyeMode, spinner: Float, time: Float, shadow: Float = 1, needBones: Bool = false, into out: inout RigFrame) {
    out.prims.removeAll(keepingCapacity: true)
    if out.prims.capacity < 48 { out.prims.reserveCapacity(48) }
    out.bones.removeAll(keepingCapacity: needBones)
    var minX: Float = 1e4, minY: Float = 1e4, maxX: Float = -1e4, maxY: Float = -1e4
    let ch = cos(heading), sh = sin(heading)
    let cx = cos(pose.rollX), sx = sin(pose.rollX), cy = cos(pose.rollY), sy = sin(pose.rollY)
    let pivot: Float = 23
    let rolling = abs(pose.rollX) > 0.01 || abs(pose.rollY) > 0.01

    func rot(_ v: V3) -> V3 {
        guard rolling else { return v }
        let a = V3(v.x * cy + v.z * sy, v.y, -v.x * sy + v.z * cy)
        return V3(a.x, a.y * cx - a.z * sx, a.y * sx + a.z * cx)
    }
    func world(_ p: V3) -> V3 {
        var q = p; q.z -= pivot; q = rot(q); q.z += pivot
        q.x *= 1 - pose.squash * 0.5; q.y *= 1 - pose.squash * 0.5; q.z = q.z * (1 + pose.squash) + pose.lift
        return V3(q.x * ch - q.y * sh, q.x * sh + q.y * ch, q.z)
    }
    func viewDir(_ d: V3) -> V3 {
        let q = rot(d), w = V3(q.x * ch - q.y * sh, q.x * sh + q.y * ch, q.z)
        return V3(w.x, w.y * camS + w.z * camC, -w.y * camC + w.z * camS)
    }
    func proj(_ w: V3) -> V3 { V3(w.x + originU.x, w.y * camS + w.z * camC + originU.y, -w.y * camC + w.z * camS) }
    func ground(_ w: V3) -> V2 { V2(w.x + w.z * 0.24 + originU.x, (w.y - w.z * 0.02) * camS + originU.y - 1) }
    func flat(_ p: V3) -> V2 { let q = proj(world(p)); return V2(q.x, q.y) }

    let ow = 3.4 * s.outlineWidth
    @inline(__always)
    func precomputeCone(_ ax: Float, _ ay: Float, _ bx: Float, _ by: Float, _ ra: Float, _ rb: Float) -> (SIMD4<Float>, Float, Float) {
        let bax = bx - ax, bay = by - ay
        let l2 = bax * bax + bay * bay
        let dr = ra - rb
        if l2 <= dr * dr + 1e-4 {
            return (SIMD4<Float>(0, 0, 0, 1), -1, 0)
        }
        let l = sqrt(l2)
        let invL = 1.0 / l
        let sc = dr * invL
        let cc = sqrt(max(0, 1.0 - sc * sc))
        return (SIMD4<Float>(bax * invL, bay * invL, sc, cc), l, cc * l)
    }

    func add(_ a: V3, _ ra: Float, _ b: V3, _ rb: Float, _ part: Part, k: Float, up: V3 = V3(0, 0, 1), t0: Float = 0, t1: Float = 1, side: Float = 0) {
        let wa = world(a), wb = world(b), pa = proj(wa), pb = proj(wb), ga = ground(wa), gb = ground(wb), u = viewDir(up)
        let (bCone, bLen, bCL) = precomputeCone(pa.x, pa.y, pb.x, pb.y, ra, rb)
        let r = max(ra, rb)
        let bPad = r + max(k, ow + 6.0)
        let bMinX = min(pa.x, pb.x) - bPad, bMinY = min(pa.y, pb.y) - bPad
        let bMaxX = max(pa.x, pb.x) + bPad, bMaxY = max(pa.y, pb.y) + bPad

        // Shadow lies on the ground, pre-squashed by gy = (1, 2.1) so GPU coneFast needs zero sqrt/div
        let gy: Float = 2.1
        let saY = ga.y * gy, sbY = gb.y * gy
        let (sCone, sLen, sCL) = precomputeCone(ga.x, saY, gb.x, sbY, ra * 0.85, rb * 0.85)
        let sPadX = r * 0.85 + 15.0
        let sPadY = sPadX / gy
        let sMinX = min(ga.x, gb.x) - sPadX, sMinY = min(ga.y, gb.y) - sPadY
        let sMaxX = max(ga.x, gb.x) + sPadX, sMaxY = max(ga.y, gb.y) + sPadY

        out.prims.append(Prim(
            a: SIMD4(pa, ra),
            b: SIMD4(pb, rb),
            up: SIMD4(u, k),
            info: SIMD4(part.rawValue, t0, t1, side),
            bCone: bCone,
            bBox: SIMD4(bMinX, bMinY, bMaxX, bMaxY),
            sh: SIMD4(ga.x, saY, gb.x, sbY),
            sCone: sCone,
            sBox: SIMD4(sMinX, sMinY, sMaxX, sMaxY),
            lens: SIMD4(bLen, bCL, sLen, sCL)
        ))
        minX = min(minX, bMinX, sMinX)
        maxX = max(maxX, bMaxX, sMaxX)
        minY = min(minY, bMinY, sMinY)
        maxY = max(maxY, bMaxY, sMaxY)
    }

    // Torso
    let axis = simd_normalize(pose.chest - pose.hip)
    let dorsal = simd_normalize(V3(-axis.z, 0, axis.x) + V3(0, 0, 0.001))
    let hr = pose.hipR * s.chub, cr = pose.chestR * s.chub
    add(pose.hip, hr, pose.chest, cr, .body, k: 0, up: dorsal)

    // Head frame
    let cyaw = cos(pose.headYaw), syaw = sin(pose.headYaw), cp = cos(pose.headPitch), sp = sin(pose.headPitch), cr2 = cos(pose.headRoll), sr = sin(pose.headRoll)
    let F = V3(cyaw * cp, syaw * cp, sp), L0 = V3(-syaw, cyaw, 0), U0 = simd_cross(F, L0)
    let L = L0 * cr2 + U0 * sr, U = U0 * cr2 - L0 * sr
    let hs = s.head * 1.1
    func H(_ f: Float, _ l: Float, _ u: Float) -> V3 { pose.head + (F * f + L * l + U * u) * hs }
    let neckEnd = simd_mix(pose.chest, pose.head, V3(repeating: 0.6))
    add(pose.chest, cr * 0.92, neckEnd, 13 * hs, .neck, k: 9, up: dorsal)
    let R = 19.5 * hs
    add(H(-1.2, 0, 2.0), 18.2 * hs, H(3.0, 0, -2.8), 16.4 * hs, .head, k: 8, up: U)
    // Soft mochi cheeks so the cat head silhouette reads wider and plumper like catcursor.space
    if s.animal == .cat {
        add(H(1.0, 5.8, -2.4), 14.0 * hs, H(1.0, -5.8, -2.4), 14.0 * hs, .head, k: 7, up: U)
    }
    if s.animal == .fox || s.animal == .dog { add(H(8, 0, -6), 10 * hs, H(s.animal == .fox ? 23 : 19, 0, -7), (s.animal == .fox ? 3.2 : 7) * hs, .muzzle, k: 5, up: U) }
    if s.animal == .bear { add(H(8, 0, -6), 9 * hs, H(15, 0, -6), 7 * hs, .muzzle, k: 3, up: U) }

    // Ears
    let e = s.ears, back = pose.earBack
    for side in [Float(1), -1] {
        switch s.animal {
        case .bunny:
            let flop = 0.12 + back * 0.7
            let mid = H(-3 - 18 * flop, side * 9, 12 + 22 * e), tip = H(-4 - 46 * flop, side * (11 + 6 * flop), 10 + 46 * e * (1 - flop * 0.5))
            add(H(-1, side * 7, 11), 6, mid, 7.2, .ear, k: 5, up: F, t0: 0, t1: 0.5, side: side)
            add(mid, 7.2, tip, 3.6, .ear, k: 3, up: F, t0: 0.5, t1: 1, side: side)
        case .bear:
            add(H(-2, side * 12, 12), 7 * e, H(-3 - 4 * back, side * 14, 17), 7 * e, .ear, k: 2, up: F, side: side)
        case .dog:
            add(H(-2, side * 13, 12), 6, H(-3 - 6 * back, side * 20, 6), 7.5 * e, .ear, k: 3, up: F, t1: 0.5, side: side)
            add(H(-3 - 6 * back, side * 20, 6), 7.5 * e, H(-2 - 12 * back, side * 21, 6 - 15 * e), 6 * e, .ear, k: 2, up: F, t0: 0.5, side: side)
        default:
            // Two bones, wide in the middle and gently rounded at the tip for cute kitten ears.
            let tall = (21 - 5.5 * back) * e * (1 - pose.tuck * 0.55)
            let mid = H(-2.2 - 4 * back, side * (11.2 + 2 * back), 8.5 + tall * 0.5), tip = H(-3.5 - 10 * back, side * (13.4 + 5 * back), 8.5 + tall)
            add(H(-1.8, side * 9.4, 7), 10.8, mid, 7.1, .ear, k: 6, up: F, t0: 0, t1: 0.5, side: side)
            add(mid, 7.1, tip, 2.3 + pose.tuck * 2.8, .ear, k: 5, up: F, t0: 0.5, t1: 1, side: side)
        }
    }

    // Legs: shoulder -> knee -> paw
    func leg(_ root: V3, _ paw: V3, front: Bool) {
        let bend: Float = front ? -2 : 4
        let knee = simd_mix(root, paw, V3(repeating: 0.52)) + V3(bend, 0, 0)
        let foot = paw + V3(3.2, 0, 0)
        add(root, front ? 8 : 9.4, knee, 6.7, front ? .foreleg : .hindleg, k: 6, t1: 0.5)
        add(knee, 6.7, paw, 6, front ? .forelow : .hindlow, k: 4, t0: 0.5)
        add(paw, 6.2, foot, 6, .paw, k: 2)
        if needBones { out.bones.append([flat(root), flat(knee), flat(paw), flat(foot)]) }
    }
    leg(pose.chest + V3(0, 6, -3), pose.fl, front: true); leg(pose.chest + V3(0, -6, -3), pose.fr, front: true)
    leg(pose.hip + V3(-1, 7, -3), pose.hl, front: false); leg(pose.hip + V3(-1, -7, -3), pose.hr, front: false)

    // Tail
    var tp = pose.hip + pose.tailBase, el = pose.tailUp, sd = pose.tailSide
    var tailBones: [V2] = needBones ? [flat(pose.hip), flat(tp)] : []
    let short = s.animal == .bunny || s.animal == .bear
    if short {
        let n = pose.hip + V3(-hr * 0.95, 0, 4)
        add(n, 7 * s.tail, n + V3(-1, 0, 1), 7 * s.tail, s.animal == .bunny ? .white : .tail, k: 1)
    } else {
        let n = 18, seg = 60 * s.tail * (1 - pose.tuck * 0.55) / Float(n)
        for i in 0..<n {
            let dir = V3(-cos(el) * cos(sd), cos(el) * sin(sd), sin(el))
            var q = tp + dir * seg
            if !rolling { q.z = max(q.z, 4.5) }
            let t0 = Float(i) / Float(n), t1 = Float(i + 1) / Float(n)
            func rad(_ t: Float) -> Float {
                let thin = 5.2 - 2.2 * t
                return thin + (s.fluff - 1) * 4.2 * sin(.pi * min(1, 0.12 + t * 0.86)) + (t == 0 ? 0.8 : 0)
            }
            add(tp, rad(t0), q, rad(t1), .tail, k: i == 0 ? 7 : 1.5, up: V3(-1, 0, 0), t0: t0, t1: t1)
            tp = q; if needBones { tailBones.append(flat(q)) }
            // Curls more towards the tip, with a slow wave running down it.
            let u = Float(i) / Float(n - 1), share = 7 / Float(n) * (0.55 + 0.9 * u)
            el += pose.tailCurl * 1.16 * share; sd += (pose.tailSideCurl + pose.tailWave * sin(time * 3.2 - u * 3.4)) * share
        }
    }

    // Accessories
    switch s.accessory {
    case .none: break
    case .collar, .bow:
        let n = simd_mix(pose.chest, pose.head, V3(repeating: 0.42)), f = simd_normalize(pose.head - pose.chest)
        let fw = simd_normalize(V3(f.z, 0, -f.x) + V3(0.001, 0, 0)), r = 12.6 * max(s.chub, hs)
        var prev = n + fw * r * 0.9
        for i in 1...10 {
            let a = Float(i) / 10 * 2 * .pi, q = n + (fw * cos(a) * 0.9 + V3(0, 1, 0) * sin(a)) * r
            add(prev, 2.6, q, 2.6, .acc, k: 0); prev = q
        }
        let c = n + fw * (r + 2.5) - f * 1
        if s.accessory == .collar { add(c - f * 2.5, 4, c - f * 3, 4, .white, k: 0) }
        else {
            for y in [Float(1), -1] { add(c + V3(0, y * 1, 0), 1.6, c + V3(0, y * 8.5, 0) + f * 0.5, 5, .acc, k: 0) }
            add(c + fw * 2, 2.6, c + fw * 2, 2.5, .white, k: 0)
        }
    case .santa:
        let tilt = sin(time * 2) * 2
        var prev = H(1, 12.5, 14.5)
        for i in 1...10 { let a = Float(i) / 10 * 2 * .pi, q = H(1 + 10 * -sin(a), 12.5 * cos(a), 14.5); add(prev, 3.6, q, 3.6, .white, k: 0); prev = q }
        add(H(0, 0, 17), 11.5, H(-5, 4, 33), 5.5, .acc, k: 0)
        add(H(-5, 4, 33), 5.5, H(-12, 14 + tilt, 34), 2.6, .acc, k: 1)
        add(H(-13, 18 + tilt, 30), 4.8, H(-13, 18 + tilt, 30.1), 4.8, .white, k: 0)
    }

    // Face frame, colours and switches for the shader
    let hc = proj(world(H(1.2, 0, 0)))
    let pal = PaletteCache.resolve(s)
    out.u.headC = SIMD4(hc, R)
    out.u.headF = SIMD4(viewDir(F), 0); out.u.headL = SIMD4(viewDir(L), 0); out.u.headU = SIMD4(viewDir(U), 0)
    out.u.fur = pal.fur; out.u.fur2 = pal.fur2; out.u.eye = pal.eye; out.u.pupil = pal.pupil
    out.u.outline = pal.outline; out.u.inner = pal.inner; out.u.acc = pal.acc; out.u.line = pal.line
    out.u.p1 = SIMD4(Float(s.pattern.rawValue), ow, eyes.rawValue, pose.eyeOpen)
    out.u.p2 = SIMD4(pose.mouth, spinner, s.nose ? 1 : 0, s.eyeSize)
    out.u.p3 = SIMD4(0.17 * shadow, s.pupilSize, s.animal.index, 0)
    out.u.bbox = SIMD4(minX - 2.0, minY - 2.0, maxX + 2.0, maxY + 2.0)
    out.u.view.z = Float(out.prims.count); out.u.view.w = time
    out.head = V2(hc.x, hc.y)
    let e1 = flat(H(-4, 13, 38)), e2 = flat(H(-4, -13, 38))
    out.earTop = V2(hc.x, max(e1.y, e2.y))
    let lead = clamp01((pose.fr.x - pose.fl.x) / 12 + 0.5)
    out.paw = flat(simd_mix(pose.fl, pose.fr, V3(repeating: lead)) + V3(5, 0, -4))
    if needBones {
        out.bones.append(tailBones)
        out.bones.append([flat(pose.hip), flat(simd_mix(pose.hip, pose.chest, V3(repeating: 0.5))), flat(pose.chest), flat(neckEnd), flat(pose.head)])
        out.bones.append([flat(pose.head), flat(H(-2, 9, 14)), flat(H(-4, 13, 36))]); out.bones.append([flat(pose.head), flat(H(-2, -9, 14)), flat(H(-4, -13, 36))])
    }
}

import AppKit
private struct ResolvedPalette {
    var fur, fur2, eye, pupil, outline, inner, acc, line: SIMD4<Float>
}
private enum PaletteCache {
    private static var lastKey: (String, String, String, String, String, String, String)?
    private static var lastVal: ResolvedPalette?
    static func resolve(_ s: Style) -> ResolvedPalette {
        if let k = lastKey, let v = lastVal,
           k.0 == s.fur && k.1 == s.fur2 && k.2 == s.eye && k.3 == s.pupil && k.4 == s.outline && k.5 == s.inner && k.6 == s.accessoryColor {
            return v
        }
        let fur = NSColor(hex: s.fur).rgba
        let lum = simd_dot(V3(fur.x, fur.y, fur.z), V3(0.3, 0.59, 0.11))
        let l3 = V3(fur.x, fur.y, fur.z)
        let line = SIMD4<Float>(lum < 0.25 ? l3 + (V3(repeating: 1) - l3) * 0.26 : l3 * 0.72, 1)
        let v = ResolvedPalette(
            fur: fur, fur2: NSColor(hex: s.fur2).rgba, eye: NSColor(hex: s.eye).rgba, pupil: NSColor(hex: s.pupil).rgba,
            outline: NSColor(hex: s.outline).rgba, inner: NSColor(hex: s.inner).rgba, acc: NSColor(hex: s.accessoryColor).rgba, line: line
        )
        lastKey = (s.fur, s.fur2, s.eye, s.pupil, s.outline, s.inner, s.accessoryColor)
        lastVal = v
        return v
    }
}
