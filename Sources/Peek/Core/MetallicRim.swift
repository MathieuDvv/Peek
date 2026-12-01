import AppKit
import Metal
import QuartzCore

/// A thin, slowly flowing liquid-metal outline along the edge of a rounded rectangle.
///
/// A Metal port of the "liquid metal" shader (Paper Shaders, as used by Hyperiux's Metallic Button, MIT):
/// bright and dark bands with red/blue fringes drifting at an angle. Only strips along the edges are
/// drawn, so a large pane costs no more than its outline. The view never takes clicks.
final class MetallicRim: NSView {
    /// Corner radius of the shape the rim follows, in points.
    var cornerRadius: CGFloat = 0 { didSet { renderIfIdle() } }
    /// Width of the visible metal, in points.
    var rimWidth: CGFloat = 2 { didSet { renderIfIdle() } }
    /// Size of the pattern's reference box in points: nil uses the shorter side (the button's look);
    /// large panes use a fixed size so the bands keep a similar density along long edges.
    var patternSize: CGFloat? { didSet { renderIfIdle() } }
    /// Flow speed: 0.6 at rest, 1 on hover, 2.4 for a moment after a click.
    var speed: Double = 0.6 { didSet { updateRunning() } }
    /// Overall strength (dims the rim of an inactive pane).
    var intensity: CGFloat = 1 { didSet { renderIfIdle() } }

