import SwiftUI

/// The pixel companion. Drag it and it stretches like mochi and springs back
/// (the Mac's drag), tap to pet it, double-tap to start or stop recording
/// (the Mac's double-click).
struct AvatarView: View {
    var pose: AvatarPose
    var level: Float = 0
    var size: CGFloat = 220
    var onTap: () -> Void = {}
    var onDoubleTap: () -> Void = {}

    @State private var drag: CGSize = .zero
    @State private var dragging = false
    @State private var squash: CGFloat = 0

    var body: some View {
        let shown = dragging ? AvatarPose.dragging : pose
        let pull = min(1, hypot(drag.width, drag.height) / 160)
        let angle = atan2(drag.height, drag.width)
        // Stretch along the pull, thin across it.
        let sx = 1 + pull * 0.22 * abs(cos(angle)) - pull * 0.10 * abs(sin(angle)) + squash
        let sy = 1 + pull * 0.22 * abs(sin(angle)) - pull * 0.10 * abs(cos(angle)) - squash
        let pulse = 1 + CGFloat(level) * 0.06

        AnimatedSprite(pose: shown)
            .frame(width: size, height: size)
            .scaleEffect(x: sx * pulse, y: sy * pulse, anchor: .bottom)
            .offset(x: drag.width * 0.55, y: drag.height * 0.55)
            .shadow(color: .black.opacity(0.08), radius: 0, x: 0, y: 6)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { v in
                        if !dragging { dragging = true; UISelectionFeedbackGenerator().selectionChanged() }
                        drag = v.translation
                    }
                    .onEnded { _ in
                        dragging = false
                        withAnimation(.interpolatingSpring(stiffness: 260, damping: 9)) { drag = .zero }
                        squash = 0.12
                        withAnimation(.interpolatingSpring(stiffness: 300, damping: 7).delay(0.05)) { squash = 0 }
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    }
            )
            .onTapGesture(count: 2) { onDoubleTap() }
            .onTapGesture { onTap() }
            .accessibilityElement()
            .accessibilityLabel("Nikxel")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
            .accessibilityAction(named: "Start or stop recording") { onDoubleTap() }
    }
}

/// The speech card above the avatar (NikxelCard.swift).
struct BubbleView: View {
    var bubble: Bubble
    var onTap: () -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: bubble.icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(bubble.kind == .failure ? Theme.red : Theme.accent)
                .frame(width: 22)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(bubble.title).font(Theme.font(16, .bold)).foregroundStyle(Theme.ink)
                if !bubble.body.isEmpty {
                    Text(bubble.body).font(Theme.font(14)).foregroundStyle(Theme.ink2).lineLimit(4)
                }
            }
            Spacer(minLength: 0)
            if bubble.kind == .failure || bubble.seconds == nil {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.muted)
                        .frame(width: 28, height: 28)
                }
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(bubble.kind == .failure ? Theme.red.opacity(0.5) : Theme.line))
        .overlay(alignment: .bottom) {
            // The tail, pointing down at the avatar.
            Triangle().fill(Theme.card).frame(width: 18, height: 10).offset(y: 9)
                .overlay(Triangle().stroke(bubble.kind == .failure ? Theme.red.opacity(0.5) : Theme.line).frame(width: 18, height: 10).offset(y: 9).mask(Rectangle().offset(y: 10)))
        }
        .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityAddTraits(bubble.action != nil ? .isButton : [])
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)) }
    }
}
