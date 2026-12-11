import SwiftUI
import UIKit

/// The rows of sprites.png: 4 columns of 64x64 frames, 10 rows, one per pose.
/// Same sheet and same row order as the Mac avatar (NikxelView.stateRow).
enum AvatarPose: Int, CaseIterable, Codable, Hashable {
    case idle = 0, typing, thinking, done, dragging, pounce, petted, alert, recording, momReady

    var row: Int { rawValue }
    var frameCount: Int { self == .dragging ? 1 : 4 }

    /// Frames per second, from NikxelView.
    var fps: Double {
        switch self {
        case .idle: return 3
        case .typing: return 8
        case .thinking: return 2.5
        case .done: return 6
        case .dragging: return 1
        case .pounce: return 8
        case .petted: return 3
        case .alert: return 6
        case .recording: return 4
        case .momReady: return 6
        }
    }
}

/// Crops frames out of the sheet once and keeps them. A custom sheet the user
/// imported lives in the App Group, so the widget and Live Activity show it too.
final class SpriteSheet: @unchecked Sendable {
    static let shared = SpriteSheet()
    static let frameSize = 64

    private let lock = NSLock()
    private var sheet: CGImage?
    private var cache: [Int: CGImage] = [:]

    private init() { reload() }

    static var customURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)?
            .appendingPathComponent("sprites.png")
    }

    func reload() {
        lock.lock(); defer { lock.unlock() }
        cache = [:]
        if let url = Self.customURL, let img = UIImage(contentsOfFile: url.path)?.cgImage,
           img.width == 256, img.height == 640 {
            sheet = img
        } else {
            sheet = UIImage(named: "sprites")?.cgImage
                ?? Bundle.main.url(forResource: "sprites", withExtension: "png")
                    .flatMap { UIImage(contentsOfFile: $0.path)?.cgImage }
        }
    }

    func frame(_ pose: AvatarPose, _ index: Int) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        let col = index % pose.frameCount
        let key = pose.row * 10 + col
        if let hit = cache[key] { return hit }
        let s = Self.frameSize
        guard let cg = sheet?.cropping(to: CGRect(x: col * s, y: pose.row * s, width: s, height: s)) else { return nil }
        cache[key] = cg
        return cg
    }
}

/// One frame, drawn with nearest-neighbour scaling so the pixels stay crisp.
struct SpriteFrame: View {
    var pose: AvatarPose
    var index: Int = 0

    var body: some View {
        if let cg = SpriteSheet.shared.frame(pose, index) {
            Image(decorative: cg, scale: 1)
                .interpolation(.none)
                .resizable()
                .aspectRatio(1, contentMode: .fit)
        } else {
            Color.clear.aspectRatio(1, contentMode: .fit)
        }
    }
}

/// The pose, animated at its own frame rate.
struct AnimatedSprite: View {
    var pose: AvatarPose
    var paused = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1 / pose.fps)) { ctx in
            let i = paused ? 0 : Int(ctx.date.timeIntervalSinceReferenceDate * pose.fps)
            SpriteFrame(pose: pose, index: i)
        }
    }
}
