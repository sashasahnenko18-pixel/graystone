#if targetEnvironment(simulator)
import AVFoundation
import UIKit

/// У симуляторі камери немає, тому малюємо тестову сцену (лежить на боці, як справжня матриця).
final class DemoSource {
    private var timer: DispatchSourceTimer?
    func start(_ send: @escaping (CVPixelBuffer, CMTime) -> Void) {
        let buffer = Self.scene()
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now(), repeating: 1.0 / 15)
        t.setEventHandler { send(buffer, CMClockGetTime(CMClockGetHostTimeClock())) }
        t.resume(); timer = t
    }

    static func scene() -> CVPixelBuffer {
        let w = 1920, h = 1080
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &out)
        let buffer = out!
        CVPixelBufferLockBaseAddress(buffer, [])
        let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) { c.setFillColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
        for y in 0..<h { let t = CGFloat(h - y) / CGFloat(h); fill(70 + 150 * t, 130 + 90 * t, 205 + 20 * t); c.fill(CGRect(x: 0, y: y, width: w, height: 1)) }
        fill(85, 95, 115); c.move(to: CGPoint(x: 0, y: 400)); [(420, 820), (800, 480), (1250, 760), (1920, 400)].forEach { c.addLine(to: CGPoint(x: $0.0, y: $0.1)) }; c.fillPath()
        fill(70, 120, 55); c.fill(CGRect(x: 0, y: 0, width: w, height: 410))
        fill(175, 70, 50); c.fill(CGRect(x: 1250, y: 250, width: 420, height: 330)); fill(40, 30, 28); c.fill(CGRect(x: 1390, y: 250, width: 130, height: 210))
        fill(235, 200, 60); c.fill(CGRect(x: 480, y: 0, width: 380, height: 380))
        fill(224, 172, 140); c.fillEllipse(in: CGRect(x: 530, y: 350, width: 280, height: 320))
        fill(255, 255, 255); c.fillEllipse(in: CGRect(x: 1600, y: 850, width: 140, height: 140))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
#endif
