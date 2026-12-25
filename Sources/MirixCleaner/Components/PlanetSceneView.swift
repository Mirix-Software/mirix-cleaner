import SwiftUI
import SceneKit
import AppKit
import ImageIO
import simd

/// Thread-safe SceneKit render-loop motion controller driven directly by Metal/CVDisplayLink VSync.
/// Smoothly ramps angular speed between calm idle and fast scan rotation, and runs flick inertia
/// on the display refresh cadence (up to 120 Hz ProMotion) without main-thread Timer jitter.
private final class PlanetMotionController: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private weak var dragNode: SCNNode?
    private weak var planetNode: SCNNode?
    private weak var cloudNode: SCNNode?

    private var baseVelocity: Float = Float(2.0 * Double.pi / 48.0)
    private var fastVelocity: Float = Float(2.0 * Double.pi / 6.0)
    private var currentVelocity: Float = Float(2.0 * Double.pi / 48.0)
    private var isFastSpinning: Bool = false
    private var isDragging: Bool = false
    private var inertiaYaw: Float = 0
    private var inertiaPitch: Float = 0
    private var lastRenderTime: TimeInterval = 0
    private var onInertiaSettled: (@Sendable () -> Void)?

    var hasActiveInertia: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hypotf(inertiaYaw, inertiaPitch) > 0.02
    }

    func setOnInertiaSettled(_ handler: (@Sendable () -> Void)?) {
        lock.lock()
        onInertiaSettled = handler
        lock.unlock()
    }

    func configure(
        baseDuration: Double,
        fast: Bool,
        dragNode: SCNNode,
        planetNode: SCNNode,
        cloudNode: SCNNode?
    ) {
        let safeBase = max(baseDuration, 4.0)
        let baseVel = Float((2.0 * Double.pi) / safeBase)
        let fastVel = Float((2.0 * Double.pi) / max(4.5, safeBase * 0.16))

        lock.lock()
        self.dragNode = dragNode
        self.planetNode = planetNode
        self.cloudNode = cloudNode
        self.baseVelocity = baseVel
        self.fastVelocity = fastVel
        self.isFastSpinning = fast
        self.currentVelocity = fast ? fastVel : baseVel
        self.inertiaYaw = 0
        self.inertiaPitch = 0
        self.lastRenderTime = 0
        lock.unlock()
    }

    func setFastSpinning(_ fast: Bool) {
        lock.lock()
        isFastSpinning = fast
        lock.unlock()
    }

    func beginDrag() {
        lock.lock()
        isDragging = true
        inertiaYaw = 0
        inertiaPitch = 0
        lock.unlock()
    }

    func endDrag(yawVelocity: Float, pitchVelocity: Float) {
        lock.lock()
        isDragging = false
        inertiaYaw = yawVelocity
        inertiaPitch = pitchVelocity
        lastRenderTime = 0
        lock.unlock()
    }

    func cancelInteraction() {
        lock.lock()
        isDragging = false
        inertiaYaw = 0
        inertiaPitch = 0
        lock.unlock()
    }

    func resetClock() {
        lock.lock()
        lastRenderTime = 0
        lock.unlock()
    }

    func renderer(_ renderer: any SCNSceneRenderer, updateAtTime time: TimeInterval) {
        lock.lock()
        if isDragging {
            lastRenderTime = time
            lock.unlock()
            return
        }

        let dt: Float
        if lastRenderTime > 0 && time > lastRenderTime {
            dt = Float(min(max(time - lastRenderTime, 1.0 / 240.0), 0.2))
        } else {
            dt = 1.0 / 60.0
        }
        lastRenderTime = time

        // Smooth exponential speed ramp between idle and fast scan rotation (no jarring action resets)
        let targetVelocity = isFastSpinning ? fastVelocity : baseVelocity
        let blend = min(1.0, 1.0 - expf(-6.5 * dt))
        currentVelocity += (targetVelocity - currentVelocity) * blend

        let spinDelta = currentVelocity * dt
        let cloudDelta = spinDelta / 0.82

        var dYaw: Float = 0
        var dPitch: Float = 0
        var settledNow = false
        if hypotf(inertiaYaw, inertiaPitch) > 0.02 {
            dYaw = inertiaYaw * dt
            dPitch = inertiaPitch * dt
            let decay = powf(0.025, dt)
            inertiaYaw *= decay
            inertiaPitch *= decay
            if hypotf(inertiaYaw, inertiaPitch) <= 0.02 {
                inertiaYaw = 0
                inertiaPitch = 0
                settledNow = true
            }
        }

        let pNode = planetNode
        let cNode = cloudNode
        let dNode = dragNode
        let settledHandler = settledNow ? onInertiaSettled : nil
        lock.unlock()

        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        if let pNode {
            let qSpin = simd_quatf(angle: spinDelta, axis: SIMD3<Float>(0, 1, 0))
            pNode.simdOrientation = simd_normalize(qSpin * pNode.simdOrientation)
        }
        if let cNode {
            let qCloud = simd_quatf(angle: cloudDelta, axis: SIMD3<Float>(0, 1, 0))
            cNode.simdOrientation = simd_normalize(qCloud * cNode.simdOrientation)
        }
        if (dYaw != 0 || dPitch != 0), let dNode {
            let qYaw = simd_quatf(angle: dYaw, axis: SIMD3<Float>(0, 1, 0))
            let qPitch = simd_quatf(angle: dPitch, axis: SIMD3<Float>(1, 0, 0))
            dNode.simdOrientation = simd_normalize(qYaw * qPitch * dNode.simdOrientation)
        }
        SCNTransaction.commit()

        if let settledHandler {
            DispatchQueue.main.async(execute: settledHandler)
        }
    }
}

