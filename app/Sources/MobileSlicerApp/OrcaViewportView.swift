#if os(iOS)
import SwiftUI
import UIKit
@preconcurrency import OpenGLES
import EngineClient

// State shared by window placements. The bookkeeping lock never wraps GL calls.
final class ViewportCommandGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last: UUID?
    func claim(_ id: UUID) -> Bool {
        lock.withLock {
            guard last != id else { return false }
            last = id
            return true
        }
    }
}

/// Frame rate of the 3D view while it moves, for the optional display.
final class RenderStats: @unchecked Sendable {
    static let shared = RenderStats()
    private let lock = NSLock()
    private var last = 0.0
    private var intervals: [Double] = []
    private var drawing = 0.0

    func frame(began: Double, ended: Double) {
        lock.withLock {
            let gap = ended - last
            last = ended
            drawing = ended - began
            // A pause between two movements is not a slow frame.
            if gap > drawing + 0.1 { intervals.removeAll(); return }
            intervals.append(gap)
            if intervals.count > 30 { intervals.removeFirst() }
        }
    }

    var text: String {
        lock.withLock {
            guard !intervals.isEmpty else { return tr("Bildrate: bitte drehen") }
            let mean = intervals.reduce(0, +) / Double(intervals.count)
            return tr("\(Int((1 / max(mean, 0.001)).rounded())) Bilder/s · \(Int((drawing * 1000).rounded())) ms")
        }
    }
}

/// Dedizierter OpenGL-ES-3-Zeichenthread (analog GLSurfaceView auf Android).
/// Alle `orca_gl_*`- und `orca_vp_*`-Aufrufe laufen ausschließlich auf diesem Thread,
/// damit der Hauptthread niemals auf `core.mutex` blockiert (z. B. während `Host::ask`).
private final class OrcaRenderThread: @unchecked Sendable {
    // The core has one viewport for the whole process. When SwiftUI replaces the view,
    // the old thread must finish its frame before the new one creates GL objects.
    private static let coreAccess = NSLock()
    private static let ownerLock = NSLock()
    nonisolated(unsafe) private static var owner: UUID?
    private let identity = UUID()
    private let condition = NSCondition()
    private var jobs: [@Sendable () -> Void] = []
    private var stopped = false
    private var paused = false
    private var finishPending = false
    private var thread: Thread?

    private var context: EAGLContext?
    private weak var layer: CAEAGLLayer?
    private var framebuffer: GLuint = 0
    private var colorBuffer: GLuint = 0
    private var depthStencilBuffer: GLuint = 0
    private var drawableWidth: Int32 = 0
    private var drawableHeight: Int32 = 0
    private var targetWidth: Int32 = 0
    private var targetHeight: Int32 = 0
    private var uiScale: Float = 2.0
    private var glInitialized = false
    private var initialZoomDone = false
    private var isPreview = false
    private var previewPlate: Int32 = 0
    private var needsDraw = false
    private var sizeDirty = false
    /// The screen can take a new picture. Drawing more often only makes the device warm.
    private var screenReady = true
    /// The screen's clock runs only while something moves. `startClock` gets it going again.
    private var clockRuns = false
    private var idleRefreshes = 0
    var startClock: (@Sendable () -> Void)?

    func start(layer: CAEAGLLayer) {
        condition.lock()
        self.layer = layer
        if thread != nil {
            condition.unlock()
            return
        }
        let t = Thread { [self] in loop() }
        t.name = "MobileSlicer.gl"
        t.qualityOfService = .userInteractive
        thread = t
        Self.ownerLock.withLock { Self.owner = identity }
        condition.unlock()
        t.start()
    }

    /// Called at every refresh of the screen. Returns false once nothing has moved for a while.
    func screenRefreshed() -> Bool {
        condition.withLock {
            idleRefreshes = screenReady ? idleRefreshes + 1 : 0
            screenReady = true
            condition.signal()
            clockRuns = idleRefreshes < 30
            return clockRuns
        }
    }

    private func enqueue(_ job: @escaping @Sendable () -> Void) {
        condition.lock()
        if !stopped {
            jobs.append(job)
            condition.signal()
        }
        condition.unlock()
    }

    func updateSize(width: Int32, height: Int32, scale: Float, layer: CAEAGLLayer) {
        condition.lock()
        self.layer = layer
        let changed = (width != targetWidth || height != targetHeight || scale != uiScale)
        targetWidth = width
        targetHeight = height
        uiScale = scale
        if changed {
            sizeDirty = true
            needsDraw = true
        }
        condition.signal()
        condition.unlock()
    }

