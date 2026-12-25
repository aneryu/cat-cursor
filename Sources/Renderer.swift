import AppKit
import Metal
import QuartzCore
import Darwin

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct Prim { float4 a, b, up, info, bCone, bBox, sh, sCone, sBox, lens; };
struct U { float4 view, headC, headF, headL, headU, fur, fur2, eye, pupil, outline, line, inner, acc, p1, p2, p3, bbox; };
struct V { float4 pos [[position]]; };

// Tight 4-vertex quad covering ONLY the character's 2D bounding box so empty tiles never run fragment threads.
vertex V vs(uint i [[vertex_id]], constant U &u [[buffer(0)]]) {
    float2 uv = float2((i & 1) ? u.bbox.z : u.bbox.x, (i & 2) ? u.bbox.w : u.bbox.y);
    float2 px = uv * u.view.x;
    float2 ndc = clamp(float2(px.x / max(u.p3.w, 1.0) * 2.0 - 1.0, px.y / max(u.view.y, 1.0) * 2.0 - 1.0), -1.0, 1.0);
    V o; o.pos = float4(ndc, 0.0, 1.0); return o;
}

// Zero-sqrt, zero-division variable-radius capsule SDF using CPU-precomputed cone constants.
static inline float coneFast(float2 p, float2 a, float2 b, float ra, float rb, float4 sc, float len, float cl) {
    if (len < 0.0) return min(length(p - a) - ra, length(p - b) - rb);
    float2 q = p - a;
    float2 w = float2(abs(sc.x * q.y - sc.y * q.x), dot(sc.xy, q));
    float k = w.y * sc.w - w.x * sc.z;
    if (k < 0.0) return length(w) - ra;
    if (k > cl) return length(w - float2(0.0, len)) - rb;
    return w.x * sc.w + w.y * sc.z - ra;
}
static inline float smin(float a, float b, float k) { if (k < .01) return min(a, b); float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * .25; }
static inline float cover(float d, float aa) { return clamp(.5 - d / aa, 0.0, 1.0); }
static inline float hash(float2 p) { return fract(sin(dot(p, float2(41.3, 289.1))) * 43758.5); }

