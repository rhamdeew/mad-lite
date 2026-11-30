import SceneKit
import SwiftUI

/// What the 3D view shows: a rows×cols map, columns along X, rows along Z, values along Y,
/// normalised to a unit box.
struct SurfaceContent: Equatable {
    struct Cell: Equatable {
        var row: Int
        var col: Int
    }

    var values: [Double]
    var rows: Int
    var cols: Int
    /// Cell drawn with a marker (selection).
    var highlighted: Cell?

    fileprivate var bounds: (lo: Double, hi: Double) {
        let lo = values.min() ?? 0, hi = values.max() ?? 1
        return (lo, hi > lo ? hi : lo + 1)
    }
}

/// The scene behind `SurfaceView`. It lives as long as the view: new values replace the mesh
/// and leave everything else alone, because the camera the owner has rotated belongs to it.
@MainActor
final class SurfaceScene {
    let scene = SCNScene()
    private(set) var meshNodes: [SCNNode] = []
    private var shown: SurfaceContent?

    init() {
        scene.background.contents = NSColor.windowBackgroundColor
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 40
        camera.position = SCNVector3(1.6, 1.4, 2.0)
        camera.look(at: SCNVector3(0.5, 0.25, 0.5))
        scene.rootNode.addChildNode(camera)
    }

    func show(_ content: SurfaceContent) {
        guard content != shown else { return }
        shown = content
        for node in meshNodes { node.removeFromParentNode() }
        let bounds = content.bounds
        meshNodes = [Self.surfaceNode(content, bounds), Self.gridNode(content, bounds)]
        for node in meshNodes { scene.rootNode.addChildNode(node) }
    }

    private static func point(_ content: SurfaceContent, _ bounds: (lo: Double, hi: Double), row: Int, col: Int) -> SCNVector3 {
        let v = content.values[row * content.cols + col]
        return SCNVector3(
            CGFloat(col) / CGFloat(max(content.cols - 1, 1)),
            CGFloat((v - bounds.lo) / (bounds.hi - bounds.lo)) * 0.6,
            CGFloat(row) / CGFloat(max(content.rows - 1, 1))
        )
    }

    private static func color(_ content: SurfaceContent, _ bounds: (lo: Double, hi: Double), row: Int, col: Int) -> SIMD4<Float> {
        let t = (content.values[row * content.cols + col] - bounds.lo) / (bounds.hi - bounds.lo)
        let c = NSColor(hue: 0.66 * (1 - t), saturation: 0.75, brightness: 0.95, alpha: 1)
        return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), 1)
    }

    private static func surfaceNode(_ content: SurfaceContent, _ bounds: (lo: Double, hi: Double)) -> SCNNode {
        let (rows, cols) = (content.rows, content.cols)
        var vertices: [SCNVector3] = []
        var colors: [SIMD4<Float>] = []
        for r in 0..<rows {
            for c in 0..<cols {
                vertices.append(point(content, bounds, row: r, col: c))
                colors.append(color(content, bounds, row: r, col: c))
            }
        }
        var indices: [Int32] = []
        for r in 0..<rows - 1 {
            for c in 0..<cols - 1 {
                let i = Int32(r * cols + c), right = i + 1, down = i + Int32(cols), diag = down + 1
                indices += [i, down, right, right, down, diag]
            }
        }
        let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let colorSource = SCNGeometrySource(
            data: colorData, semantic: .color, vectorCount: colors.count,
            usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4,
            dataOffset: 0, dataStride: MemoryLayout<SIMD4<Float>>.stride
        )
        let geometry = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices), colorSource],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        let material = SCNMaterial()
        material.isDoubleSided = true
        material.lightingModel = .lambert
        geometry.materials = [material]

        let node = SCNNode(geometry: geometry)
        if let h = content.highlighted {
            let marker = SCNNode(geometry: SCNSphere(radius: 0.015))
            marker.geometry?.firstMaterial?.diffuse.contents = NSColor.white
            marker.position = point(content, bounds, row: h.row, col: h.col)
            node.addChildNode(marker)
        }
        return node
    }

    /// Wireframe over the surface so individual cells stay visible.
    private static func gridNode(_ content: SurfaceContent, _ bounds: (lo: Double, hi: Double)) -> SCNNode {
        var vertices: [SCNVector3] = []
        var indices: [Int32] = []
        func add(_ a: SCNVector3, _ b: SCNVector3) {
            indices += [Int32(vertices.count), Int32(vertices.count + 1)]
            vertices += [a, b]
        }
        for r in 0..<content.rows {
            for c in 0..<content.cols {
                let here = point(content, bounds, row: r, col: c)
                if c + 1 < content.cols { add(here, point(content, bounds, row: r, col: c + 1)) }
                if r + 1 < content.rows { add(here, point(content, bounds, row: r + 1, col: c)) }
            }
        }
        let geometry = SCNGeometry(
            sources: [SCNGeometrySource(vertices: vertices)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .line)]
        )
        geometry.firstMaterial?.diffuse.contents = NSColor.black.withAlphaComponent(0.35)
        geometry.firstMaterial?.lightingModel = .constant
        return SCNNode(geometry: geometry)
    }
}

/// 3D surface of a map; drag to rotate, scroll to zoom.
struct SurfaceView: View {
    let content: SurfaceContent
    @State private var surface = SurfaceScene()

    var body: some View {
        SceneView(scene: surface.scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            .onChange(of: content, initial: true) { _, content in surface.show(content) }
    }
}