    func updateMode(preview: Bool, plate: Int32) {
        enqueue { [self] in
            let changed = (preview != isPreview || plate != previewPlate)
            isPreview = preview
            previewPlate = plate
            if changed, glInitialized {
                OrcaViewportBridge.setPreview(on: preview, plate: plate)
                // The preview draws only this plate, so it has to be in sight.
                if preview { OrcaViewportBridge.zoomTo("plate") }
            }
            requestRenderLocked()
        }
    }

    func requestRender() {
        condition.lock()
        needsDraw = true
        condition.signal()
        condition.unlock()
    }

    func pause() {
        condition.lock()
        defer { condition.unlock() }
        guard !paused, !stopped else { return }
        paused = true
        needsDraw = false
        finishPending = true
        condition.signal()
    }

    func resume() {
        condition.lock()
        paused = false
        sizeDirty = true
        needsDraw = true
        condition.signal()
        condition.unlock()
    }

    func shutdown() {
        condition.lock()
        stopped = true
        needsDraw = false
        jobs.removeAll()
        condition.signal()
        condition.unlock()
    }

    private var isDragging = false
    private var lastDrag: HandleDrag?

    func beginOneFinger(x: Double, y: Double, allowDrag: Bool) {
        enqueue { [self] in
            if allowDrag {
                isDragging = OrcaViewportBridge.dragStart(x: x, y: y)
                lastDrag = nil
            } else {
                isDragging = false
            }
            requestRenderLocked()
        }
    }

    func moveOneFinger(x: Double, y: Double, dx: Double, dy: Double) {
        enqueue { [self] in
            if isDragging {
                OrcaViewportBridge.dragMove(x: x, y: y)
                let drag = OrcaViewportBridge.dragValue()
                if drag != lastDrag {
                    lastDrag = drag
                    DispatchQueue.main.async { MainActor.assumeIsolated { DragReadout.shared.show(drag) } }
                }
            } else {
                OrcaViewportBridge.orbit(dx: dx, dy: dy)
            }
            requestRenderLocked()
        }
    }

    func endOneFinger(onDragFinished: (@Sendable (String?) -> Void)?) {
        enqueue { [self] in
            if isDragging {
                let result = OrcaViewportBridge.dragEnd()
                isDragging = false
                DispatchQueue.main.async { MainActor.assumeIsolated { DragReadout.shared.show(nil) } }
                if let onDragFinished {
                    DispatchQueue.main.async { onDragFinished(result) }
                }
            }
            requestRenderLocked()
        }
    }

    func perform(_ op: @escaping @Sendable () -> Void) {
        enqueue { [self] in
            op()
            requestRenderLocked()
        }
    }

    private func requestRenderLocked() {
        condition.lock()
        needsDraw = true
        condition.signal()
        condition.unlock()
    }

    private func loop() {
        defer {
            condition.lock()
            stopped = true
            jobs.removeAll()
            thread = nil
            condition.unlock()
        }
        while true {
            var batch: [@Sendable () -> Void] = []
            var doDraw = false
            var doResize = false
            var w: Int32 = 0, h: Int32 = 0, scale: Float = 2.0
            condition.lock()
            while !stopped && !finishPending && (paused || (jobs.isEmpty && !(needsDraw && screenReady))) {
                condition.wait()
            }
            let finish = finishPending
            finishPending = false
            if !paused && !jobs.isEmpty {
                batch = jobs
                jobs.removeAll(keepingCapacity: true)
            }
            if !stopped && !paused && needsDraw && screenReady {
                doDraw = true
                screenReady = false
                if !clockRuns {
                    clockRuns = true
                    idleRefreshes = 0
                    startClock?()
                }
                doResize = sizeDirty
                w = targetWidth
                h = targetHeight
                scale = uiScale
                needsDraw = false
                sizeDirty = false
            }
            condition.unlock()

            Self.coreAccess.lock()
            defer { Self.coreAccess.unlock() }
            if condition.withLock({ stopped }) || !Self.ownerLock.withLock({ Self.owner == identity }) {
                cleanupGL()
                return
            }
            autoreleasepool {
                if finish, let context, EAGLContext.setCurrent(context) { glFinish() }
                for (index, job) in batch.enumerated() {
                    // A previous job (or the other viewport) may have waited on
                    // the core across a pause. Preserve the order on resume.
                    let ready = condition.withLock {
                        if stopped { return false }
                        if !paused { return true }
                        jobs.insert(contentsOf: batch[index...], at: 0)
                        return false
                    }
                    guard ready else { break }
                    job()
                }
                // A gesture or mode switch can block on a core dialog. Recheck
                // after the batch before presenting a frame to a detached view.
                if doDraw && w > 1 && h > 1 && condition.withLock({ !paused && !stopped }) {
                    let began = CACurrentMediaTime()
                    let keepDrawing = renderFrame(width: w, height: h, scale: scale, resize: doResize)
                    RenderStats.shared.frame(began: began, ended: CACurrentMediaTime())
                    if keepDrawing { requestRenderLocked() }
                }
            }
        }
    }

