import AVFoundation
import AVKit
import UIKit

/// The avatar floating over other apps, like the Mac's desktop pet. iOS only lets
/// video float, so Nikxel draws the avatar into a live Picture-in-Picture stream:
/// it follows you out of the app, shows the recording timer and what it's doing,
/// and its play/pause button starts and stops recording. Tap it to come back.
///
/// Using Picture in Picture for something that isn't a video is against App Store
/// rules; this build is for internal use only, so it's on.
@MainActor
final class FloatingAvatar: NSObject {
    static let shared = FloatingAvatar()

    private let size = CGSize(width: 240, height: 300)
    private let layer = AVSampleBufferDisplayLayer()
    private var host: UIView?
    private var pip: AVPictureInPictureController?
    private var timer: Timer?
    private var frame = 0
    private var lastRecording = false

    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    var isFloating: Bool { pip?.isPictureInPictureActive ?? false }

    /// Sets it up so it floats by itself whenever the user leaves the app.
    func enable() {
        guard isSupported, Settings.shared.floatingAvatar, pip == nil else { return }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { return }
        activateAudio()
        // The layer has to be on screen for PiP to pick it up; 2 points in a corner is enough.
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        v.isUserInteractionEnabled = false
        layer.frame = v.bounds
        layer.videoGravity = .resizeAspect
        v.layer.addSublayer(layer)
        window.addSubview(v)
        host = v

        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.requiresLinearPlayback = false
        pip = c
        render()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 6, repeats: true) { _ in
            MainActor.assumeIsolated { FloatingAvatar.shared.render() }
        }
    }

    func disable() {
        pip?.stopPictureInPicture()
        timer?.invalidate(); timer = nil
        pip = nil
        host?.removeFromSuperview(); host = nil
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
    }

    /// Floats it now (from the Home screen's button).
    func start() {
        if pip == nil { enable() }
        activateAudio()
        pip?.startPictureInPicture()
    }

    /// PiP needs an active playback audio session. Recording sets its own; this one
    /// mixes with other audio, so it never interrupts music.
    func activateAudio() {
        let session = AVAudioSession.sharedInstance()
        if !AppModel.shared.isRecording {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        }
        try? session.setActive(true)
    }

    // MARK: Drawing

    private func render() {
        let app = AppModel.shared
        frame += 1
        let recording = app.isRecording
        if recording != lastRecording {
            lastRecording = recording
            pip?.invalidatePlaybackState()
            if !recording { activateAudio() }
        }
        let pose = app.pose
        let index = Int(Double(frame) / 6 * pose.fps)
        let line1: String, line2: String
        if recording {
            let t = Date().timeIntervalSince(app.recorder.startedAt ?? Date())
            line1 = "● " + Transcriber.clock(t)
            line2 = app.recorder.isMuted ? "Mic muted" : "Listening…"
        } else if let s = app.status.values.first {
            line1 = "Working"
            line2 = s
        } else if let b = app.bubble {
            line1 = b.title
            line2 = b.body
        } else if let next = Today.shared.next, next.start.timeIntervalSinceNow < 3600 {
            line1 = next.start > Date() ? "In \(max(1, Int(next.start.timeIntervalSinceNow / 60))) min" : "Now"
            line2 = next.title
        } else {
            line1 = "Nikxel"
            line2 = "Tap ▶ to record"
        }
        guard let pb = pixelBuffer(pose: pose, index: index, line1: line1, line2: line2, red: recording),
              let sb = sampleBuffer(pb) else { return }
        if layer.sampleBufferRenderer.status == .failed { layer.sampleBufferRenderer.flush() }
        layer.sampleBufferRenderer.enqueue(sb)
    }

    private func pixelBuffer(pose: AvatarPose, index: Int, line1: String, line2: String, red: Bool) -> CVPixelBuffer? {
        let w = Int(size.width), h = Int(size.height)
        var out: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGImageCompatibilityKey: true,
                     kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs, &out) == kCVReturnSuccess, let pb = out else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // UIKit drawing, top-left origin.
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        UIColor(red: 0.965, green: 0.957, blue: 0.933, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        if let cg = SpriteSheet.shared.frame(pose, index) {
            ctx.interpolationQuality = .none
            UIImage(cgImage: cg).draw(in: CGRect(x: 30, y: 16, width: 180, height: 180))
        }
        let para = NSMutableParagraphStyle(); para.alignment = .center; para.lineBreakMode = .byTruncatingTail
        let title: [NSAttributedString.Key: Any] = [
            .font: UIFont(name: "DMSans-Bold", size: 24) ?? .boldSystemFont(ofSize: 24),
            .foregroundColor: red ? UIColor(red: 0.76, green: 0.25, blue: 0.05, alpha: 1) : UIColor(white: 0.04, alpha: 1),
            .paragraphStyle: para]
        let body: [NSAttributedString.Key: Any] = [
            .font: UIFont(name: "DMSans-Medium", size: 17) ?? .systemFont(ofSize: 17),
            .foregroundColor: UIColor(red: 0.27, green: 0.26, blue: 0.23, alpha: 1), .paragraphStyle: para]
        (line1 as NSString).draw(with: CGRect(x: 10, y: 204, width: 220, height: 32), options: .usesLineFragmentOrigin, attributes: title, context: nil)
        (line2 as NSString).draw(with: CGRect(x: 12, y: 238, width: 216, height: 52), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                 attributes: body, context: nil)
        return pb
    }

    private func sampleBuffer(_ pb: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 6),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sb) == noErr, let sb else { return nil }
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}

extension FloatingAvatar: AVPictureInPictureSampleBufferPlaybackDelegate, AVPictureInPictureControllerDelegate {
    /// The play/pause button: play starts recording, pause stops it.
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor in
            let app = AppModel.shared
            if playing, !app.isRecording { await app.startRecording() }
            else if !playing, app.isRecording { await app.stopRecording() }
            FloatingAvatar.shared.pip?.invalidatePlaybackState()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { !AppModel.shared.isRecording }
    }

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {}

    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        done(true)
    }
}
