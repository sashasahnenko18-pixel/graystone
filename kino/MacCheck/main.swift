// Перевірка запису на Mac: записати кліп у кожному форматі, прочитати назад і звірити колір.
import AVFoundation

let p422 = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, p420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
var failures = 0
func expect(_ ok: Bool, _ text: String) { print(ok ? "REC ok" : "REC error:", text); if !ok { failures += 1 } }

for (codec, hlg, baked) in [(Codec.proRes, true, false), (.proRes, true, true), (.proRes, false, false), (.hevc, true, false), (.hevc, true, true), (.hevc, false, false)] {
    let name = "\(codec.rawValue) hlg=\(hlg) lut=\(baked)"
    do {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        let color = RGB(0.5, 0.4, 0.3), grade = Grade(look: .cinema), source: SourceEncoding = hlg ? .hlg : .sdr
        var picture = testFrame(color, format: codec == .proRes ? p422 : p420, hlg: hlg)
        if baked {
            let processor = Processor(), cube = CubeBuilder.build(source: source, grade: grade, lut: nil)
            processor.setCubes(record: cube, preview: cube)
            picture = processor.bake(picture, chroma422: codec == .proRes)!
        }
        let before = frameCenter(picture)
        let r = try Recorder(url: url, format: ClipFormat(width: 1920, height: 1080, fps: 30, codec: codec, hlg: hlg && !baked, tenBit: true, rotation: 90, audioChannels: 1))
        for i in 0..<20 { r.append(picture, at: CMTime(value: CMTimeValue(i), timescale: 30)); try await Task.sleep(nanoseconds: 60_000_000) }
        let error: Error? = await withCheckedContinuation { c in r.finish { c.resume(returning: $0) } }
        if let error { throw error }
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let description = try await track.load(.formatDescriptions)[0], transform = try await track.load(.preferredTransform)
        expect(CMFormatDescriptionGetMediaSubType(description) == (codec == .proRes ? kCMVideoCodecType_AppleProRes422HQ : kCMVideoCodecType_HEVC), name + " кодек")
        let transfer = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        expect(transfer == (hlg && !baked ? kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG : kCMFormatDescriptionTransferFunction_ITU_R_709_2) as String, name + " позначка кольору")
        expect(abs(transform.b - 1) < 0.001, name + " поворот")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: p420])
        reader.add(output); reader.startReading()
        var count = 0, after = RGB(repeating: 0)
        while let sample = output.copyNextSampleBuffer() { if let b = CMSampleBufferGetImageBuffer(sample) { count += 1; after = frameCenter(b) } }
        let d = before - after
        expect(count == 20 - r.dropped && count > 10, name + " кадрів \(count), втрачено \(r.dropped)")
        expect(max(abs(d.x), abs(d.y), abs(d.z)) < 0.01, name + " колір \(before) → \(after)")
        try? FileManager.default.removeItem(at: url)
    } catch { expect(false, name + " \(error)") }
}
exit(failures == 0 ? 0 : 1)
