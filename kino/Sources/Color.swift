import Foundation
import simd

typealias RGB = SIMD3<Float>

/// Як закодована картинка, що приходить з камери.
enum SourceEncoding { case sdr, hlg }

struct LUTError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// 3D LUT з файлу .cube. Червоний змінюється найшвидше, як того вимагає формат.
struct CubeLUT {
    var size: Int
    var data: [RGB]
    var low = RGB(repeating: 0)
    var high = RGB(repeating: 1)

    static func parse(_ text: String) throws -> CubeLUT {
        var size = 0, low = RGB(repeating: 0), high = RGB(repeating: 1), data: [RGB] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            let numbers = parts.compactMap { Float($0) }
            switch parts[0].uppercased() {
            case "TITLE": continue
            case "LUT_1D_SIZE": throw LUTError("Це 1D LUT, а потрібен 3D (.cube).")
            case "LUT_3D_SIZE":
                size = Int(numbers.first ?? 0)
                guard (2...129).contains(size) else { throw LUTError("Непідтримуваний розмір LUT.") }
                data.reserveCapacity(size * size * size)
            case "DOMAIN_MIN" where numbers.count == 3: low = RGB(numbers[0], numbers[1], numbers[2])
            case "DOMAIN_MAX" where numbers.count == 3: high = RGB(numbers[0], numbers[1], numbers[2])
            case "LUT_3D_INPUT_RANGE" where numbers.count == 2:
                low = RGB(repeating: numbers[0]); high = RGB(repeating: numbers[1])
            default:
                guard parts.count == 3, numbers.count == 3 else { continue }
                data.append(RGB(numbers[0], numbers[1], numbers[2]))
            }
        }
        guard size > 0 else { throw LUTError("Це не схоже на файл .cube.") }
        guard data.count == size * size * size, data.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
              high.x > low.x, high.y > low.y, high.z > low.z else { throw LUTError("Файл LUT пошкоджений або неповний.") }
        return CubeLUT(size: size, data: data, low: low, high: high)
    }

    func sample(_ color: RGB) -> RGB {
        let n = Float(size - 1)
        let p = simd_clamp((color - low) / (high - low), RGB(repeating: 0), RGB(repeating: 1)) * n
        let base = simd_min(p.rounded(.down), RGB(repeating: n - 1)), f = p - base
        let r = Int(base.x), g = Int(base.y), b = Int(base.z)
        func at(_ i: Int, _ j: Int, _ k: Int) -> RGB { data[(r + i) + size * ((g + j) + size * (b + k))] }
        func row(_ j: Int, _ k: Int) -> RGB { simd_mix(at(0, j, k), at(1, j, k), RGB(repeating: f.x)) }
        let near = simd_mix(row(0, 0), row(1, 0), RGB(repeating: f.y))
        let far = simd_mix(row(0, 1), row(1, 1), RGB(repeating: f.y))
        return simd_mix(near, far, RGB(repeating: f.z))
    }
}

/// Вбудовані фільтри — ті самі, що у веб-версії (без зерна й віньєтки).
enum Look: String, CaseIterable, Codable {
    case normal = "Звичайний", bw = "Ч/Б", film = "Плівка", cold = "Холодний", noir = "Нуар", vivid = "Яскравий"
    case cinema = "Кіно", sunset = "Захід", faded = "Вицвілий", sepia = "Сепія", polaroid = "Полароїд"

