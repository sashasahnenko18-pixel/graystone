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
                let out = try XCTUnwrap(processor.bake(testFrame(color, format: input, hlg: hlg), chroma422: chroma))
                XCTAssertEqual(CVPixelBufferGetPixelFormatType(out), chroma ? p422 : p420)
                let want = CubeBuilder.convert(color, source: source, grade: grade, lut: nil), got = frameCenter(out)
                print("BAKE hlg=\(hlg) 422=\(chroma) want=\(want) got=\(got)")
                same(got, want, 0.02)
            }
        }
    }

    func testCubeSpeed() {
        let t = Date(); _ = CubeBuilder.build(source: .hlg, grade: Grade(look: .cinema), lut: nil)
        print("CUBE ms", Date().timeIntervalSince(t) * 1000)
    }
}