static half4 shade(float2 at, constant U &u, constant Prim *pr) {
    float s = u.view.x, aa = 1.3 / s;
    float2 p = float2(at.x, u.view.y - at.y) / s;
    int n = int(u.view.z);
    float ow = u.p1.y;
    bool hasShadow = u.p3.x > 0.001;
    float2 ps = float2(p.x, p.y * 2.1);
    float D = 1e3, best = -1e4, nearest = 1e3, S = 1e3, dh = 1e3, headZ = -1e4, dl = 1e3, legZ = -1e4;
    float dEar = 1e3, dEar2 = 1e3, contact = 1e3; int win = 0, near = 0; float wt = 0, nt = 0; float3 nrm = float3(0, 0, 1);
    for (int i = 0; i < n; i++) {
        constant Prim &q = pr[i];
        int part = int(q.info.x);
        if (p.x >= q.bBox.x && p.x <= q.bBox.z && p.y >= q.bBox.y && p.y <= q.bBox.w) {
            float d = coneFast(p, q.a.xy, q.b.xy, q.a.w, q.b.w, q.bCone, q.lens.x, q.lens.y);
            D = smin(D, d, q.up.w);
            float t = q.lens.x > 0.0 ? clamp(dot(p - q.a.xy, q.bCone.xy) / q.lens.x, 0.0, 1.0) : 0.0;
            float r = mix(q.a.w, q.b.w, t), z = mix(q.a.z, q.b.z, t);
            if (d < nearest) { nearest = d; near = i; nt = t; }
            if (d < 0.0) {
                float2 off = p - mix(q.a.xy, q.b.xy, t); float h = sqrt(max(r * r - dot(off, off), 0.0));
                float zz = z + h;
                if (zz > best) { best = zz; win = i; wt = t; nrm = float3(off, h) / r; }
            }
            if (part == 2) { if (d < dh) { dh = d; headZ = z; } }
            if ((part == 4 || part == 6) && d > 0.0 && d < dl) { dl = d; legZ = z; }
            if (part == 8) { if (q.info.w > 0.0) dEar = min(dEar, d); else dEar2 = min(dEar2, d); }
        }
        if (hasShadow && p.x >= q.sBox.x && p.x <= q.sBox.z && p.y >= q.sBox.y && p.y <= q.sBox.w) {
            float ds = coneFast(ps, q.sh.xy, q.sh.zw, q.a.w * .85, q.b.w * .85, q.sCone, q.lens.z, q.lens.w);
            S = smin(S, ds, 6.0);
            if (part == 7) contact = min(contact, ds);
        }
    }
    // Pure empty or pure shadow pixels skip all fur/pattern/face shading
    if (D > ow + 4.0) {
        if (!hasShadow || (S > 9.5 && contact > 8.5)) return half4(0.0h);
        float shAlpha = u.p3.x * (.85 * smoothstep(9.0, -12.0, S) + .75 * smoothstep(8.0, -5.0, contact));
        return half4(0.0h, 0.0h, 0.0h, half(shAlpha));
    }
    if (best < -9e3) { win = near; wt = nt; }
    constant Prim &w = pr[win];
    int part = int(w.info.x), pat = int(u.p1.x);
    float T = mix(w.info.y, w.info.z, wt), dorsal = dot(nrm, w.up.xyz);
    float3 vF = u.headF.xyz, vL = u.headL.xyz, vU = u.headU.xyz;
    float2 hq = (p - u.headC.xy) / u.headC.w; float hh = 1 - dot(hq, hq);
    float3 hv = float3(hq, sqrt(max(hh, 0.0)));
    float f = dot(hv, vF), l = dot(hv, vL), uu = dot(hv, vU);
    bool isHead = part == 2 || part == 12;

    float3 col = u.fur.rgb; float m = 0;
    if (part <= 9 || part == 12) {
        if (pat == 1) {
            float wv = .04 * sin(dorsal * 5);
            if (part == 0 || part == 1) { float b = abs(fract((T + (part == 1 ? .1 : 0.0) + wv) * 3.4) - .5) * 2; m = smoothstep(0.0, .12, b - mix(1.02, .60, clamp(dorsal * .75 + .55, 0.0, 1.0))); }
            else if (part == 9) { float b = abs(fract(T * 5.5) - .5) * 2; m = smoothstep(.0, .15, b - .5); }
            else if (part >= 3 && part <= 6) { float b = abs(fract(T * 4 + .2) - .5) * 2; m = smoothstep(.0, .15, b - .72) * step(.2, T); }
            else if (part == 2 && hh > 0) {
                float a = max(0.0, 1 - smoothstep(.35, .95, uu));
                for (int k = -1; k <= 1; k++) { float len = k == 0 ? .30 : .42; m = max(m, (1 - smoothstep(.03, .065, abs(l - k * .2))) * smoothstep(len, len + .08, uu)); }
                if (abs(l) > .72) m = max(m, 1 - smoothstep(.03, .06, min(abs(uu - .02), abs(uu + .24))));
                (void)a;
            }
        } else if (pat == 2) {
            if (part == 0) m = smoothstep(.12, .2, -dorsal - .1);
            if (part == 1) m = smoothstep(.0, .1, -dorsal - .15);
            if (part == 7) m = 1;
            if (part == 4 || part == 6) m = smoothstep(.72, .76, T);
            if (part == 9) m = smoothstep(.74, .76, T);
            if (part == 2 && hh > 0 && f > 0) m = max(smoothstep(.0, .06, .50 - length(float2(l * .95, uu + .52))), smoothstep(0.0, .03, .10 - abs(l) - max(0.0, uu) * .12) * step(uu, .7) * step(-.5, uu) * (u.p3.z == 1 ? 0.0 : 1.0));
            if (part == 12) m = step(dorsal, .25);
        } else if (pat == 3) {
            if (part == 0) m = step(.42, sin(T * 6.5 + 1.2) * .7 + dorsal * .75);
            if (part == 2 && hh > 0) m = step(.0, l * 1.1 + uu * .55 - .28 + .06 * sin(uu * 9));
            if (part == 8) m = w.info.w > 0 ? 1 : 0;
            if (part == 9) m = step(.35, T);
            if (part == 5) m = step(T, .3);
            if (u.p3.z == 4 && part == 8) m = 1;
        } else if (pat == 4) {
            if (part >= 7 && part <= 9) m = 1;
            if (part == 4 || part == 6) m = smoothstep(.45, 1.0, T);
            if (part == 2 && hh > 0) m = 1 - smoothstep(.45, .95, length(float2(l, uu + .22)) + (f < 0 ? 1.0 : 0.0));
            if (part == 12) m = 1;
        } else if (pat == 5) {
            float2 g = part == 2 ? float2(l, uu) * 2.6 + 7 : float2(T * 4 + part * 3.1, dorsal * 2.1 + 9);
            float2 c = floor(g), o = fract(g) - .5; float r = hash(c);
            m = r > .3 ? 1 - smoothstep(.2, .28, length(o - (r - .5) * .3)) : 0;
            if (part == 2 && f > .3 && uu < .25) m = 0;
            if (part == 7) m = 0;
        }
        col = mix(col, u.fur2.rgb, clamp(m, 0.0, 1.0));
        if (u.p3.z == 1 && part == 7) col = u.inner.rgb;                       // fox socks
        if (u.p3.z == 3 && part == 12) col = u.fur2.rgb;                       // bear muzzle
        if (part == 8 && u.p3.z != 4) {                                        // inside of the ear
            float d = w.info.w > 0.0 ? dEar : dEar2, low = u.p3.z == 3 ? 1.0 : smoothstep(.12, .5, T);
            col = mix(col, u.inner.rgb, cover(d + 2.9, aa * 2) * smoothstep(.15, .4, vF.z) * low);
        }
    } else if (part == 10) col = u.acc.rgb * mix(.86, 1.0, clamp(nrm.y + .7, 0.0, 1.0));
    else if (part == 11) col = float3(.985, .98, .96) * mix(.9, 1.0, clamp(nrm.y + .8, 0.0, 1.0));
    if (part == 11 && u.p2.z < 5 && u.p3.w == 1) col = float3(.95, .75, .25) * mix(.8, 1.05, clamp(nrm.y + .7, 0.0, 1.0));

    // Gently darker towards the ground on light coats + velvety top rim on dark fur
    float furLum = dot(col, float3(0.3, 0.59, 0.11));
    if (part <= 9 && furLum < 0.16) {
        float rimTop = smoothstep(0.35, 0.92, dot(nrm, normalize(float3(-0.25, 0.72, 0.65))));
        float rimEdge = smoothstep(0.18, 0.62, 1.0 - max(nrm.z, 0.0));
        col += float3(0.16, 0.16, 0.18) * (rimTop * 0.62 + rimEdge * 0.18);
    } else {
        col *= mix(float3(.945, .925, .90), float3(1), smoothstep(-3.0, -.6, (p.y - u.headC.y) / u.headC.w));
    }

    // Soft crease where the head or a leg overlaps the body
    if (!isHead && part != 8 && part < 10 && headZ > best && dh > 0) col = mix(col, u.line.rgb, cover(abs(dh - .5) - .3, aa) * .85 * smoothstep(.12, .4, vF.z) * smoothstep(-.35, .75, dot(normalize(p - u.headC.xy), normalize(float2(-vF.x, -.45)))));
    if (part < 8 && !isHead && legZ + 2 > best && dl < 2) col = mix(col, u.line.rgb, cover(abs(dl - .4) - .25, aa) * .55);

    // Face
    if (isHead && hh > 0 && f > 0) {
        float es = .245 * u.p2.w, ex = .44;
        float2 e = float2(abs(l) - ex, uu - .01) / es; float fw = max(aa / u.headC.w / es * 1.1 / max(.3, abs(f)), .02);
        if (abs(l) < 1) {
            int mode = int(u.p1.z); float open = u.p1.w;
            if (mode == 0 && open < .25) mode = 2;
            if (mode == 0) {
                float2 g = float2(e.x, e.y / mix(.38, 1.0, open)); float r = length(g);
                col = mix(col, u.eye.rgb, cover(r - 1.02, fw));
                if (u.p3.y > 0.05) {
                    col = mix(col, u.pupil.rgb, cover(r - u.p3.y, fw));
                    float gl = u.p3.y > .8 ? .24 : .18;
                    col = mix(col, float3(1.0), cover(length(g - float2(-.24, .32)) - gl, fw));
                } else {
                    // Iconic solid glowing yellow eyes (catcursor.space black cat) with subtle bright glint
                    col = mix(col, float3(1.0, 0.99, 0.92), cover(length(g - float2(-.26, .34)) - .18, fw) * 0.72);
                }
            } else if (mode == 3) {
                float r = length(e), a = atan2(e.y, e.x) / 6.28318 * (l > 0 ? 1 : -1);
                float sp = abs(fract(r * 2.1 - a - u.view.w * 1.5) - .5) * 2;
                col = mix(col, u.eye.rgb, cover(r - 1.05, fw) * smoothstep(.35, .6, sp));
            } else {
                float sg = mode == 1 ? 1 : -1; float2 g = float2(e.x, (e.y * sg + .45));
                float arc = max(abs(length(g) - 1) - .18, -(g.y - .25));
                float3 ec = dot(abs(u.eye.rgb - u.fur.rgb), float3(1)) > .5 && u.p3.y < .8 ? u.eye.rgb : u.pupil.rgb;
                if (dot(abs(ec - u.fur.rgb), float3(1)) < .3) ec = u.eye.rgb;
                col = mix(col, ec, cover(arc, fw));
            }
        }
        float fa = aa / u.headC.w * 1.2;
        if (u.p2.x > .03) {                                                     // open mouth
            float k = u.p2.x; float2 g = float2(l, uu + .42);
            float mth = max(length(g / float2(.20, .30 * k)) - 1, (g.y - .12 * k) / .2) * .2;
            col = mix(col, float3(.66, .13, .18), cover(mth, fa));
            col = mix(col, float3(.95, .50, .52), cover(max(mth, (length((g + float2(0, .22 * k)) / float2(.13, .12)) - 1) * .12), fa));
            float tooth = max(abs(abs(l) - .09) - .035 * clamp((g.y + .02) / (.12 * k) , 0.0, 1.0), -g.y - .02);
            col = mix(col, float3(1), cover(max(tooth, mth), fa) * step(.4, k));
        }
        if (u.p2.y >= 0) {                                                      // loading spinner on the forehead
            float2 g = float2(l, uu - .52); float r = length(g), a = atan2(g.x, g.y) / 6.28318;
            float cell = floor(a * 8 + .5), ca = cell / 8 * 6.28318; float2 c = float2(sin(ca), cos(ca)) * .155;
            float on = fract(cell / 8 - u.p2.y);
            float3 sc = dot(u.fur.rgb, float3(.33)) > .5 ? float3(.1) : float3(1);
            col = mix(col, sc, cover(length(g - c) - .036, fa) * mix(.15, 1.0, on * on) * step(r, .3));
        }
    }
    if ((u.p2.z > 0 || u.p3.z == 1 || u.p3.z == 4) && isHead && vF.z > -.25) { // nose, sits on the muzzle tip
        float reach = u.p3.z == 1 ? 1.34 : (u.p3.z == 4 ? 1.36 : (u.p3.z == 3 ? 1.12 : .97));
        float2 c = u.headC.xy + (vF.xy * reach - vU.xy * (reach > 1.05 ? .24 : .26)) * u.headC.w;
        float2 g = (p - c) / u.headC.w; float3 nc = reach > 1.05 ? float3(.1, .07, .07) : float3(.93, .50, .55);
        float w2 = (reach > 1.05 ? .15 : .085) * max(.55, abs(vF.z)), h2 = reach > 1.05 ? .11 : .06;
        col = mix(col, nc, cover((length(g / float2(w2, h2)) - 1) * h2, aa / u.headC.w));
    }

    float inside = cover(D, aa), rim = cover(D - ow, aa);
    float shadow = u.p3.x * (.85 * smoothstep(9.0, -12.0, S) + .75 * smoothstep(8.0, -5.0, contact));
    float halo = .10 * smoothstep(ow + 3.5, ow, D);                             // keeps the white edge readable on white pages
    half4 c = half4(0.0h, 0.0h, 0.0h, half(max(shadow, halo)));
    half r = half(rim), ins = half(inside);
    c = c * (1.0h - r) + half4(half3(u.outline.rgb), 1.0h) * r;
    c = c * (1.0h - ins) + half4(half3(col), 1.0h) * ins;
    return c;
}
// Coat markings have hard edges, so pixels where the colour changes are drawn from four samples.
fragment half4 fs(V in [[stage_in]], constant U &u [[buffer(0)]], constant Prim *pr [[buffer(1)]]) {
    half4 c = shade(in.pos.xy, u, pr); half3 e = fwidth(c.rgb);
    if (max(e.x, max(e.y, e.z)) < 0.06h) return c;
    return (shade(in.pos.xy + float2(-.125, -.375), u, pr) + shade(in.pos.xy + float2(.375, -.125), u, pr) + shade(in.pos.xy + float2(-.375, .125), u, pr) + shade(in.pos.xy + float2(.125, .375), u, pr)) * 0.25h;
}
"""

final class Renderer {
    static let shared = Renderer()
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipe: MTLRenderPipelineState
    private let renderPass: MTLRenderPassDescriptor
    private var ringBuffers: [MTLBuffer] = []
    private var ringIndex = 0
    private let ringCapacity = 64

    private init() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { fatalError("Metal is not available on this Mac") }
        device = d; queue = q
        pipe = autoreleasepool {
            do {
                let lib = try d.makeLibrary(source: shaderSource, options: nil)
                let pd = MTLRenderPipelineDescriptor()
                pd.vertexFunction = lib.makeFunction(name: "vs"); pd.fragmentFunction = lib.makeFunction(name: "fs")
                pd.colorAttachments[0].pixelFormat = .bgra8Unorm
                return try d.makeRenderPipelineState(descriptor: pd)
            } catch { fatalError("Shader: \(error)") }
        }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        renderPass = rp
        malloc_zone_pressure_relief(nil, 0)
        let bytes = MemoryLayout<Prim>.stride * ringCapacity
        ringBuffers = (0..<2).compactMap { _ in d.makeBuffer(length: bytes, options: .storageModeShared) }
    }

    private func encode(_ f: RigFrame, to tex: MTLTexture, scale: Float, offset: V2 = V2()) -> MTLCommandBuffer? {
        guard let cb = queue.makeCommandBufferWithUnretainedReferences() else { return nil }
        renderPass.colorAttachments[0].texture = tex
        guard let e = cb.makeRenderCommandEncoder(descriptor: renderPass) else { return nil }
        renderPass.colorAttachments[0].texture = nil
        var u = f.u
        let count = min(f.prims.count, ringCapacity)
        u.view.x = scale; u.view.y = Float(tex.height); u.view.z = Float(count); u.p3.w = Float(tex.width)

        let buf = ringBuffers[ringIndex]
        ringIndex = (ringIndex + 1) % ringBuffers.count
        let dst = buf.contents().bindMemory(to: Prim.self, capacity: ringCapacity)
        if offset != V2() {
            let off4 = SIMD4<Float>(offset.x, offset.y, offset.x, offset.y)
            let shOff = SIMD4<Float>(offset.x, offset.y * 2.1, offset.x, offset.y * 2.1)
            for i in 0..<count {
                var p = f.prims[i]
                p.a.x -= offset.x; p.a.y -= offset.y; p.b.x -= offset.x; p.b.y -= offset.y
                p.bBox -= off4; p.sh -= shOff; p.sBox -= off4
                dst[i] = p
            }
            u.headC.x -= offset.x; u.headC.y -= offset.y
            u.bbox -= off4
        } else {
            f.prims.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { memcpy(dst, base, MemoryLayout<Prim>.stride * count) }
            }
        }
        e.setRenderPipelineState(pipe)
        e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentBuffer(buf, offset: 0, index: 1)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
        return cb
    }

    func draw(_ f: RigFrame, in layer: CAMetalLayer) {
        autoreleasepool {
            guard layer.drawableSize.width > 1, let dr = layer.nextDrawable(),
                  let cb = encode(f, to: dr.texture, scale: Float(layer.drawableSize.width) / canvasW) else { return }
            cb.present(dr); cb.commit()
        }
    }

    /// Still picture. `crop` is in canvas units (origin bottom left).
    func image(_ f: RigFrame, crop: CGRect, scale: CGFloat) -> CGImage? {
        let w = Int(crop.width * scale), h = Int(crop.height * scale)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let tex = device.makeTexture(descriptor: td), let cb = encode(f, to: tex, scale: Float(scale), offset: V2(Float(crop.minX), Float(crop.minY))) else { return nil }
        if td.storageMode == .managed, let b = cb.makeBlitCommandEncoder() { b.synchronize(resource: tex); b.endEncoding() }
        cb.commit(); cb.waitUntilCompleted()
        var data = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&data, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let p = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
