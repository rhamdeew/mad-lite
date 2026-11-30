import SceneKit
import Testing
@testable import MacAutoDiag

@MainActor @Suite struct SurfaceSceneTests {
    private let first = SurfaceContent(values: [0, 1, 2, 3], rows: 2, cols: 2)

    /// A new scene per update used to throw away the camera the owner had rotated.
    @Test func newValuesKeepTheSceneAndWhatTheViewAddedToIt() {
        let surface = SurfaceScene()
        surface.show(first)
        let scene = surface.scene
        let mesh = surface.meshNodes
        // With camera control on, SCNView adds its own free camera to the scene.
        let moved = SCNNode()
        moved.position = SCNVector3(7, 8, 9)
        scene.rootNode.addChildNode(moved)

        var edited = first
        edited.values[0] = 5
        surface.show(edited)

        #expect(surface.scene === scene)
        #expect(moved.parent === scene.rootNode)
        #expect(moved.position.x == 7)
        #expect(!surface.meshNodes.contains { node in mesh.contains { $0 === node } })
        #expect(surface.meshNodes.allSatisfy { $0.parent === scene.rootNode })
        #expect(mesh.allSatisfy { $0.parent == nil })
    }

    @Test func sameContentDoesNotRebuildTheMesh() {
        let surface = SurfaceScene()
        surface.show(first)
        let mesh = surface.meshNodes
        surface.show(first)
        #expect(surface.meshNodes.elementsEqual(mesh) { $0 === $1 })
    }
}
