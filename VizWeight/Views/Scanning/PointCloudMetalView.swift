import SwiftUI
import MetalKit
import simd

struct PointCloudMetalView: UIViewRepresentable {
    var pointCloud: PointCloud
    var highlightSegments: Bool = false

    func makeCoordinator() -> PointCloudRenderer {
        PointCloudRenderer()
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.delegate = context.coordinator
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.isOpaque = false
        view.backgroundColor = .clear
        view.framebufferOnly = false
        context.coordinator.setup(device: view.device!)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.updateCloud(pointCloud)
    }
}

final class PointCloudRenderer: NSObject, MTKViewDelegate {
    private var device: MTLDevice!
    private var commandQueue: MTLCommandQueue!
    private var pipelineState: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?
    private var vertexBuffer: MTLBuffer?
    private var pointCount = 0
    private var viewMatrix = matrix_identity_float4x4
    private var projectionMatrix = matrix_identity_float4x4
    private var rotation: Float = 0

    struct Vertex {
        var position: SIMD3<Float>
        var color: SIMD3<Float>
    }

    func setup(device: MTLDevice) {
        self.device = device
        self.commandQueue = device.makeCommandQueue()
        setupPipeline()
        setupDepthState()
    }

    private func setupPipeline() {
        guard let library = device.makeDefaultLibrary() else { return }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "pointCloudVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "pointCloudFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.depthAttachmentPixelFormat = .depth32Float

        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float3
        vertexDescriptor.attributes[0].offset = 0
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.attributes[1].format = .float3
        vertexDescriptor.attributes[1].offset = MemoryLayout<SIMD3<Float>>.stride
        vertexDescriptor.attributes[1].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<Vertex>.stride
        descriptor.vertexDescriptor = vertexDescriptor

        pipelineState = try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private func setupDepthState() {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = .less
        descriptor.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: descriptor)
    }

    func updateCloud(_ cloud: PointCloud) {
        let vertices = cloud.points.map { Vertex(position: $0.position, color: $0.color) }
        pointCount = vertices.count

        guard pointCount > 0 else { vertexBuffer = nil; return }

        let size = MemoryLayout<Vertex>.stride * pointCount
        vertexBuffer = device.makeBuffer(bytes: vertices, length: size, options: .storageModeShared)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        let aspect = Float(size.width / size.height)
        projectionMatrix = makePerspective(fovY: .pi / 4, aspect: aspect, near: 0.01, far: 10.0)
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let descriptor = view.currentRenderPassDescriptor,
              let pipeline = pipelineState,
              let buffer = vertexBuffer,
              pointCount > 0 else { return }

        rotation += 0.005
        viewMatrix = makeViewMatrix()

        guard let cmdBuffer = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }

        encoder.setRenderPipelineState(pipeline)
        if let depth = depthState { encoder.setDepthStencilState(depth) }

        var mvp = projectionMatrix * viewMatrix
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setVertexBytes(&mvp, length: MemoryLayout<float4x4>.stride, index: 1)

        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: pointCount)
        encoder.endEncoding()

        cmdBuffer.present(drawable)
        cmdBuffer.commit()
    }

    private func makeViewMatrix() -> float4x4 {
        let eye = SIMD3<Float>(0, 0, -1.5)
        let center = SIMD3<Float>(0, 0, 0)
        let up = SIMD3<Float>(0, 1, 0)

        let f = normalize(center - eye)
        let r = normalize(cross(f, up))
        let u = cross(r, f)

        return float4x4(columns: (
            SIMD4<Float>(r.x, u.x, -f.x, 0),
            SIMD4<Float>(r.y, u.y, -f.y, 0),
            SIMD4<Float>(r.z, u.z, -f.z, 0),
            SIMD4<Float>(-dot(r, eye), -dot(u, eye), dot(f, eye), 1)
        ))
    }

    private func makePerspective(fovY: Float, aspect: Float, near: Float, far: Float) -> float4x4 {
        let sy = 1.0 / tan(fovY / 2)
        let sx = sy / aspect
        let sz = -(far + near) / (far - near)
        let wz = -2 * far * near / (far - near)
        return float4x4(columns: (
            SIMD4<Float>(sx, 0, 0, 0),
            SIMD4<Float>(0, sy, 0, 0),
            SIMD4<Float>(0, 0, sz, -1),
            SIMD4<Float>(0, 0, wz, 0)
        ))
    }
}