    private func ensureContext(scale: Float) -> EAGLContext? {
        guard OrcaViewportBridge.isAvailable else { return nil }
        if context == nil {
            context = EAGLContext(api: .openGLES3)
        }
        guard let context, EAGLContext.setCurrent(context) else { return nil }
        if !glInitialized {
            OrcaViewportBridge.glCreated()
            OrcaViewportBridge.setUIScale(scale)
            OrcaViewportBridge.setPreview(on: isPreview, plate: previewPlate)
            glInitialized = true
        }
        return context
    }

    private func destroyBuffersLocked() {
        if colorBuffer != 0 { glDeleteRenderbuffers(1, &colorBuffer); colorBuffer = 0 }
        if depthStencilBuffer != 0 { glDeleteRenderbuffers(1, &depthStencilBuffer); depthStencilBuffer = 0 }
        if framebuffer != 0 { glDeleteFramebuffers(1, &framebuffer); framebuffer = 0 }
        drawableWidth = 0
        drawableHeight = 0
    }

    private func cleanupGL() {
        guard let context, EAGLContext.setCurrent(context) else {
            framebuffer = 0; colorBuffer = 0; depthStencilBuffer = 0
            return
        }
        glFinish()
        destroyBuffersLocked()
        EAGLContext.setCurrent(nil)
        self.context = nil
        glInitialized = false
        initialZoomDone = false
    }

    private func renderFrame(width: Int32, height: Int32, scale: Float, resize: Bool) -> Bool {
        guard let eaglLayer = condition.withLock({ layer }), let context = ensureContext(scale: scale) else { return false }
        if resize || framebuffer == 0 || drawableWidth != width || drawableHeight != height {
            destroyBuffersLocked()
            glGenFramebuffers(1, &framebuffer)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)

            glGenRenderbuffers(1, &colorBuffer)
            glBindRenderbuffer(GLenum(GL_RENDERBUFFER), colorBuffer)
            guard context.renderbufferStorage(Int(GL_RENDERBUFFER), from: eaglLayer) else {
                destroyBuffersLocked()
                return false
            }
            glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_RENDERBUFFER), colorBuffer)

            // 24 Bit Tiefe + 8 Bit Stencil (fuer Auswahlrahmen / Konturen im Kern)
            glGenRenderbuffers(1, &depthStencilBuffer)
            glBindRenderbuffer(GLenum(GL_RENDERBUFFER), depthStencilBuffer)
            glRenderbufferStorage(GLenum(GL_RENDERBUFFER), GLenum(GL_DEPTH24_STENCIL8), width, height)
            glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(GL_DEPTH_STENCIL_ATTACHMENT), GLenum(GL_RENDERBUFFER), depthStencilBuffer)

            let status = glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER))
            if status != GLenum(GL_FRAMEBUFFER_COMPLETE) {
                NSLog("[OrcaGL] Unvollstaendiger Framebuffer: 0x%x", status)
                destroyBuffersLocked()
                return false
            }

            drawableWidth = width
            drawableHeight = height
            OrcaViewportBridge.setUIScale(scale)
            OrcaViewportBridge.glResize(width: width, height: height)
        }

        if !initialZoomDone {
            OrcaViewportBridge.zoomTo("bed")
            initialZoomDone = true
        }

        guard condition.withLock({ !paused && !stopped }) else { return false }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), colorBuffer)
        let dirty = OrcaViewportBridge.glDraw()
        guard condition.withLock({ !paused && !stopped }) else { return false }
        // The core may bind its own renderbuffers; present needs ours.
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), colorBuffer)
        context.presentRenderbuffer(Int(GL_RENDERBUFFER))
        return dirty
    }
}

/// The value under the finger, and a tap in the hand at every quarter turn.
@MainActor @Observable
final class DragReadout {
    static let shared = DragReadout()
    private(set) var drag: HandleDrag?
    @ObservationIgnored private let feedback = UIImpactFeedbackGenerator(style: .medium)

