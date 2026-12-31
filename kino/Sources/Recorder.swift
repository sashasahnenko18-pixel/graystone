import AVFoundation
import VideoToolbox

enum Codec: String, Codable, CaseIterable { case proRes = "ProRes HQ", hevc = "HEVC" }

struct ClipFormat {
    var width: Int, height: Int, fps: Int, codec: Codec
    /// Сигнал HLG записується без змін; з накладеним кольором це завжди Rec.709.
    var hlg: Bool
    var tenBit: Bool
    var rotation: CGFloat
    /// 0 — без звуку
    var audioChannels: Int

    var bitrate: Double { Self.bitrate(codec: codec, width: width, height: height, fps: fps) }
    static func bitrate(codec: Codec, width: Int, height: Int, fps: Int) -> Double {
        let pixels = Double(width * height * fps) / Double(1920 * 1080 * 30)
        return codec == .proRes ? 220e6 * pixels : 24e6 * pixels
    }
}

/// Пише один кліп у файл .mov. Усі виклики — з однієї черги.
final class Recorder {
    let url: URL
    let format: ClipFormat
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var audio: AVAssetWriterInput?
    private var start: CMTime?
    private(set) var duration: Double = 0
    private(set) var dropped = 0
    var failed: Bool { writer.status == .failed }

    init(url: URL, format: ClipFormat) throws {
        self.url = url
        self.format = format
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600) // після збою вціліє майже все
        var settings: [String: Any] = [
            AVVideoCodecKey: format.codec == .proRes ? AVVideoCodecType.proRes422HQ : AVVideoCodecType.hevc,
            AVVideoWidthKey: format.width, AVVideoHeightKey: format.height,
            AVVideoColorPropertiesKey: format.hlg
                ? [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
                : [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        if format.codec == .hevc {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: Int(format.bitrate), AVVideoExpectedSourceFrameRateKey: format.fps,
                AVVideoProfileLevelKey: (format.tenBit ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String]
        }
        #if targetEnvironment(simulator)
        // У симуляторі немає кодерів ProRes і HEVC 10 біт
        settings[AVVideoCodecKey] = AVVideoCodecType.h264
        settings[AVVideoCompressionPropertiesKey] = nil
        #endif
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw LUTError("Телефон не підтримує цей формат запису.") }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        video.transform = CGAffineTransform(rotationAngle: format.rotation * .pi / 180)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        if format.audioChannels > 0 {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: min(format.audioChannels, 2),
                AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) { writer.add(input); audio = input }
        }
        guard writer.startWriting() else { throw writer.error ?? LUTError("Не вдалося почати запис.") }
    }

    func append(_ buffer: CVPixelBuffer, at time: CMTime) {
        if start == nil { writer.startSession(atSourceTime: time); start = time }
        guard video.isReadyForMoreMediaData, adaptor.append(buffer, withPresentationTime: time) else { dropped += 1; return }
        duration = (time - start!).seconds
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard let start, let audio, audio.isReadyForMoreMediaData, sample.presentationTimeStamp >= start else { return }
        audio.append(sample)
    }

    func noteDropped() { if start != nil { dropped += 1 } }

    func finish(_ done: @escaping (Error?) -> Void) {
        guard start != nil, writer.status == .writing else {
            let error = writer.error ?? LUTError("Кліп занадто короткий.")
            if writer.status == .writing { writer.cancelWriting() }
            return done(error)
        }
        video.markAsFinished(); audio?.markAsFinished()
        writer.finishWriting { [writer] in done(writer.status == .completed ? nil : writer.error) }
    }
}
