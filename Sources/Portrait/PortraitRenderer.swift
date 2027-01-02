import CoreImage
import ImageIO
import Metal

enum BokehStyle: String, CaseIterable, Identifiable {
    case round = "Round", creamy = "Creamy", hexagon = "Hexagon", oval = "Oval"
    case ring = "Mirror ring", swirl = "Swirl", triangle = "Triangle", catEye = "Cat-eye"
    var id: String { rawValue }
    var index: Float { Float(Self.allCases.firstIndex(of: self) ?? 0) }
}

struct PortraitSettings {
    var style: BokehStyle = .round
    var matte: MatteModel = .biRefNet
    var strength: Float = 0.5
}

/// Depth model + subject matte + lens-shaped blur. Works at every zoom because depth is estimated.
final class PortraitRenderer {
    func render(_ data: Data, settings: PortraitSettings) throws -> (data: Data, note: String) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let function = library.makeFunction(name: "fc_bokeh"),
              let source = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw MergeError("Portrait processing is unavailable")
        }
        let context = CIContext(mtlCommandQueue: queue)
        let maskContext = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: NSNull()])
        guard let upright = context.createCGImage(source, from: source.extent) else {
            throw MergeError("The photo could not be decoded")
        }

        var note = "Portrait"
        let depth = try PortraitModels.depth(of: upright)
        let matte: GrayMap
        do {
            matte = try PortraitModels.matte(of: upright, model: settings.matte, context: context)
        } catch {
            guard settings.matte != .vision else { throw error }
            matte = try PortraitModels.matte(of: upright, model: .vision, context: context)
            note = "Portrait with Apple Vision matte (BiRefNet failed: \(error.localizedDescription))"
        }

        // Focus on the median depth inside the subject, or the frame centre if there is no subject.
        var inside: [Float] = []
        for y in 0..<depth.height {
            for x in 0..<depth.width {
                let mx = x * matte.width / depth.width, my = y * matte.height / depth.height
                if matte.values[my * matte.width + mx] > 0.6 { inside.append(depth.values[y * depth.width + x]) }
            }
        }
        inside.sort()
        let focus = inside.isEmpty
            ? depth.values[(depth.height / 2) * depth.width + depth.width / 2]
            : inside[inside.count / 2]
        if inside.isEmpty { note += " (no subject found, focused on the centre)" }

        let width = Int(source.extent.width), height = Int(source.extent.height)
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            guard let made = device.makeTexture(descriptor: descriptor) else { throw MergeError("Out of memory") }
            return made
        }
        func fill(_ image: CIImage) -> CIImage {
            image.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / image.extent.width,
                                                    y: CGFloat(height) / image.extent.height))
        }

        let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let colour = try texture(.rgba16Float), result = try texture(.rgba16Float)
        let depthTexture = try texture(.r16Float), matteTexture = try texture(.r16Float)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let state = try device.makeComputePipelineState(function: function)
        guard let buffer = queue.makeCommandBuffer() else { throw MergeError("GPU buffer failed") }
        context.render(source, to: colour, commandBuffer: buffer, bounds: bounds, colorSpace: linear)
        let raw = CGColorSpaceCreateDeviceRGB()
        maskContext.render(fill(depth.image), to: depthTexture, commandBuffer: buffer, bounds: bounds, colorSpace: raw)
        maskContext.render(fill(matte.image), to: matteTexture, commandBuffer: buffer, bounds: bounds, colorSpace: raw)

        guard let encoder = buffer.makeComputeCommandEncoder() else { throw MergeError("GPU encoder failed") }
        encoder.setComputePipelineState(state)
        for (index, item) in [colour, depthTexture, matteTexture, result].enumerated() {
            encoder.setTexture(item, index: index)
        }
        var params = SIMD4<Float>(focus, settings.strength * Float(max(width, height)) / 45,
                                  settings.style.index, 0.5)
        encoder.setBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        let w = state.threadExecutionWidth
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: state.maxTotalThreadsPerThreadgroup / w, depth: 1))
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        if let error = buffer.error { throw error }

        guard var output = CIImage(mtlTexture: result, options: [.colorSpace: linear]) else {
            throw MergeError("Could not read the portrait")
        }
        var properties = CIImage(data: data)?.properties ?? [:]
        properties[kCGImagePropertyOrientation as String] = 1
        output = output.settingProperties(properties)
        let encoded = try context.heif10Representation(
            of: output, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, options: [:])
        return (encoded, note)
    }
}
