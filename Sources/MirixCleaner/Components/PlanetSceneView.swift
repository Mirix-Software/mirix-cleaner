import SwiftUI
import SceneKit
import AppKit

/// Hardware-accelerated 3D rotating planet rendered in SceneKit with real equirectangular maps,
/// atmospheric lighting, Earth cloud layer, Sun solar glow, and smooth rotation speed boost.
struct PlanetSceneView: NSViewRepresentable {
    let planet: PlanetKind
    var isFastSpinning: Bool = false
    var interactiveDrag: Bool = true

    final class Coordinator {
        var currentPlanet: PlanetKind?
        var planetNode: SCNNode?
        var cloudNode: SCNNode?
        var isFast: Bool = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        view.backgroundColor = .clear
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.rendersContinuously = false
        view.preferredFramesPerSecond = 30

        buildScene(for: planet, in: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        if context.coordinator.currentPlanet != planet {
            buildScene(for: planet, in: nsView, coordinator: context.coordinator)
        }
        if context.coordinator.isFast != isFastSpinning {
            context.coordinator.isFast = isFastSpinning
            updateRotationSpeed(planet: planet, fast: isFastSpinning, coordinator: context.coordinator)
        }
    }

    private func buildScene(for planet: PlanetKind, in view: SCNView, coordinator: Coordinator) {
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

        // Container node with axial tilt
        let tiltNode = SCNNode()
        tiltNode.eulerAngles = SCNVector3(
            CGFloat(planet == .earth ? 0.18 : 0.08),
            0,
            CGFloat(-planet.axialTiltDegrees * .pi / 180.0 * 0.65)
        )
        scene.rootNode.addChildNode(tiltNode)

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

        // Crisp subtle additive cloud layer for Earth (never darkens the oceans!)
        var cloudNode: SCNNode?
        if planet == .earth, let cloudsImg = loadTexture(named: "earth_clouds") {
            let cloudSphere = SCNSphere(radius: 1.014)
            cloudSphere.segmentCount = 72
            let cloudMat = SCNMaterial()
            cloudMat.diffuse.contents = cloudsImg
            cloudMat.blendMode = .add
            cloudMat.transparency = 0.34
            cloudMat.writesToDepthBuffer = false
            cloudMat.lightingModel = .constant
            cloudSphere.materials = [cloudMat]
            let node = SCNNode(geometry: cloudSphere)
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
        coordinator.planetNode = planetNode
        coordinator.cloudNode = cloudNode
        coordinator.isFast = isFastSpinning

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
            }

            if isScanning {
                Circle()
                    .strokeBorder(auraColor.opacity(pulseOpacity), lineWidth: 1.5)
                    .frame(width: size * 1.14, height: size * 1.14)
                    .scaleEffect(pulseScale)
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

            PlanetSceneView(planet: planet, isFastSpinning: isScanning)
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