    /// Where the flow is: at rest a still rim shows this moment of the pattern.
    var time: Double = 0 { didSet { renderIfIdle() } }
    private var lastTick: CFTimeInterval?
    private var link: CADisplayLink?
    private var occlusionObserver: NSObjectProtocol?
    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.device = MetalRimRenderer.shared?.device
        l.pixelFormat = .bgra8Unorm
        l.isOpaque = false
        l.framebufferOnly = true
        l.needsDisplayOnBoundsChange = true
        return l
    }

    /// Decoration only: clicks go to whatever is underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRunning() }
            }
        }
        if window == nil {
            // The display link holds on to this view: let it go with the window.
            link?.invalidate()
            link = nil
        }
        updateScale()
        updateRunning()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    override func viewDidHide() { super.viewDidHide(); updateRunning() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateRunning() }

    override func layout() {
        super.layout()
        updateScale()
        renderIfIdle()
    }

    private func updateScale() {
        guard let metalLayer else { return }
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
    }

    // MARK: Animation

    private var shouldAnimate: Bool {
        guard let window, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        return speed > 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func updateRunning() {
        if shouldAnimate {
            if link == nil {
                let l = displayLink(target: self, selector: #selector(tick(_:)))
                // A decoration: 30 frames a second is plenty and halves the work.
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
                l.add(to: .main, forMode: .common)
                link = l
            }
            link?.isPaused = false
        } else {
            link?.isPaused = true
            lastTick = nil
            renderIfIdle()
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        if let lastTick { time += min(now - lastTick, 0.1) * speed }
        lastTick = now
        render()
    }

    /// Draws a still frame when nothing is animating (paused, reduced motion, a size change).
    private func renderIfIdle() {
        guard link == nil || link?.isPaused == true else { return }
        render()
    }

    private func render() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, let metalLayer, let renderer = MetalRimRenderer.shared,
              bounds.width >= 2, bounds.height >= 2 else { return }
        let scale = Float(metalLayer.contentsScale)
        let size = metalLayer.drawableSize
        let shortest = Float(min(bounds.width, bounds.height))
        var u = MetalRimRenderer.Uniforms(
            resolution: SIMD2(Float(size.width), Float(size.height)),
            time: Float(time),
            scale: 8,
            reference: Float(patternSize ?? CGFloat(shortest)) * scale,
            radius: Float(cornerRadius) * scale,
            rim: Float(rimWidth) * scale,
            angle: 45, repetition: 4, softness: 0.5, shiftRed: 0.3, shiftBlue: 0.3, distortion: 0,
            alpha: Float(intensity))
        renderer.draw(&u, in: metalLayer)
    }
}

/// The shared Metal device and pipeline for every rim.
final class MetalRimRenderer {
    struct Uniforms {
        var resolution: SIMD2<Float>
        var time: Float
        var scale: Float
        var reference: Float
        var radius: Float
        var rim: Float
        var angle: Float
        var repetition: Float
        var softness: Float
        var shiftRed: Float
        var shiftBlue: Float
        var distortion: Float
        var alpha: Float
    }

    static let shared: MetalRimRenderer? = MetalRimRenderer()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "rimVertex")
            desc.fragmentFunction = library.makeFunction(name: "rimFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("Peek: metallic rim shader failed: \(error)")
            return nil
        }
        self.device = device
        self.queue = queue
    }

    func draw(_ u: inout Uniforms, in layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        // Four strips along the edges (top, bottom, left, right): 24 vertices.
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 24)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 resolution;
        float time, scale, reference, radius, rim;
        float angle, repetition, softness, shiftRed, shiftBlue, distortion, alpha;
    };

    struct VOut { float4 position [[position]]; };

    #define PI 3.14159265358979323846

    vertex VOut rimVertex(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        float2 R = u.resolution;
        float half_ = min(R.x, R.y) * 0.5;
        // Wide enough for the rim and the rounded corners it follows, plus a pixel for smoothing.
        float w = min(max(u.rim, u.radius + u.rim) + 2.0, half_);
        uint q = vid / 6, c = vid % 6;
        float4 r = q == 0 ? float4(0, 0, R.x, w)
                 : q == 1 ? float4(0, R.y - w, R.x, R.y)
                 : q == 2 ? float4(0, w, w, R.y - w)
                 : float4(R.x - w, w, R.x, R.y - w);
        const float2 corners[6] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(0, 1), float2(1, 0), float2(1, 1) };
        float2 k = corners[c];
        float2 p = float2(mix(r.x, r.z, k.x), mix(r.y, r.w, k.y));
        VOut o;
        o.position = float4(p.x / R.x * 2.0 - 1.0, 1.0 - p.y / R.y * 2.0, 0, 1);
        return o;
    }

    static float2 rotate2(float2 uv, float th) { return float2x2(float2(cos(th), sin(th)), float2(-sin(th), cos(th))) * uv; }
    static float3 gmod(float3 x, float y) { return x - y * floor(x / y); }
    static float2 gmod(float2 x, float y) { return x - y * floor(x / y); }
    static float3 permute(float3 x) { return gmod(((x * 34.0) + 1.0) * x, 289.0); }

    static float snoise(float2 v) {
        const float4 C = float4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
        float2 i = floor(v + dot(v, C.yy));
        float2 x0 = v - i + dot(i, C.xx);
        float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
        float4 x12 = x0.xyxy + C.xxzz;
        x12.xy -= i1;
        i = gmod(i, 289.0);
        float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));
        float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
        m = m * m;
        m = m * m;
        float3 x = 2.0 * fract(p * C.www) - 1.0;
        float3 h = abs(x) - 0.5;
        float3 ox = floor(x + 0.5);
        float3 a0 = x - ox;
        m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
        float3 g;
        g.x = a0.x * x0.x + h.x * x0.y;
        g.yz = a0.yz * x12.xz + h.yz * x12.yw;
        return 130.0 * dot(m, g);
    }

    static float colorChanges(float c1, float c2, float p, float3 w, float blur, float bump) {
        float ch = mix(c2, c1, smoothstep(0.0, 2.0 * blur, p));
        float border = w[0];
        ch = mix(ch, c2, smoothstep(border, border + 2.0 * blur, p));
        border = w[0] + 0.4 * (1.0 - bump) * w[1];
        ch = mix(ch, c1, smoothstep(border, border + 2.0 * blur, p));
        border = w[0] + 0.5 * (1.0 - bump) * w[1];
        ch = mix(ch, c2, smoothstep(border, border + 2.0 * blur, p));
        border = w[0] + w[1];
        ch = mix(ch, c1, smoothstep(border, border + 2.0 * blur, p));
        float gt = (p - w[0] - w[1]) / w[2];
        float gradient = mix(c1, c2, smoothstep(0.0, 1.0, gt));
        return mix(ch, gradient, smoothstep(border, border + 0.5 * blur, p));
    }

    fragment float4 rimFragment(VOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float2 R = u.resolution;
        float2 pos = in.position.xy;

        // Rounded-rectangle ring, smoothed over one pixel on both edges.
        float2 q = abs(pos - R * 0.5) - (R * 0.5 - u.radius);
        float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - u.radius;
        float mask = clamp(0.5 - d, 0.0, 1.0) * clamp(0.5 + d + u.rim, 0.0, 1.0);

        float t = 0.3 * (u.time + 2.8);
        float2 glPos = float2(pos.x, R.y - pos.y);
        float2 uv = (glPos - R * 0.5) / u.reference / u.scale + 0.5;
        uv.y = 1.0 - uv.y;
        float cycleWidth = u.repetition;

        float angle = (-u.angle + 70.0) * PI / 180.0;
        float2 ruv = uv - 0.5;
        ruv = float2(ruv.x * cos(angle) - ruv.y * sin(angle), ruv.x * sin(angle) + ruv.y * cos(angle)) + 0.5;

        float2 shapeUV = (uv - 0.5) * 0.67;
        float edge = pow(clamp(3.0 * length(shapeUV), 0.0, 1.0), 18.0);
        float fe = fwidth(edge);
        edge = smoothstep(0.9 - 2.0 * fe, 0.9, edge);
        float opacity = 1.0 - smoothstep(0.9 - 2.0 * fe, 0.9, edge);
        edge = 1.2 * edge;

        float diagBLtoTR = ruv.x - ruv.y;
        float diagTLtoBR = ruv.x + ruv.y;
        float3 color1 = float3(0.98, 0.98, 1.0);
        float3 color2 = float3(0.1, 0.1, 0.1 + 0.1 * smoothstep(0.7, 1.3, diagTLtoBR));

        float2 guv = uv - 0.5;
        float dist = length(guv + float2(0.0, 0.2 * diagBLtoTR));
        guv = rotate2(guv, (0.25 - 0.2 * diagBLtoTR) * PI);
        float direction = guv.x;
        float uy = max(uv.y, 0.0);

        float bump = 1.0 - pow(1.8 * dist, 1.2);
        bump *= pow(uy, 0.3);

        float thin1 = 0.12 / cycleWidth * (1.0 - 0.4 * bump);
        float thin2 = 0.07 / cycleWidth * (1.0 + 0.4 * bump);
        float wide = 1.0 - thin1 - thin2;

        float noise = snoise(uv - t);
        edge += (1.0 - edge) * u.distortion * noise;

        direction += diagBLtoTR;
        direction -= 2.0 * noise * diagBLtoTR * (smoothstep(0.0, 1.0, edge) * (1.0 - smoothstep(0.0, 1.0, edge)));

        bump *= clamp(pow(uy, 0.1), 0.3, 1.0);
        direction *= (0.1 + (1.1 - edge) * bump);
        direction *= (0.4 + 0.6 * (1.0 - smoothstep(0.5, 1.0, edge)));
        direction += 0.18 * (smoothstep(0.1, 0.2, uv.y) * (1.0 - smoothstep(0.2, 0.4, uv.y)));
        direction += 0.03 * (smoothstep(0.1, 0.2, 1.0 - uv.y) * (1.0 - smoothstep(0.2, 0.4, 1.0 - uv.y)));
        direction *= (0.5 + 0.5 * pow(uy, 2.0));
        direction *= cycleWidth;
        direction -= t;

        float dispersion = clamp(1.0 - bump, 0.0, 1.0);
        float dRed = dispersion + 0.03 * bump * noise;
        dRed += 5.0 * (smoothstep(-0.1, 0.2, uv.y) * (1.0 - smoothstep(0.1, 0.5, uv.y)))
              * (smoothstep(0.4, 0.6, bump) * (1.0 - smoothstep(0.4, 1.0, bump)));
        dRed -= diagBLtoTR;
        float dBlue = dispersion * 1.3;
        dBlue += (smoothstep(0.0, 0.4, uv.y) * (1.0 - smoothstep(0.1, 0.8, uv.y)))
               * (smoothstep(0.4, 0.6, bump) * (1.0 - smoothstep(0.4, 0.8, bump)));
        dBlue -= 0.2 * edge;
        dRed *= u.shiftRed / 20.0;
        dBlue *= u.shiftBlue / 20.0;

        float blur = u.softness / 15.0;
        float3 w = float3(thin1 * cycleWidth, thin2 * cycleWidth, wide);
        w[1] -= 0.02 * smoothstep(0.0, 1.0, edge + bump);
        float sr = fract(direction + dRed);
        float sg = fract(direction);
        float sb = fract(direction - dBlue);
        float3 color = float3(colorChanges(color1.r, color2.r, sr, w, blur + fwidth(sr), bump),
                              colorChanges(color1.g, color2.g, sg, w, blur + fwidth(sg), bump),
                              colorChanges(color1.b, color2.b, sb, w, blur + fwidth(sb), bump));
        color *= opacity;
        color += 1.0 / 256.0 * (fract(sin(dot(0.014 * pos, float2(12.9898, 78.233))) * 43758.5453123) - 0.5);

        float a = mask * u.alpha;
        return float4(clamp(color, 0.0, 1.0) * a, a);
    }
    """
}
