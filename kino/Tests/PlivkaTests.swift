import AVFoundation
import XCTest
@testable import Plivka

final class PlivkaTests: XCTestCase {
    private func cube(_ n: Int, _ f: (RGB) -> RGB = { $0 }) -> String {
        var s = "TITLE \"t\"\n# note\nLUT_3D_SIZE \(n)\r\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
        for b in 0..<n { for g in 0..<n { for r in 0..<n { let c = f(RGB(Float(r), Float(g), Float(b)) / Float(n - 1)); s += "\(c.x) \(c.y) \(c.z)\n" } } }
        return s
    }
    private func same(_ a: RGB, _ b: RGB, _ e: Float = 0.002, line: UInt = #line) { for i in 0..<3 { XCTAssertEqual(a[i], b[i], accuracy: e, line: line) } }

    func testCubeParsing() throws {
        let c = RGB(0.21, 0.63, 0.87)
        same(try CubeLUT.parse(cube(17)).sample(c), c)
        same(try CubeLUT.parse(cube(5) { RGB($0.z, $0.x, $0.y) }).sample(c), RGB(c.z, c.x, c.y))
        same(try CubeLUT.parse(cube(2)).sample(RGB(1, 1, 1)), RGB(1, 1, 1))
        for bad in ["", "hello", "LUT_1D_SIZE 2\n0 0 0\n1 1 1", "LUT_3D_SIZE 2\n0 0 0", "LUT_3D_SIZE 0"] { XCTAssertThrowsError(try CubeLUT.parse(bad)) }
    }

    func testCurves() {
        XCTAssertEqual(Color3.appleLog(0.18), 0.488, accuracy: 0.002)       // сірий 18 % за специфікацією Apple
        XCTAssertEqual(Color3.appleLog(0.01), 0.2093, accuracy: 0.003)
        XCTAssertEqual(Color3.hlgToLinear(0.75), 1, accuracy: 0.01)
        same(CubeBuilder.convert(RGB(0.3, 0.5, 0.7), source: .sdr, grade: Grade(), lut: nil), RGB(0.3, 0.5, 0.7))
        var last: Float = -1
        for i in 0...50 {
            let v = CubeBuilder.convert(RGB(repeating: Float(i) / 50), source: .hlg, grade: Grade(), lut: nil)
            same(v, RGB(repeating: v.x), 0.01); XCTAssertGreaterThanOrEqual(v.y, last); last = v.y
        }
        XCTAssertGreaterThan(last, 0.97)
    }

    func testLUTStore() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = FileManager.default.temporaryDirectory.appending(path: "My Log look.cube")
        try cube(3).write(to: file, atomically: true, encoding: .utf8)
        let item = try LUTStore(folder: folder).add(from: file)
        XCTAssertTrue(item.isLog)
        let again = LUTStore(folder: folder)
        XCTAssertEqual(again.items, [item]); XCTAssertEqual(again.load(item.id)?.size, 3)
        again.remove(item.id); XCTAssertTrue(LUTStore(folder: folder).items.isEmpty)
    }

    /// Рівний кадр кольору rgb (уже закодований) у 10 бітах.
    private func frame(_ rgb: RGB, format: OSType, hlg: Bool) -> CVPixelBuffer {
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1080, format, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &out)
        let b = out!
        CVBufferSetAttachment(b, kCVImageBufferYCbCrMatrixKey, hlg ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, hlg ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, hlg ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        let (kr, kb): (Float, Float) = hlg ? (0.2627, 0.0593) : (0.2126, 0.0722)
        let y = kr * rgb.x + (1 - kr - kb) * rgb.y + kb * rgb.z
        let values = [64 + 876 * y, 512 + 896 * (rgb.z - y) / (2 * (1 - kb)), 512 + 896 * (rgb.x - y) / (2 * (1 - kr))].map { UInt16($0.rounded()) << 6 }
        CVPixelBufferLockBaseAddress(b, [])
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(b, plane)!, stride = CVPixelBufferGetBytesPerRowOfPlane(b, plane), w = CVPixelBufferGetWidthOfPlane(b, plane)
            for row in 0..<CVPixelBufferGetHeightOfPlane(b, plane) {
                let p = (base + row * stride).assumingMemoryBound(to: UInt16.self)
                for x in 0..<w { if plane == 0 { p[x] = values[0] } else { p[2 * x] = values[1]; p[2 * x + 1] = values[2] } }
            }
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }

