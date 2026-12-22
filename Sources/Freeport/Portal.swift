import Metal
import CoreGraphics

/// Draws the portal: light that swirls in an oval, and that becomes the outline of a smiling face.
/// The graphics processor does it, in a picture no larger than needed.
@MainActor final class Portal {
    enum State { case preparing, ready(Portal), unavailable }
    private(set) static var state: State?

    /// Gets it ready without holding up the window, then calls `done`. Unavailable on a Mac without Metal, such as some virtual ones.
    static func prepare(_ done: @escaping @MainActor () -> Void) {
        switch state {
        case .ready, .unavailable: return done()
        case .preparing: return waiting.append(done)
        case nil: waiting.append(done)
        }
        state = .preparing
        Task {
            let parts = await Task.detached(priority: .userInitiated) { compile() }.value
            state = parts.map { .ready(Portal($0)) } ?? .unavailable
            waiting.forEach { $0() }
            waiting = []
        }
    }
    private static var waiting: [@MainActor () -> Void] = []

    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private var buffer: MTLBuffer?
    /// A picture takes less than a millisecond. When the graphics processor hangs, the window must not wait for it.
    private static let patience = DispatchTimeInterval.milliseconds(100), maxFailures = 5
    private var failures = 0

    private init(_ parts: Parts) { (queue, pipeline) = (parts.queue, parts.pipeline) }

    private struct Parts: Sendable { let queue: MTLCommandQueue, pipeline: MTLComputePipelineState }