    func show(_ new: HandleDrag?) {
        let before = drag
        drag = new
        guard let new else { return }
        guard let before else { feedback.prepare(); return }
        if let quarter = new.quarter, quarter != before.quarter {
            feedback.impactOccurred()
            feedback.prepare()
        }
    }
}

struct DragReadoutLabel: View {
    var body: some View {
        if let drag = DragReadout.shared.drag {
            Text(verbatim: drag.text(AppLanguage.current.locale)).font(.headline.monospacedDigit())
                .padding(.horizontal, 16).frame(minHeight: 40)
                .background(.regularMaterial, in: Capsule())
                .allowsHitTesting(false)
        }
    }
}

/// OpenGL-ES-3-Zeichenfläche auf Basis von `CAEAGLLayer` + eigenem `OrcaRenderThread`.
/// UIKit-Zugriffe bleiben auf dem Hauptthread; GL-/Kern-Aufrufe laufen nie auf dem Hauptthread.
final class OrcaGLView: UIView, UIGestureRecognizerDelegate {
    override class var layerClass: AnyClass { CAEAGLLayer.self }

    private var renderer = OrcaRenderThread()
    private var attached = false
    private var draggingObject = false
    private var lastPanPoint: CGPoint = .zero
    private var lastPinchScale: CGFloat = 1.0
    private var observers: [NSObjectProtocol] = []
    private var clock: CADisplayLink?

    var isPreview = false
    var previewPlate: Int32 = 0
    var onSelectionChanged: (@Sendable (String?) -> Void)?
    var onDragFinished: (@Sendable (String?) -> Void)?
    var allowObjectDrag = true
    var allowPick = true
    var painting = false