    private func center(_ b: CVPixelBuffer) -> RGB {
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        func at(_ plane: Int, _ i: Int) -> Float {
            let row = CVPixelBufferGetHeightOfPlane(b, plane) / 2
            return Float((CVPixelBufferGetBaseAddressOfPlane(b, plane)! + row * CVPixelBufferGetBytesPerRowOfPlane(b, plane)).assumingMemoryBound(to: UInt16.self)[i] >> 6)
        }
        let y = (at(0, 960) - 64) / 876, cb = (at(1, 960) - 512) / 896, cr = (at(1, 961) - 512) / 896
        let r = y + 1.5748 * cr, bl = y + 1.8556 * cb
        return RGB(r, (y - 0.2126 * r - 0.0722 * bl) / 0.7152, bl)
    }

    private let p422 = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, p420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange

    /// Кадр після обробки має точно збігатися з розрахунком — для обох форматів і кодувань.
    func testBakeMatchesMath() throws {
        let color = RGB(0.62, 0.45, 0.33)
        for hlg in [false, true] {
            for (input, chroma) in [(p420, false), (p422, true)] {
                let grade = Grade(look: .cinema), source: SourceEncoding = hlg ? .hlg : .sdr
                let processor = Processor()
                let data = CubeBuilder.build(source: source, grade: grade, lut: nil)
                processor.setCubes(record: data, preview: data)
                let out = try XCTUnwrap(processor.bake(frame(color, format: input, hlg: hlg), chroma422: chroma))
                XCTAssertEqual(CVPixelBufferGetPixelFormatType(out), chroma ? p422 : p420)
                let want = CubeBuilder.convert(color, source: source, grade: grade, lut: nil), got = center(out)
                print("BAKE hlg=\(hlg) 422=\(chroma) want=\(want) got=\(got)")
                same(got, want, 0.02)
            }
        }
    }

    func testRecordsAllFormats() async throws {
        for (codec, hlg, type) in [(Codec.proRes, true, p422), (.proRes, false, p422), (.hevc, true, p420), (.hevc, false, p420)] {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
            let r = try Recorder(url: url, format: ClipFormat(width: 1920, height: 1080, fps: 30, codec: codec, hlg: hlg, tenBit: true, rotation: 90, audioChannels: 1))
            let picture = frame(RGB(0.5, 0.4, 0.3), format: type, hlg: hlg)
            for i in 0..<20 { r.append(picture, at: CMTime(value: CMTimeValue(i), timescale: 30)); try await Task.sleep(for: .milliseconds(30)) }
            let error: Error? = await withCheckedContinuation { c in r.finish { c.resume(returning: $0) } }
            XCTAssertNil(error, "\(codec)")
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let (descriptions, transform) = try await track.load(.formatDescriptions, .preferredTransform)
            let d = try XCTUnwrap(descriptions.first)
            XCTAssertEqual(CMFormatDescriptionGetMediaSubType(d), codec == .proRes ? kCMVideoCodecType_AppleProRes422HQ : kCMVideoCodecType_HEVC)
            let transfer = CMFormatDescriptionGetExtension(d, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            XCTAssertEqual(transfer, (hlg ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG : kCMFormatDescriptionTransferFunction_ITU_R_709_2) as String)
            XCTAssertEqual(transform.b, 1, accuracy: 0.001)
            print("REC \(codec) hlg=\(hlg) frames=\(20 - r.dropped) bytes=\((try? Data(contentsOf: url).count) ?? 0)")
            try? FileManager.default.removeItem(at: url)
        }
    }

    func testCubeSpeed() {
        let t = Date(); _ = CubeBuilder.build(source: .hlg, grade: Grade(look: .cinema), lut: nil)
        print("CUBE ms", Date().timeIntervalSince(t) * 1000)
    }
}