/// Custom SCNView enabling silky 3D quaternion trackball rotation with display-synced inertia,
/// circular hit-testing, open/closed hand cursor feedback, and adaptive refresh scaling (up to 120 FPS
/// during scan/drag/inertia, 24/30 FPS calm active, 8 FPS visible inactive, paused when hidden/occluded).
private final class InteractivePlanetSCNView: SCNView {
    let motionController = PlanetMotionController()
    var isCompactPlanet: Bool = false

    var interactiveDrag: Bool = true {
        didSet {
            if oldValue != interactiveDrag {
                if !interactiveDrag {
                    cancelInteraction()
                }
                updateTrackingAreas()
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    var isFastSpinning: Bool = false {
        didSet {
            if oldValue != isFastSpinning {
                motionController.setFastSpinning(isFastSpinning)
                updateRenderCadence()
            }
        }
    }

    weak var dragNode: SCNNode?
    weak var ornament: Ornament?

    private var isDragging = false
    private var dragStart: CGFloat = 0
    private var isHoveringPlanet = false
    private var lastPoint: NSPoint = .zero
    private var lastTime: TimeInterval = 0
    private var velocityYaw: Float = 0
    private var velocityPitch: Float = 0
    private var trackingArea: NSTrackingArea?
    private var windowObservers: [NSObjectProtocol] = []
    private var lastLayoutSize: CGSize = .zero

    override var mouseDownCanMoveWindow: Bool {
        !interactiveDrag
    }

    func attachMotionDelegate() {
        delegate = motionController
        motionController.setOnInertiaSettled { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateRenderCadence()
            }
        }
    }

    override func layout() {
        super.layout()
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            updateRenderCadence()
        }
    }

    func updateRenderCadence() {
        guard let window else {
            isPlaying = false
            rendersContinuously = false
            motionController.resetClock()
            return
        }

        let isVisible = window.occlusionState.contains(.visible)
            && !window.isMiniaturized
            && !isHiddenOrHasHiddenAncestor

        if !isVisible {
            isPlaying = false
            rendersContinuously = false
            motionController.resetClock()
            return
        }

        let highMotion = isFastSpinning || isDragging || motionController.hasActiveInertia
        let targetFPS: Int
        if highMotion {
            targetFPS = max(60, min(120, window.screen?.maximumFramesPerSecond ?? 60))
        } else if NSApp.isActive && (window.isKeyWindow || window.isMainWindow) {
            let minDimension = min(bounds.width, bounds.height)
            let isSmall = minDimension > 0 ? minDimension <= 130 : isCompactPlanet
            targetFPS = isSmall ? 24 : 30
        } else {
            targetFPS = 8
        }

        if preferredFramesPerSecond != targetFPS {
            preferredFramesPerSecond = targetFPS
        }
        if !rendersContinuously {
            rendersContinuously = true
        }
        if !isPlaying {
            motionController.resetClock()
            isPlaying = true
        }
    }

    private func isInsidePlanet(_ localPoint: NSPoint) -> Bool {
        // Matches visible sphere + generous rim grab halo (same grab area as Mole)
        let r = min(bounds.width, bounds.height) * 0.5
        guard r > 0 else { return false }
        let dx = localPoint.x - bounds.midX
        let dy = localPoint.y - bounds.midY
        return (dx * dx + dy * dy) <= (r * r)
    }

    private func isTopmostTarget(at windowPoint: NSPoint) -> Bool {
        guard !isHiddenOrHasHiddenAncestor, let contentView = window?.contentView else { return false }
        // NSView.hitTest expects coordinates in contentView's superview (NSThemeFrame, non-flipped),
        // not in contentView itself (NSHostingView is flipped, which would double-flip Y).
        let superviewPoint = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
        return contentView.hitTest(superviewPoint) === self
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        removeWindowObservers()
        if newWindow == nil {
            cancelInteraction(updateCadence: false)
            isPlaying = false
            rendersContinuously = false
            motionController.resetClock()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        guard let window else {
            isPlaying = false
            rendersContinuously = false
            motionController.resetClock()
            return
        }
        let nc = NotificationCenter.default
        windowObservers = [
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.updateRenderCadence()
            },
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.cancelInteraction(updateCadence: false)
                self?.updateRenderCadence()
            },
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.updateRenderCadence()
            },
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.cancelInteraction(updateCadence: false)
                self?.updateRenderCadence()
            },
            nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                self?.updateRenderCadence()
            },
            nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                self?.updateRenderCadence()
            },
            nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self] _ in
                self?.updateRenderCadence()
            },
            nc.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                self?.updateRenderCadence()
            }
        ]
        updateRenderCadence()
        DispatchQueue.main.async { [weak self] in
            self?.updateRenderCadence()
        }
    }

    private func removeWindowObservers() {
        let nc = NotificationCenter.default
        for token in windowObservers {
            nc.removeObserver(token)
        }
        windowObservers.removeAll()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Strip any SCNView-owned tracking areas so non-draggable moons never steal parent button cursors.
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        trackingArea = nil

        guard interactiveDrag else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        // Cursor is managed smoothly per-circle in cursorUpdate/mouseMoved (or by parent SwiftUI button when !interactiveDrag).
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactiveDrag, !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(point, from: superview)
        return isInsidePlanet(local) ? self : nil
    }

    private func updateHoverCursor(for event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let shouldHover = isInsidePlanet(pt) && isTopmostTarget(at: event.locationInWindow)
        if shouldHover {
            isHoveringPlanet = true
            NSCursor.openHand.set()
        } else if isHoveringPlanet {
            isHoveringPlanet = false
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard interactiveDrag else { return }
        if isDragging {
            NSCursor.closedHand.set()
            return
        }
        updateHoverCursor(for: event)
    }

    override func mouseEntered(with event: NSEvent) {
        guard interactiveDrag, !isDragging else { return }
        updateHoverCursor(for: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard interactiveDrag, !isDragging else { return }
        updateHoverCursor(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard interactiveDrag, !isDragging else { return }
        if isHoveringPlanet {
            isHoveringPlanet = false
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard interactiveDrag, isTopmostTarget(at: event.locationInWindow) else {
            super.mouseDown(with: event)
            return
        }
        isDragging = true
        isHoveringPlanet = true
        lastPoint = convert(event.locationInWindow, from: nil)
        lastTime = event.timestamp
        velocityYaw = 0
        velocityPitch = 0
        dragStart = event.locationInWindow.x
        motionController.beginDrag()
        updateRenderCadence()
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard interactiveDrag, isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let dx = Float(pt.x - lastPoint.x)
        let dy = Float(pt.y - lastPoint.y)
        let dt = max(Float(event.timestamp - lastTime), 0.004)

        // ~1:1 surface tracking matched to visible sphere radius (0.433 * size)
        let scale: Float = Float(2.05 / max(min(bounds.width, bounds.height), 48.0))
        let dYaw = dx * scale
        let dPitch = -dy * scale

        applyIncrementalRotation(yaw: dYaw, pitch: dPitch)

        // Smooth instantaneous angular velocity (rad/sec) for weighted flick inertia
        let instYaw = max(-12.0, min(12.0, dYaw / dt))
        let instPitch = max(-12.0, min(12.0, dPitch / dt))
        velocityYaw = velocityYaw * 0.40 + instYaw * 0.60
        velocityPitch = velocityPitch * 0.40 + instPitch * 0.60
        ornament?.pull(by: event.locationInWindow.x - dragStart)

        lastPoint = pt
        lastTime = event.timestamp
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        ornament?.release()

        if interactiveDrag && isTopmostTarget(at: event.locationInWindow) && isInsidePlanet(convert(event.locationInWindow, from: nil)) {
            isHoveringPlanet = true
            NSCursor.openHand.set()
        } else {
            isHoveringPlanet = false
            NSCursor.arrow.set()
        }

        // If cursor paused right before release or drag disabled, damp residual velocity
        let releaseDelay = event.timestamp - lastTime
        if !interactiveDrag || releaseDelay > 0.085 || hypot(velocityYaw, velocityPitch) <= 0.12 {
            velocityYaw = 0
            velocityPitch = 0
        }

        motionController.endDrag(yawVelocity: velocityYaw, pitchVelocity: velocityPitch)
        updateRenderCadence()
    }

    private func applyIncrementalRotation(yaw: Float, pitch: Float) {
        guard let node = dragNode else { return }
        let qYaw = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qPitch = simd_quatf(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        node.simdOrientation = simd_normalize(qYaw * qPitch * node.simdOrientation)
        SCNTransaction.commit()
    }

    func cancelInteraction(updateCadence: Bool = true) {
        let ownedCursor = isDragging || isHoveringPlanet
        if isDragging { ornament?.release() }
        isDragging = false
        isHoveringPlanet = false
        velocityYaw = 0
        velocityPitch = 0
        motionController.cancelInteraction()
        if updateCadence {
            updateRenderCadence()
        }
        if ownedCursor {
            NSCursor.arrow.set()
        }
    }

    func teardown() {
        removeWindowObservers()
        motionController.setOnInertiaSettled(nil)
        motionController.cancelInteraction()
        stop(nil)
        isPlaying = false
        rendersContinuously = false
        pointOfView = nil
        delegate = nil
        scene = nil
    }

    deinit {
        removeWindowObservers()
        motionController.setOnInertiaSettled(nil)
    }
}

/// Hardware-accelerated 3D rotating planet rendered in SceneKit with real equirectangular maps,
/// atmospheric lighting, Earth cloud layer, Sun solar glow, and silky ProMotion 3D trackball spin.
struct PlanetSceneView: NSViewRepresentable {
    let planet: PlanetKind
    var isFastSpinning: Bool = false
    var interactiveDrag: Bool = true
    var compactRender: Bool? = nil

    final class Coordinator {
        var currentPlanet: PlanetKind?
        var isCompact: Bool = false
        var dragNode: SCNNode?
        var planetNode: SCNNode?
        var cloudNode: SCNNode?
        var isFast: Bool = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> SCNView {
        let isCompact = resolvedIsCompact(for: planet)
        let view = InteractivePlanetSCNView(frame: .zero)
        view.isCompactPlanet = isCompact
        view.interactiveDrag = interactiveDrag
        view.isFastSpinning = isFastSpinning
        view.backgroundColor = .clear
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.antialiasingMode = isCompact ? .none : .multisampling2X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.rendersContinuously = false
        view.isPlaying = false
        view.attachMotionDelegate()

        buildScene(for: planet, isCompact: isCompact, in: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        guard let interactiveView = nsView as? InteractivePlanetSCNView else { return }
        interactiveView.interactiveDrag = interactiveDrag
        interactiveView.ornament = context.environment.ornament
        let isCompact = resolvedIsCompact(for: planet, bounds: interactiveView.bounds.size)
        if context.coordinator.currentPlanet != planet || context.coordinator.isCompact != isCompact {
            interactiveView.cancelInteraction()
            buildScene(for: planet, isCompact: isCompact, in: interactiveView, coordinator: context.coordinator)
        }
        if context.coordinator.isFast != isFastSpinning {
            context.coordinator.isFast = isFastSpinning
            interactiveView.isFastSpinning = isFastSpinning
        }
    }

    static func dismantleNSView(_ nsView: SCNView, coordinator: Coordinator) {
        if let interactiveView = nsView as? InteractivePlanetSCNView {
            interactiveView.teardown()
        } else {
            nsView.delegate = nil
            nsView.scene = nil
        }
    }

    private func resolvedIsCompact(for planet: PlanetKind, bounds: CGSize = .zero) -> Bool {
        if let compactRender {
            return compactRender
        }
        let maxSide = max(bounds.width, bounds.height)
        if maxSide > 0 && maxSide <= 130 {
            return true
        }
        return Self.isCompactPlanet(planet)
    }

    private static func isCompactPlanet(_ planet: PlanetKind) -> Bool {
        switch planet {
        case .moon, .sun, .jupiter:
            return true
        case .earth, .mars, .mercury:
            return false
        }
    }

    private func buildScene(for planet: PlanetKind, isCompact: Bool, in view: InteractivePlanetSCNView, coordinator: Coordinator) {
        view.isCompactPlanet = isCompact
        view.antialiasingMode = isCompact ? .none : .multisampling2X

        let scene = SCNScene()
        scene.background.contents = NSColor.clear

        // Camera
        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 32
        camera.zNear = 0.1
        camera.zFar = 100
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, 4.15)
        scene.rootNode.addChildNode(cameraNode)

        // Interactive user drag root node (quaternion world-space trackball)
        let dragNode = SCNNode()
        scene.rootNode.addChildNode(dragNode)

        // Container node with axial tilt
        let tiltNode = SCNNode()
        tiltNode.eulerAngles = SCNVector3(
            CGFloat(planet == .earth ? 0.18 : 0.08),
            0,
            CGFloat(-planet.axialTiltDegrees * .pi / 180.0 * 0.65)
        )
        dragNode.addChildNode(tiltNode)

        // Primary planet sphere (48 segments for compact planets, 64 for hero planets)
        let sphere = SCNSphere(radius: 1.0)
        sphere.segmentCount = isCompact ? 48 : 64

        let material = SCNMaterial()
        material.lightingModel = planet == .sun ? .constant : .blinn

        let maxWidth = isCompact ? 512 : 1024
        let texImage = Self.loadScaledTexture(named: planet.textureFilename, maxWidth: maxWidth)
        if let texImage {
            material.diffuse.contents = texImage
            if planet == .sun {
                material.emission.contents = texImage
                material.emission.intensity = 1.15
            } else if planet == .mercury || planet == .moon {
                material.normal.contents = texImage
                material.normal.intensity = 0.50
                material.specular.contents = NSColor(white: 0.08, alpha: 1)
                material.shininess = 0.08
            } else if planet == .earth {
                material.specular.contents = NSColor(srgbRed: 0.25, green: 0.42, blue: 0.65, alpha: 1.0)
                material.shininess = 0.22
                material.emission.contents = texImage
                material.emission.intensity = 0.22
            } else if planet == .mars {
                material.specular.contents = NSColor(white: 0.08, alpha: 1)
                material.shininess = 0.08
                material.emission.contents = texImage
                material.emission.intensity = 0.14
            } else if planet == .jupiter {
                material.specular.contents = NSColor(white: 0.06, alpha: 1)
                material.shininess = 0.06
                material.emission.contents = texImage
                material.emission.intensity = 0.16
            }
        } else {
            material.diffuse.contents = fallbackColor(for: planet)
        }

        sphere.materials = [material]
        let planetNode = SCNNode(geometry: sphere)
        // Start Earth facing Americas/Atlantic with vivid blue ocean & green continents
        if planet == .earth {
            planetNode.simdOrientation = simd_quatf(angle: -0.55, axis: SIMD3<Float>(0, 1, 0))
        }
        tiltNode.addChildNode(planetNode)

        // Crisp alpha-masked cloud layer for Earth (pure white clouds with luminance alpha -> zero dark rim!)
        var cloudNode: SCNNode?
        if planet == .earth, let cloudsImg = Self.loadCloudAlphaTexture(maxWidth: maxWidth) {
            let cloudSphere = SCNSphere(radius: 1.004)
            cloudSphere.segmentCount = isCompact ? 48 : 64
            let cloudMat = SCNMaterial()
            cloudMat.diffuse.contents = cloudsImg
            cloudMat.blendMode = .alpha
            cloudMat.transparency = 0.48
            cloudMat.writesToDepthBuffer = false
            cloudMat.lightingModel = .constant
            cloudSphere.materials = [cloudMat]
            let node = SCNNode(geometry: cloudSphere)
            node.renderingOrder = 1
            tiltNode.addChildNode(node)
            cloudNode = node
        }

        // Clean studio lighting for luminous, vivid planetary shading
        if planet != .sun {
            let keyLightNode = SCNNode()
            let keyLight = SCNLight()
            keyLight.type = .directional
            keyLight.intensity = planet == .earth ? 1150 : 1200
            keyLight.color = NSColor(white: 1.0, alpha: 1.0)
            keyLightNode.light = keyLight
            keyLightNode.eulerAngles = SCNVector3(-0.28, -0.45, 0)
            scene.rootNode.addChildNode(keyLightNode)

            let fillLightNode = SCNNode()
            let fillLight = SCNLight()
            fillLight.type = .directional
            fillLight.intensity = 420
            fillLight.color = rimTint(for: planet)
            fillLightNode.light = fillLight
            fillLightNode.eulerAngles = SCNVector3(0.35, 2.0, 0)
            scene.rootNode.addChildNode(fillLightNode)

            let ambientNode = SCNNode()
            let ambient = SCNLight()
            ambient.type = .ambient
            ambient.intensity = planet == .earth ? 640 : 420
            ambient.color = NSColor(white: 0.96, alpha: 1.0)
            ambientNode.light = ambient
            scene.rootNode.addChildNode(ambientNode)
        }

        coordinator.currentPlanet = planet
        coordinator.isCompact = isCompact
        coordinator.dragNode = dragNode
        coordinator.planetNode = planetNode
        coordinator.cloudNode = cloudNode
        coordinator.isFast = isFastSpinning

        view.dragNode = dragNode
        view.motionController.configure(
            baseDuration: planet.rotationDuration,
            fast: isFastSpinning,
            dragNode: dragNode,
            planetNode: planetNode,
            cloudNode: cloudNode
        )
        view.isFastSpinning = isFastSpinning
        view.scene = scene
        view.updateRenderCadence()
    }

    private static let textureCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 8
        return cache
    }()

    private static func textureURL(named name: String) -> URL? {
        var bundles: [Bundle] = [Bundle.main]
        #if SWIFT_PACKAGE
        bundles.append(Bundle.module)
        #endif
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: "jpg", subdirectory: "Textures") {
                return url
            }
            if let url = bundle.url(forResource: name, withExtension: "jpg") {
                return url
            }
        }
        return nil
    }

    private static func decodeScaledCGImage(named name: String, maxWidth: Int) -> CGImage? {
        guard let url = textureURL(named: name) else {
            return nil
        }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxWidth,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }

    private static func loadScaledTexture(named name: String, maxWidth: Int) -> CGImage? {
        let key = "\(name)_\(maxWidth)" as NSString
        if let cached = textureCache.object(forKey: key) {
            return cached
        }
        guard let image = decodeScaledCGImage(named: name, maxWidth: maxWidth) else {
            return nil
        }
        textureCache.setObject(image, forKey: key)
        return image
    }

    private static func loadCloudAlphaTexture(maxWidth: Int = 1024) -> CGImage? {
        let key = "earth_clouds_alpha_\(maxWidth)" as NSString
        if let cached = textureCache.object(forKey: key) {
            return cached
        }
        guard let image = makeCloudAlphaTexture(maxWidth: maxWidth) else {
            return nil
        }
        textureCache.setObject(image, forKey: key)
        return image
    }

    /// Converts grayscale JPEG earth_clouds into a downsampled premultiplied white-RGB + luminance-alpha
    /// CGImage using CoreGraphics-owned buffers (no dangling stack/array pointers) so cloudless areas have
    /// alpha == 0 and never leave a black outline outside Earth's silhouette.
    private static func makeCloudAlphaTexture(maxWidth: Int) -> CGImage? {
        guard let cg = decodeScaledCGImage(named: "earth_clouds", maxWidth: maxWidth) else {
            return nil
        }
        let w = cg.width
        let h = cg.height
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let grayCtx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let grayRaw = grayCtx.data else {
            return nil
        }
        grayCtx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        let rgbaSpace = CGColorSpaceCreateDeviceRGB()
        guard let rgbaCtx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: rgbaSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let rgbaRaw = rgbaCtx.data else {
            return nil
        }

        let grayPtr = grayRaw.assumingMemoryBound(to: UInt8.self)
        let rgbaPtr = rgbaRaw.assumingMemoryBound(to: UInt8.self)
        let grayRowBytes = grayCtx.bytesPerRow
        let rgbaRowBytes = rgbaCtx.bytesPerRow
        for y in 0..<h {
            let grayRow = y * grayRowBytes
            let rgbaRow = y * rgbaRowBytes
            for x in 0..<w {
                let v = grayPtr[grayRow + x]
                let a: UInt8 = v < 14 ? 0 : v
                let off = rgbaRow + x * 4
                rgbaPtr[off] = a
                rgbaPtr[off + 1] = a
                rgbaPtr[off + 2] = a
                rgbaPtr[off + 3] = a
            }
        }

        return rgbaCtx.makeImage()
    }

    private func fallbackColor(for planet: PlanetKind) -> NSColor {
        switch planet {
        case .earth: return NSColor(srgbRed: 0.22, green: 0.45, blue: 0.85, alpha: 1)
        case .moon: return NSColor(srgbRed: 0.72, green: 0.72, blue: 0.74, alpha: 1)
        case .mars: return NSColor(srgbRed: 0.75, green: 0.34, blue: 0.22, alpha: 1)
        case .mercury: return NSColor(srgbRed: 0.62, green: 0.62, blue: 0.64, alpha: 1)
        case .jupiter: return NSColor(srgbRed: 0.80, green: 0.66, blue: 0.52, alpha: 1)
        case .sun: return NSColor(srgbRed: 0.96, green: 0.72, blue: 0.24, alpha: 1)
        }
    }

    private func rimTint(for planet: PlanetKind) -> NSColor {
        switch planet {
        case .earth: return NSColor(srgbRed: 0.48, green: 0.74, blue: 1.0, alpha: 1)
        case .mars: return NSColor(srgbRed: 0.95, green: 0.56, blue: 0.40, alpha: 1)
        case .jupiter: return NSColor(srgbRed: 0.95, green: 0.82, blue: 0.65, alpha: 1)
        default: return NSColor(white: 0.85, alpha: 1)
        }
    }
}

/// Decorative planet wrapper with subtle atmospheric aura, zero-copy static backdrop shadow,
/// and optional scanning pulse ring (keeps SCNView free of per-frame offscreen shadow/mask passes).
struct CelestialPlanetView: View {
    let planet: PlanetKind
    var size: CGFloat = 210
    var isScanning: Bool = false
    var interactiveDrag: Bool = true

    @State private var pulseScale: CGFloat = 0.96
    @State private var pulseOpacity: Double = 0.35

    var body: some View {
        ZStack {
            // Static soft drop shadow behind the sphere (avoids CoreAnimation offscreen blur on live Metal SCNView)
            Circle()
                .fill(planet == .sun ? auraColor.opacity(0.32) : Color.black.opacity(0.32))
                .frame(width: size * 0.82, height: size * 0.82)
                .blur(radius: planet == .sun ? 16 : 12)
                .offset(y: 2)
                .allowsHitTesting(false)

            // Very subtle ambient aura (only prominent on Sun or while scanning)
            if planet == .sun || isScanning {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [auraColor.opacity(isScanning ? 0.28 : 0.22), auraColor.opacity(0.0)],
                            center: .center,
                            startRadius: size * 0.36,
                            endRadius: size * 0.62
                        )
                    )
                    .frame(width: size * 1.24, height: size * 1.24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if isScanning {
                Circle()
                    .strokeBorder(auraColor.opacity(pulseOpacity), lineWidth: 1.5)
                    .frame(width: size * 1.14, height: size * 1.14)
                    .scaleEffect(pulseScale)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
                            pulseScale = 1.08
                            pulseOpacity = 0.08
                        }
                    }
                    .onDisappear {
                        pulseScale = 0.96
                        pulseOpacity = 0.35
                    }
            }

            PlanetSceneView(
                planet: planet,
                isFastSpinning: isScanning,
                interactiveDrag: interactiveDrag,
                compactRender: size <= 130 ? true : nil
            )
                .frame(width: size, height: size)
                .keepsWindowStill(interactiveDrag)
        }
        .animation(.easeInOut(duration: 0.35), value: isScanning)
        .frame(width: size, height: size)
    }

    private var auraColor: Color {
        switch planet {
        case .earth: return Color(hex: 0x5B92F0)
        case .moon: return Color(hex: 0xB6C2D4)
        case .mars: return Color(hex: 0xD96B4B)
        case .mercury: return Color(hex: 0xB8B8B8)
        case .jupiter: return Color(hex: 0xD9A973)
        case .sun: return Color(hex: 0xF5AE34)
        }
    }
}