    func apply(_ input: RGB) -> RGB {
        var c = input
        let l = Color3.luma(c), gray = RGB(repeating: l)
        func mix(_ a: RGB, _ b: RGB, _ t: Float) -> RGB { a + (b - a) * t }
        func step(_ a: Float, _ b: Float) -> Float { let t = min(max((l - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
        switch self {
        case .normal: break
        case .bw: c = (gray - 0.5) * 1.12 + 0.5
        case .film: c = mix(gray, c, 0.86) * RGB(1.07, 1, 0.86) * 0.92 + RGB(0.055, 0.04, 0.03)
        case .cold: c = (mix(gray, c, 0.8) * RGB(0.9, 1, 1.12) - 0.5) * 1.06 + 0.51
        case .noir:
            let n = min(max((l - 0.46) * 1.65 + 0.42, 0), 1)
            c = RGB(repeating: n * n * (3 - 2 * n))
        case .vivid: c = (mix(gray, c, 1.42) - 0.5) * 1.1 + 0.515
        case .cinema:
            c = mix(gray, c, 0.92) + mix(RGB(-0.06, 0.02, 0.07), RGB(0.08, 0.015, -0.07), step(0.15, 0.8))
            c = (c - 0.5) * 1.12 + 0.49
        case .sunset: c = c * RGB(1.1, 0.96, 0.84) + mix(RGB(0.07, 0, 0.07), RGB(0.07, 0.03, -0.04), step(0.1, 0.8))
        case .faded: c = mix(gray, c, 0.62) * 0.76 + RGB(0.15, 0.145, 0.155)
        case .sepia: c = gray * RGB(1.08, 0.9, 0.68) + RGB(0.05, 0.03, 0.01)
        case .polaroid: c = mix(gray, c, 0.84) * RGB(0.92, 0.88, 0.76) + mix(RGB(0.03, 0.075, 0.08), RGB(0.08, 0.07, 0.04), l)
        }
        return c
    }
}

enum Color3 {
    static func luma(_ c: RGB) -> Float { simd_dot(c, RGB(0.2126, 0.7152, 0.0722)) }
    static func map(_ c: RGB, _ f: (Float) -> Float) -> RGB { RGB(f(c.x), f(c.y), f(c.z)) }

    static let from2020to709 = simd_float3x3(rows: [
        RGB(1.6605, -0.5876, -0.0728), RGB(-0.1246, 1.1329, -0.0083), RGB(-0.0182, -0.1006, 1.1187)])
    static let from709to2020 = from2020to709.inverse

    /// Зворотна крива HLG (BT.2100), нормована так, що звичайний білий (75 % сигналу) дорівнює 1.
    static func hlgToLinear(_ v: Float) -> Float {
        let a: Float = 0.17883277, b: Float = 0.28466892, c: Float = 0.55991073
        return (v <= 0.5 ? v * v / 3 : (exp((v - c) / a) + b) / 12) / 0.26496
    }

    /// Крива Apple Log за опублікованою специфікацією Apple.
    static func appleLog(_ r: Float) -> Float {
        let r0: Float = -0.05641088
        if r < r0 { return 0 }
        if r < 0.01 { return 47.28711236 * (r - r0) * (r - r0) }
        return 0.08550479 * log2(r + 0.00964052) + 0.69336945
    }

    /// М'яко вкладає яскраві ділянки HDR у звичайний діапазон замість того, щоб їх обрізати.
    static func shoulder(_ x: Float) -> Float { x <= 0.6 ? max(x, 0) : 0.6 + 0.4 * (1 - exp(-(x - 0.6) / 0.4)) }
}

struct Grade: Equatable {
    var look: Look = .normal
    var lutID: String?
    var lutIsLog = false
    var strength: Float = 1
    var contrast: Float = 0
    var saturation: Float = 0
    var isNeutral: Bool { (lutID == nil && look == .normal || strength == 0) && contrast == 0 && saturation == 0 }
}

/// Уся обробка кольору зводиться до однієї таблиці: сигнал камери → готовий Rec.709.
enum CubeBuilder {
    static let size = 64

    static func convert(_ v: RGB, source: SourceEncoding, grade: Grade, lut: CubeLUT?) -> RGB {
        let zero = RGB(repeating: 0), one = RGB(repeating: 1)
        let linear2020: RGB, base: RGB
        switch source {
        case .hlg:
            linear2020 = Color3.map(v, Color3.hlgToLinear)
            base = Color3.map(Color3.from2020to709 * linear2020) { pow(Color3.shoulder($0), 1 / 2.2) }
        case .sdr:
            linear2020 = Color3.from709to2020 * Color3.map(v) { pow(max($0, 0), 2.2) }
            base = v
        }
        var out = base
        if let lut {
            out = lut.sample(grade.lutIsLog ? Color3.map(linear2020, Color3.appleLog) : base)
        } else {
            out = grade.look.apply(base)
        }
        out = base + (simd_clamp(out, zero, one) - base) * grade.strength
        out = (out - 0.45) * (1 + grade.contrast) + 0.45
        let gray = RGB(repeating: Color3.luma(out))
        out = gray + (out - gray) * (1 + grade.saturation)
        return simd_clamp(out, zero, one)
    }

    static func build(source: SourceEncoding, grade: Grade, lut: CubeLUT?, markClipping: Bool = false) -> Data {
        let n = size, scale = 1 / Float(n - 1)
        var table = [SIMD4<Float>](repeating: .zero, count: n * n * n)
        table.withUnsafeMutableBufferPointer { out in
            let cells = UncheckedBox(out)
            DispatchQueue.concurrentPerform(iterations: n) { b in
                for g in 0..<n {
                    for r in 0..<n {
                        var c = convert(RGB(Float(r), Float(g), Float(b)) * scale, source: source, grade: grade, lut: lut)
                        if markClipping && c.min() > 0.965 { c = RGB(1, 0.1, 0.35) }
                        cells.value[r + n * (g + n * b)] = SIMD4(c, 1)
                    }
                }
            }
        }
        return table.withUnsafeBytes { Data($0) }
    }
}

struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ value: T) { self.value = value } }
