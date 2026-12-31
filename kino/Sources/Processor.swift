import CoreImage
import CoreImage.CIFilterBuiltins
import QuartzCore
import Metal

/// Накладає таблицю кольору на кадри: для запису — у повному розмірі, для екрана — у розмірі екрана.
final class Processor: @unchecked Sendable {
    let device = MTLCreateSystemDefaultDevice()!
    // Керування кольором Core Image вимкнене: усі перетворення вже закладені в таблицю.
    private lazy var context = CIContext(mtlDevice: device, options: [
        .workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
        .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
    private let lock = NSLock()
    private var recordCube = Data(), previewCube = Data()
    private var pool: CVPixelBufferPool?
    private var poolKey = ""

    func setCubes(record: Data, preview: Data) {
        lock.lock(); recordCube = record; previewCube = preview; lock.unlock()
    }

    private func cube(preview: Bool) -> Data {
        lock.lock(); defer { lock.unlock() }
        return preview ? previewCube : recordCube
    }

    private func graded(_ image: CIImage, _ cube: Data) -> CIImage {
        guard !cube.isEmpty else { return image }
        let filter = CIFilter.colorCube()
        filter.inputImage = image
        filter.cubeDimension = Float(CubeBuilder.size)
        filter.cubeData = cube
        return filter.outputImage ?? image
    }

    static func image(_ buffer: CVPixelBuffer) -> CIImage { CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()]) }

    /// Кадр з уже накладеним кольором, 10 біт, Rec.709.
    func bake(_ source: CVPixelBuffer, chroma422: Bool) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        let format = chroma422 ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let key = "\(width)x\(height)-\(format)"
        if key != poolKey {
            pool = nil
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary, [
                kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &pool)
            poolKey = key
        }
        var output: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output else { return nil }
        for (key, value) in [(kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
                             (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                             (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2)] {
            CVBufferSetAttachment(output, key, value, .shouldPropagate)
        }
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = nil
        do {
            _ = try context.startTask(toRender: graded(Self.image(source), cube(preview: false)), to: destination).waitUntilCompleted()
            return output
        } catch { return nil }
    }

    /// Малює кадр на екран, вписуючи його цілком. Повертає маленьку копію для гістограми, якщо її просили.
    func present(_ buffer: CVPixelBuffer, in layer: CAMetalLayer, rotation: CGFloat, mirrored: Bool, wantsHistogram: Bool) -> Histogram? {
        var image = Self.image(buffer)
        let small = image
        // У Core Image вісь Y дивиться вгору, тому поворот за годинниковою стрілкою від'ємний
        image = image.transformed(by: CGAffineTransform(rotationAngle: -rotation * .pi / 180))
        if mirrored { image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) }
        let size = layer.drawableSize
        guard size.width > 1, size.height > 1 else { return nil }
        let scale = min(size.width / image.extent.width, size.height / image.extent.height)
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: false)
        image = image.transformed(by: CGAffineTransform(translationX: (size.width - image.extent.width) / 2 - image.extent.minX,
                                                        y: (size.height - image.extent.height) / 2 - image.extent.minY))
        let full = CGRect(origin: .zero, size: size)
        let frame = graded(image, cube(preview: true)).composited(over: CIImage(color: .black).cropped(to: full)).cropped(to: full)
        if let drawable = layer.nextDrawable() {
            let destination = CIRenderDestination(width: Int(size.width), height: Int(size.height), pixelFormat: layer.pixelFormat, commandBuffer: nil) { drawable.texture }
            destination.colorSpace = nil
            if (try? context.startTask(toRender: frame, to: destination).waitUntilCompleted()) != nil { drawable.present() }
        }
        return wantsHistogram ? histogram(small) : nil
    }

    func histogram(_ source: CIImage) -> Histogram {
        let w = 96, h = 54
        let scaled = source.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / source.extent.width, y: CGFloat(h) / source.extent.height))
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        context.render(graded(scaled, cube(preview: false)), toBitmap: &pixels, rowBytes: w * 4,
                       bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
        var result = Histogram()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            for c in 0..<3 { result.bins[c][Int(pixels[i + c]) >> 2] += 1 }
        }
        return result
    }
}

struct Histogram: Equatable {
    var bins = [[Float]](repeating: [Float](repeating: 0, count: 64), count: 3)
}