    nonisolated private static func compile() -> Parts? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let function = try? device.makeLibrary(source: source, options: nil).makeFunction(name: "portal"),
              let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
        return Parts(queue: queue, pipeline: pipeline)
    }

    /// `face` goes from 0, a portal, to 1, a face. `eyes` is how wide they are open. The oval fills two thirds of the picture.
    func image(width: Int, height: Int, time: Double, face: Double, eyes: Double, isDark: Bool) -> CGImage? {
        let row = width * 4, length = row * height
        guard width > 0, height > 0 else { return nil }
        if buffer.map({ $0.length < length }) ?? true { buffer = queue.device.makeBuffer(length: length, options: .storageModeShared) }
        guard let buffer, let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return nil }
        var values = [Float(time), Float(face), Float(eyes), isDark ? 1 : 0, Float(width), Float(height)]
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBytes(&values, length: values.count * MemoryLayout<Float>.stride, index: 1)
        let side = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: side, height: pipeline.maxTotalThreadsPerThreadgroup / side, depth: 1))
        encoder.endEncoding()
        let done = DispatchSemaphore(value: 0)
        commands.addCompletedHandler { @Sendable _ in done.signal() }
        commands.commit()
        guard done.wait(timeout: .now() + Self.patience) == .success, commands.status == .completed else {
            // It may still be writing into this buffer. After a few tries the plain ring takes over.
            self.buffer = nil
            failures += 1
            if failures == Self.maxFailures { Self.state = .unavailable }
            return nil
        }
        failures = 0
        guard let data = CGDataProvider(data: Data(bytes: buffer.contents(), count: length) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Compiled for this Mac when the window first opens. In it, the edge of the portal is 1 away from its middle.
    nonisolated private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    constant float turn = 6.28318;
    constant float3 violet = float3(.36, .15, 1), blue = float3(0, .72, 1), light = float3(.75, .96, 1);

    static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
    static float noise(float2 p) {
        float2 i = floor(p), u = fract(p);
        u = u * u * (3 - 2 * u);
        return mix(mix(hash(i), hash(i + float2(1, 0)), u.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), u.x), u.y);
    }
    static float clouds(float2 p) {
        float sum = 0, part = .5;
        for (int i = 0; i < 4; i++) { sum += part * noise(p); p = p * 2.03 + 7.1; part *= .5; }
        return sum;
    }
    // Above 0 outside the lines of the face: two eyes, a smile and a ring around them.
    static float outline(float2 p, float line, float eyes) {
        float2 eye = float2(abs(p.x) - .34, p.y + .2) / float2(.095, max(.02, .205 * eyes));
        float2 smile = p - float2(0, .09), end = .47 * float2(cos(.38), sin(.38));
        float angle = atan2(smile.y, smile.x);
        float mouth = angle > .38 && angle < 2.76 ? abs(length(smile) - .47) : min(length(smile - end), length(smile - end * float2(-1, 1)));
        return min(abs(length(p) - .93) - line, min((length(eye) - 1) * .095, mouth - .072));
    }

    kernel void portal(device uchar4 *pixels [[buffer(0)]], constant float *values [[buffer(1)]], uint2 at [[thread_position_in_grid]]) {
        float t = values[0], face = values[1], eyes = values[2], dark = values[3];
        float2 size = float2(values[4], values[5]), p = ((float2(at) + .5) / size - .5) * 3;
        float r = length(p), a = atan2(p.y, p.x), cloud = clouds(p * 2.2 + float2(t * .25, -t * .2));

        // Two rings of tails that chase each other, and a soft glow around them.
        float outer = fract((a + 2.2 * r - t * 2.1) / turn * 3), inner = fract((a - 2.24 * r - t * 3.1 + 1) / turn * 4);
        float tails = pow(outer, 1.8) * exp(-pow((r - .86 - .1 * (1 - outer)) / .17, 2));
        float middle = pow(inner, 2.2) * exp(-pow((r - .5 - .12 * (1 - inner)) / .16, 2));
        float edge = 1 + .07 * (clouds(float2(cos(a), sin(a)) * 2.2 + float2(t * .7, -t * .5)) - .45);
        float3 color = mix(violet, blue, .5 + .5 * sin(a + t * .9 + cloud * 3));
        color = mix(color, light, saturate(tails * tails * .8 + middle * middle * .6));
        color = mix(color, light, exp(-pow((r - edge + .03) / .045, 2)) * .24);
        float inside = smoothstep(edge + .012, edge - .012, r);
        float glow = exp(-max(r - edge, 0.) * 8) * .34 * (.75 + .5 * cloud) * smoothstep(1.5, 1.2, r);
        float alpha = max(inside * saturate(tails * 1.5 + middle * 1.3 + .16 * smoothstep(1., .2, r)), (1 - inside) * glow);
        color = mix(mix(violet, blue, .45 + .4 * sin(a * 2 + t)), color, inside);

        // The tails close into a ring while the face unwinds inside it.
        if (face > 0) {
            float done = face * face * (3 - 2 * face), left = 1 - done;
            float tail = fract((a + 1.4 * r * left - t * 2.1 - done * 3) / turn * 3);
            float line = mix(.13 * pow(tail, 1.3) - .02, .064, smoothstep(.15, .9, face));
            float2 q = p * (1 + .16 * left * (1 - tail));
            float twist = 3.2 * left * (pow(max(0., 1 - r), 1.15) + .06);
            q = float2(q.x * cos(twist) + q.y * sin(twist), q.y * cos(twist) - q.x * sin(twist));
            float far = outline(q, line, eyes) - .02 * left;
            float shape = smoothstep(.02, -.02, far) * smoothstep(1.06, 1.01, r * mix(1., .97, face));
            float3 low = mix(float3(.16, .66, 1), float3(.5, .88, 1), dark), mid = mix(float3(.23, .33, 1), float3(.62, .71, 1), dark);
            float3 high = mix(float3(.42, .14, .96), float3(.79, .65, 1), dark);
            float way = saturate(.5 + .42 * (p.x * .6 - p.y));
            float3 ink = way < .5 ? mix(low, mid, way * 2) : mix(mid, high, way * 2 - 1);
            ink = mix(mix(color, ink, smoothstep(0., .4, face) * .3), ink, smoothstep(.35, .85, face));
            float halo = exp(-max(far, 0.) * 15) * .42 * left * smoothstep(1.5, 1.2, r);
            float next = max(shape * mix(max(alpha, .35), 1., smoothstep(.2, .72, face)), halo), k = smoothstep(0., .3, face);
            alpha = mix(alpha, next, k);
            color = mix(color, ink, k);
        }
        pixels[at.y * uint(size.x) + at.x] = uchar4(round(saturate(float4(color * alpha, alpha)) * 255));
    }
    """
}
