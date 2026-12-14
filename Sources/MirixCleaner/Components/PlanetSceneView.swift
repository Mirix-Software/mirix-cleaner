import SwiftUI
import SceneKit
import AppKit
import simd

/// Custom SCNView enabling smooth 3D quaternion trackball rotation with physical momentum/inertia,
/// circular hit-testing, open/closed hand cursor feedback, and automatic 60fps <-> 30fps power scaling.
private final class InteractivePlanetSCNView: SCNView {
    var interactiveDrag: Bool = true {
        didSet {
            if oldValue != interactiveDrag {
                updateTrackingAreas()
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    weak var dragNode: SCNNode?
    weak var planetNode: SCNNode?
    weak var cloudNode: SCNNode?

    private var isDragging = false
    private var lastPoint: NSPoint = .zero
    private var lastTime: TimeInterval = 0
    private var velocityYaw: Float = 0
    private var velocityPitch: Float = 0
    private var inertiaTimer: Timer?
    private var lastInertiaTick: TimeInterval = 0
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool {
        !interactiveDrag
    }

    private func isInsidePlanet(_ localPoint: NSPoint) -> Bool {
        // Sphere visual radius at fov=32°, z=4.15 is ~0.433 * minSide; use 0.45 for comfortable rim grab
        let r = min(bounds.width, bounds.height) * 0.45
        let dx = localPoint.x - bounds.midX
        let dy = localPoint.y - bounds.midY
        return (dx * dx + dy * dy) <= (r * r)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !interactiveDrag {
            for area in trackingAreas {
                removeTrackingArea(area)
            }
            trackingArea = nil
            return
        }
        if let existing = trackingArea {
            removeTrackingArea(existing)
            trackingArea = nil
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        guard interactiveDrag else { return }
        super.resetCursorRects()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard interactiveDrag else { return nil }
        let local = convert(point, from: superview)
        return isInsidePlanet(local) ? self : nil
    }

    override func cursorUpdate(with event: NSEvent) {
        guard interactiveDrag else { return }
        if isDragging {
            NSCursor.closedHand.set()
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        if isInsidePlanet(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard interactiveDrag, !isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if isInsidePlanet(pt) {
            NSCursor.openHand.set()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard interactiveDrag, !isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if isInsidePlanet(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard interactiveDrag, !isDragging else { return }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard interactiveDrag else {
            super.mouseDown(with: event)
            return
        }
        stopInertia()
        isDragging = true
        lastPoint = convert(event.locationInWindow, from: nil)
        lastTime = event.timestamp
        velocityYaw = 0
        velocityPitch = 0
        preferredFramesPerSecond = 60
        planetNode?.isPaused = true
        cloudNode?.isPaused = true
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

        lastPoint = pt
        lastTime = event.timestamp
    }

    override func mouseUp(with event: NSEvent) {
        guard interactiveDrag, isDragging else { return }
        isDragging = false
        planetNode?.isPaused = false
        cloudNode?.isPaused = false

        let pt = convert(event.locationInWindow, from: nil)
        if isInsidePlanet(pt) {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }

        // If cursor paused right before release, damp residual velocity
        let releaseDelay = event.timestamp - lastTime
        if releaseDelay > 0.085 {
            velocityYaw = 0
            velocityPitch = 0
        }

        if hypot(velocityYaw, velocityPitch) > 0.12 {
            startInertia()
        } else {
            preferredFramesPerSecond = 30
        }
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

    private func startInertia() {
        stopInertia()
        lastInertiaTick = CACurrentMediaTime()
        preferredFramesPerSecond = 60
        inertiaTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = CACurrentMediaTime()
            let dt = Float(min(max(now - self.lastInertiaTick, 0.001), 0.05))
            self.lastInertiaTick = now

            self.applyIncrementalRotation(yaw: self.velocityYaw * dt, pitch: self.velocityPitch * dt)

            // Weighted exponential damping matching Mole's smooth glide
            let decay = powf(0.025, dt)
            self.velocityYaw *= decay
            self.velocityPitch *= decay

            if hypot(self.velocityYaw, self.velocityPitch) < 0.02 {
                self.stopInertia()
                self.preferredFramesPerSecond = 30
            }
        }
    }

    func stopInertia() {
        inertiaTimer?.invalidate()
        inertiaTimer = nil
    }

    deinit {
        inertiaTimer?.invalidate()
    }
}

/// Hardware-accelerated 3D rotating planet rendered in SceneKit with real equirectangular maps,
/// atmospheric lighting, Earth cloud layer, Sun solar glow, and interactive 3D trackball spin.
struct PlanetSceneView: NSViewRepresentable {
    let planet: PlanetKind
    var isFastSpinning: Bool = false
    var interactiveDrag: Bool = true

    final class Coordinator {
        var currentPlanet: PlanetKind?
        var dragNode: SCNNode?
        var planetNode: SCNNode?
        var cloudNode: SCNNode?
        var isFast: Bool = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> SCNView {
        let view = InteractivePlanetSCNView(frame: .zero)
        view.interactiveDrag = interactiveDrag
        view.backgroundColor = .clear
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.rendersContinuously = false
        view.preferredFramesPerSecond = 30

        buildScene(for: planet, in: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        if let interactiveView = nsView as? InteractivePlanetSCNView {
            interactiveView.interactiveDrag = interactiveDrag
            if context.coordinator.currentPlanet != planet {
                interactiveView.stopInertia()
                buildScene(for: planet, in: interactiveView, coordinator: context.coordinator)
            }
        }
        if context.coordinator.isFast != isFastSpinning {
            context.coordinator.isFast = isFastSpinning
            updateRotationSpeed(planet: planet, fast: isFastSpinning, coordinator: context.coordinator)
        }
    }

    private func buildScene(for planet: PlanetKind, in view: InteractivePlanetSCNView, coordinator: Coordinator) {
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

        // Primary planet sphere
        let sphere = SCNSphere(radius: 1.0)
        sphere.segmentCount = 96

        let material = SCNMaterial()
        material.lightingModel = planet == .sun ? .constant : .blinn

        let texImage = loadTexture(named: planet.textureFilename)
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
            planetNode.eulerAngles.y = -0.55
        }
        tiltNode.addChildNode(planetNode)

        // Crisp alpha-masked cloud layer for Earth (pure white clouds with luminance alpha -> zero dark rim!)
        var cloudNode: SCNNode?
        if planet == .earth, let cloudsImg = loadCloudAlphaTexture() {
            let cloudSphere = SCNSphere(radius: 1.004)
            cloudSphere.segmentCount = 96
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
        coordinator.dragNode = dragNode
        coordinator.planetNode = planetNode
        coordinator.cloudNode = cloudNode
        coordinator.isFast = isFastSpinning

        view.dragNode = dragNode
        view.planetNode = planetNode
        view.cloudNode = cloudNode

        updateRotationSpeed(planet: planet, fast: isFastSpinning, coordinator: coordinator)
        view.scene = scene
    }

    private func updateRotationSpeed(planet: PlanetKind, fast: Bool, coordinator: Coordinator) {
        let baseDuration = planet.rotationDuration
        let duration = fast ? max(4.5, baseDuration * 0.16) : baseDuration

        if let pNode = coordinator.planetNode {
            pNode.removeAction(forKey: "spin")
            let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: duration))
            pNode.runAction(spin, forKey: "spin")
        }
        if let cNode = coordinator.cloudNode {
            cNode.removeAction(forKey: "spin")
            let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: .pi * 2, z: 0, duration: duration * 0.82))
            cNode.runAction(spin, forKey: "spin")
        }
    }

    private func loadTexture(named name: String) -> NSImage? {
        if let img = ResourceLoader.image(named: name, ext: "jpg", subdirectory: "Textures") {
            return img
        }
        return ResourceLoader.image(named: name, ext: "jpg")
    }

    private static var cachedCloudAlphaTexture: CGImage?

    /// Converts grayscale JPEG earth_clouds into premultiplied white-RGB + luminance-alpha CGImage
    /// so cloudless areas have alpha == 0 and never leave a black outline outside Earth's silhouette.
    private func loadCloudAlphaTexture() -> CGImage? {
        if let cached = Self.cachedCloudAlphaTexture {
            return cached
        }
        guard let img = loadTexture(named: "earth_clouds"),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let w = cg.width
        let h = cg.height
        let pixelCount = w * h
        var gray = [UInt8](repeating: 0, count: pixelCount)
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let grayCtx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        grayCtx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Premultiplied white RGBA where R=G=B=A = luminance (threshold faint JPEG noise below 14)
        var rgba = [UInt8](repeating: 0, count: pixelCount * 4)
        for i in 0..<pixelCount {
            let v = gray[i]
            let a: UInt8 = v < 14 ? 0 : v
            let off = i * 4
            rgba[off] = a
            rgba[off + 1] = a
            rgba[off + 2] = a
            rgba[off + 3] = a
        }

        let rgbaSpace = CGColorSpaceCreateDeviceRGB()
        guard let rgbaCtx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: rgbaSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let result = rgbaCtx.makeImage() else {
            return nil
        }
        Self.cachedCloudAlphaTexture = result
        return result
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

/// Decorative planet wrapper with subtle atmospheric aura & optional scanning pulse ring.
struct CelestialPlanetView: View {
    let planet: PlanetKind
    var size: CGFloat = 210
    var isScanning: Bool = false
    var interactiveDrag: Bool = true

    @State private var pulseScale: CGFloat = 0.96
    @State private var pulseOpacity: Double = 0.35

    var body: some View {
        ZStack {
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
            }

            if isScanning {
                Circle()
                    .strokeBorder(auraColor.opacity(pulseOpacity), lineWidth: 1.5)
                    .frame(width: size * 1.14, height: size * 1.14)
                    .scaleEffect(pulseScale)
                    .allowsHitTesting(false)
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

            PlanetSceneView(planet: planet, isFastSpinning: isScanning, interactiveDrag: interactiveDrag)
                .frame(width: size, height: size)
                .clipShape(Circle())
                .shadow(color: planet == .sun ? auraColor.opacity(0.42) : Color.black.opacity(0.28), radius: planet == .sun ? 16 : 12, y: 2)
        }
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