    private var eaglLayer: CAEAGLLayer { layer as! CAEAGLLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        isMultipleTouchEnabled = true
        eaglLayer.isOpaque = true
        eaglLayer.drawableProperties = [
            kEAGLDrawablePropertyRetainedBacking: false,
            kEAGLDrawablePropertyColorFormat: kEAGLColorFormatRGBA8
        ]
        contentScaleFactor = UIScreen.main.scale

        let oneFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerPan(_:)))
        oneFingerPan.minimumNumberOfTouches = 1
        oneFingerPan.maximumNumberOfTouches = 1
        addGestureRecognizer(oneFingerPan)

        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = self
        addGestureRecognizer(twoFingerPan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        // Hintergrund-Lebenszyklus: iOS beendet Apps, die im Hintergrund OpenGL nutzen.
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderer.pause() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderer.pause() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderer.resume() }
        })

    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, attached {
            renderer.shutdown()
            renderer = OrcaRenderThread()
            attached = false
            stopClock()
        } else if window != nil {
            attached = true
            if UIApplication.shared.applicationState != .active { renderer.pause() }
            if clock == nil {
                let link = CADisplayLink(target: self, selector: #selector(screenRefreshed(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
                link.isPaused = true
                link.add(to: .main, forMode: .common)
                clock = link
                renderer.startClock = { [weak self] in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.clock?.isPaused = false } }
                }
            }
            renderer.start(layer: eaglLayer)
            renderer.updateMode(preview: isPreview, plate: previewPlate)
            pushSize()
        }
    }

    @objc private func screenRefreshed(_ link: CADisplayLink) {
        if !renderer.screenRefreshed() { link.isPaused = true }
    }

    /// The clock holds on to this view, so it has to end with it.
    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? UIScreen.main.scale
        // Toolpaths are heavy to shade. Two pixels per point look the same here and are less than half of three.
        contentScaleFactor = isPreview ? min(2, scale) : scale
        pushSize()
    }

    private func pushSize() {
        let scale = contentScaleFactor
        let w = Int32(max(1, Int((bounds.width * scale).rounded())))
        let h = Int32(max(1, Int((bounds.height * scale).rounded())))
        renderer.updateSize(width: w, height: h, scale: Float(scale), layer: eaglLayer)
    }

    func updateMode(preview: Bool, plate: Int32) {
        if preview != isPreview { setNeedsLayout() }
        isPreview = preview
        previewPlate = plate
        if attached { renderer.updateMode(preview: preview, plate: plate) }
    }

    func setNeedsRender() {
        renderer.requestRender()
    }

    // Gleichzeitiges Verschieben (2 Finger) und Zoomen (Pinch) erlauben
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        let a = gestureRecognizer is UIPinchGestureRecognizer
        let b = otherGestureRecognizer is UIPinchGestureRecognizer
        let c = (gestureRecognizer as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2
        let d = (otherGestureRecognizer as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2
        return (a && d) || (b && c)
    }

    private func toPixels(_ p: CGPoint) -> (Double, Double) {
        let s = Double(contentScaleFactor)
        return (Double(p.x) * s, Double(p.y) * s)
    }

    @objc private func handleOneFingerPan(_ gr: UIPanGestureRecognizer) {
        guard OrcaViewportBridge.isAvailable else { return }
        let p = gr.location(in: self)
        let (px, py) = toPixels(p)
        let s = Double(contentScaleFactor)

        switch gr.state {
        case .began:
            lastPanPoint = p
            renderer.beginOneFinger(x: px, y: py, allowDrag: !isPreview && allowObjectDrag)
        case .changed:
            let dx = Double(p.x - lastPanPoint.x) * s
            let dy = Double(p.y - lastPanPoint.y) * s
            lastPanPoint = p
            renderer.moveOneFinger(x: px, y: py, dx: dx, dy: dy)
        case .ended, .cancelled, .failed:
            let cb = onDragFinished
            renderer.endOneFinger(onDragFinished: cb)
        default:
            break
        }
    }

    @objc private func handleTwoFingerPan(_ gr: UIPanGestureRecognizer) {
        guard OrcaViewportBridge.isAvailable else { return }
        let t = gr.translation(in: self)
        let s = Double(contentScaleFactor)
        let dx = Double(t.x) * s
        let dy = Double(t.y) * s
        gr.setTranslation(.zero, in: self)
        renderer.perform {
            OrcaViewportBridge.pan(dx: dx, dy: dy)
        }
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        guard OrcaViewportBridge.isAvailable else { return }
        if gr.state == .began {
            lastPinchScale = gr.scale
            return
        }
        let factor = Double(gr.scale / max(0.01, lastPinchScale))
        lastPinchScale = gr.scale
        let (px, py) = toPixels(gr.location(in: self))
        renderer.perform {
            OrcaViewportBridge.zoom(factor: factor, x: px, y: py)
        }
    }

    @objc private func handleTap(_ gr: UITapGestureRecognizer) {
        guard OrcaViewportBridge.isAvailable, !isPreview, allowPick else { return }
        let (px, py) = toPixels(gr.location(in: self))
        if painting {
            let finished = onDragFinished
            renderer.perform {
                guard OrcaViewportBridge.paintTap(x: px, y: py), let finished else { return }
                DispatchQueue.main.async { finished(nil) }
            }
            return
        }
        let callback = onSelectionChanged
        renderer.perform {
            let picked = OrcaViewportBridge.pick(x: px, y: py)
            if let callback {
                DispatchQueue.main.async { callback(picked) }
            }
        }
    }

    func submit(_ command: ViewportCommand, gate: ViewportCommandGate) {
        renderer.perform {
            guard gate.claim(command.id) else { return }
            switch command.action {
            case .orientation(let name): OrcaViewportBridge.setView(name)
            case .wholePlate: OrcaViewportBridge.zoomTo("bed")
            default:
                if let payload = try? command.action.previewJSON() {
                    OrcaViewportBridge.setPreviewOptions(json: payload)
                }
            }
        }
    }

    func stop() {
        renderer.shutdown()
        stopClock()
        let nc = NotificationCenter.default
        observers.forEach(nc.removeObserver)
        observers.removeAll()
    }
}

/// SwiftUI-Einbindung fuer `OrcaGLView`.
struct OrcaViewportView: UIViewRepresentable {
    var isPreview: Bool
    var plate: Int32
    var renderToken: Int
    var onSelectionChanged: (@Sendable (String?) -> Void)?
    var onDragFinished: (@Sendable (String?) -> Void)?
    var allowObjectDrag = true
    var allowPick = true
    var painting = false
    var command: ViewportCommand? = nil
    var commandGate: ViewportCommandGate? = nil

    func makeUIView(context: Context) -> OrcaGLView {
        let view = OrcaGLView(frame: .zero)
        view.onSelectionChanged = onSelectionChanged
        view.onDragFinished = onDragFinished
        view.updateMode(preview: isPreview, plate: plate)
        return view
    }

    func updateUIView(_ uiView: OrcaGLView, context: Context) {
        uiView.onSelectionChanged = onSelectionChanged
        uiView.onDragFinished = onDragFinished
        uiView.allowObjectDrag = allowObjectDrag
        uiView.allowPick = allowPick
        uiView.painting = painting
        uiView.updateMode(preview: isPreview, plate: plate)
        if let command, let commandGate { uiView.submit(command, gate: commandGate) }
        uiView.setNeedsRender()
    }

    static func dismantleUIView(_ uiView: OrcaGLView, coordinator: ()) { uiView.stop() }
}
#endif
