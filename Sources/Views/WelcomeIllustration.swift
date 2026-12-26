import SwiftUI

/// A larger version of the library's album icon, with a label on the sleeve.
struct WelcomeIllustration: View {
    var body: some View {
        ZStack {
            VinylRecord().offset(x: 34, y: -5)
            sleeve.offset(x: -32, y: -5)
            tag.rotationEffect(.degrees(-13)).offset(x: 46, y: 44)
        }
        .frame(width: 220, height: 164)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var sleeve: some View {
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        return shape
            .fill(LinearGradient(colors: [Color(red: 1, green: 0.48, blue: 0.43), .pink,
                                          Color(red: 0.85, green: 0.02, blue: 0.32)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                shape.strokeBorder(.white.opacity(0.28), lineWidth: 1)
                Image(systemName: "music.note")
                    .font(.system(size: 80, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 2)
            }
            .frame(width: 137, height: 137)
            .shadow(color: .black.opacity(0.14), radius: 4, x: 2, y: 4)
            .shadow(color: .pink.opacity(0.14), radius: 8, y: 6)
    }

    private var tag: some View {
        AlbumTag()
            .fill(LinearGradient(colors: [Color(red: 0.32, green: 0.82, blue: 1), .blue],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                AlbumTag().stroke(.white.opacity(0.38), lineWidth: 1)
                HStack(spacing: 9) {
                    Circle().fill(.white)
                        .frame(width: 9, height: 9)
                        .shadow(color: .black.opacity(0.18), radius: 1, y: -1)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(.white).frame(width: 31, height: 5)
                        Capsule().fill(.white.opacity(0.76)).frame(width: 20, height: 4)
                    }
                }
            }
            .frame(width: 80, height: 48)
            .shadow(color: .black.opacity(0.19), radius: 4, y: 3)
    }
}

struct VinylRecord: View {
    var diameter: CGFloat = 130

    var body: some View {
        Circle()
            .fill(AngularGradient(colors: [.black, Color(white: 0.22), .black, Color(white: 0.38),
                                           Color(white: 0.04), .black, Color(white: 0.24), .black], center: .center))
            .overlay {
                ForEach(0..<14) { ring in
                    Circle().inset(by: CGFloat(ring) * 3 + 3)
                        .stroke(.white.opacity(ring.isMultiple(of: 4) ? 0.23 : 0.1), lineWidth: 0.65)
                }
                Circle().fill(.pink.gradient).frame(width: 47)
                Circle().strokeBorder(.white.opacity(0.45)).frame(width: 39)
                Circle().fill(.black).frame(width: 6)
                Circle().strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
            }
            .frame(width: 130, height: 130)
            .shadow(color: .black.opacity(0.2), radius: 5, y: 5)
            .scaleEffect(diameter / 130)
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }
}

private struct AlbumTag: Shape {
    func path(in rect: CGRect) -> Path {
        let shoulder = rect.height * 0.4
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: 0))
        let corners = [CGPoint(x: rect.maxX, y: 0), CGPoint(x: rect.maxX, y: rect.maxY),
                       CGPoint(x: shoulder, y: rect.maxY), CGPoint(x: 0, y: rect.midY),
                       CGPoint(x: shoulder, y: 0), CGPoint(x: rect.maxX, y: 0)]
        for (corner, next) in zip(corners, corners.dropFirst()) {
            path.addArc(tangent1End: corner, tangent2End: next, radius: 8)
        }
        path.closeSubpath()
        return path
    }
}
