import CoreVideo
#if canImport(Plivka)
@testable import Plivka
#endif

/// Рівний кадр кольору rgb (уже закодований) у 10 бітах.
func testFrame(_ rgb: RGB, format: OSType, hlg: Bool) -> CVPixelBuffer {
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

func frameCenter(_ b: CVPixelBuffer) -> RGB {
    CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    func at(_ plane: Int, _ i: Int) -> Float {
        let row = CVPixelBufferGetHeightOfPlane(b, plane) / 2
        return Float((CVPixelBufferGetBaseAddressOfPlane(b, plane)! + row * CVPixelBufferGetBytesPerRowOfPlane(b, plane)).assumingMemoryBound(to: UInt16.self)[i] >> 6)
    }
    let y = (at(0, 960) - 64) / 876, cb = (at(1, 960) - 512) / 896, cr = (at(1, 961) - 512) / 896
    let r = y + 1.5748 * cr, bl = y + 1.8556 * cb
    return RGB(r, (y - 0.2126 * r - 0.0722 * bl) / 0.7152, bl)
}
