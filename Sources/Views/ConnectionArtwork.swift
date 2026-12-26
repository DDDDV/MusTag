import SwiftUI

/// Resolution-independent objects shared by the library, import screens and settings.
struct ConnectionArtwork: View {
    enum Kind { case file, folder, cloud, music, wifi, recognition, computer, server, nas, nearby }

    let kind: Kind
    let height: CGFloat

    init(_ kind: Kind, height: CGFloat) {
        self.kind = kind
        self.height = height
    }

    var body: some View {
        Group {
            switch kind {
            case .file: document
            case .folder: folder
            case .cloud: cloud
            case .music: album
            case .computer: computer
            case .wifi: signal("wifi")
            case .recognition: signal("waveform")
            case .server: server
            case .nas: nas
            case .nearby: nearby
            }
        }
        .frame(width: 108, height: 72)
        .scaleEffect(height / 72)
        .frame(width: height * (kind == .computer || kind == .nas ? 1.5 : 1.1), height: height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var paper: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(LinearGradient(colors: [.white, Color(white: 0.96)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.black.opacity(0.08), lineWidth: 0.6) }
            .shadow(color: .black.opacity(0.17), radius: 2, y: 2)
    }

    private var document: some View {
        ZStack {
            paper.frame(width: 45, height: 57).rotationEffect(.degrees(-10)).offset(x: -4, y: -1)
            ZStack {
                paper.frame(width: 46, height: 59)
                VStack(spacing: 6) {
                    HStack(spacing: 1.6) {
                        ForEach([9, 17, 29, 13, 23, 15, 7], id: \.self) { size in
                            Capsule().frame(width: 3, height: CGFloat(size))
                        }
                    }
                    .foregroundStyle(LinearGradient(colors: [.orange, .red], startPoint: .top, endPoint: .bottom))
                    Capsule().fill(.black.opacity(0.14)).frame(width: 22, height: 2)
                }
            }
            .rotationEffect(.degrees(6)).offset(x: 4, y: 2)
        }
    }

    private var folder: some View {
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 7, bottomTrailingRadius: 7, topTrailingRadius: 6)
                .fill(Color(red: 0.05, green: 0.50, blue: 0.90))
                .frame(width: 66, height: 46).offset(y: 4)
            RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.05, green: 0.50, blue: 0.90))
                .frame(width: 30, height: 17).offset(x: -18, y: -18)
            paper.frame(width: 57, height: 36).rotationEffect(.degrees(-5)).offset(y: 1)
            paper.frame(width: 59, height: 36).offset(y: 4)
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.48, green: 0.86, blue: 1),
                                              Color(red: 0.12, green: 0.59, blue: 0.99)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(0.34), lineWidth: 0.9) }
                .frame(width: 69, height: 39).offset(y: 9)
        }
        .shadow(color: .blue.opacity(0.15), radius: 2, y: 2)
    }

    private var cloud: some View {
        Image(systemName: "icloud.fill").resizable().scaledToFit()
            .frame(width: 71, height: 56)
            .foregroundStyle(LinearGradient(stops: [
                .init(color: Color(red: 0.43, green: 0.88, blue: 1), location: 0),
                .init(color: Color(red: 0.11, green: 0.59, blue: 1), location: 0.55),
                .init(color: Color(red: 0.07, green: 0.35, blue: 0.94), location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .shadow(color: .blue.opacity(0.22), radius: 3, y: 3)
    }

    private var album: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: [.black, .gray, .black, .black, .gray, .black, .black], center: .center))
                .frame(width: 50, height: 50)
                .overlay {
                    ForEach([34, 39, 44], id: \.self) { diameter in
                        Circle().stroke(.white.opacity(0.24), lineWidth: 0.7)
                            .frame(width: CGFloat(diameter))
                    }
                }
                .offset(x: 11)
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 1, green: 0.48, blue: 0.43), .pink,
                                              Color(red: 0.85, green: 0.02, blue: 0.32)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: "music.note").font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white).shadow(color: .black.opacity(0.1), radius: 1, y: 1)
                }
                .frame(width: 52, height: 56).offset(x: -8)
        }
        .shadow(color: .black.opacity(0.13), radius: 2, y: 3)
    }

    private func signal(_ symbol: String) -> some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle().fill(.blue.opacity(0.065 + Double(i) * 0.04))
                    .frame(width: CGFloat(72 - i * 10))
            }
            Circle().fill(LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom))
                .frame(width: 44).shadow(color: .blue.opacity(0.24), radius: 3, y: 2)
            Image(systemName: symbol).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
        }
    }

    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [.cyan, .blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)
            Capsule().fill(LinearGradient(colors: [.white.opacity(0.85), .cyan, .blue],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                .rotationEffect(.degrees(-34)).offset(x: -12, y: 14)
            Capsule().fill(LinearGradient(colors: [.mint, .blue, .indigo],
                                           startPoint: .top, endPoint: .bottom))
                .rotationEffect(.degrees(-36)).offset(x: 20, y: 21)
        }
    }

    private var computer: some View {
        ZStack {
            ZStack(alignment: .top) {
                wallpaper.clipShape(RoundedRectangle(cornerRadius: 3))
                    .frame(width: 77, height: 48)
                    .padding(2.4).background(.black, in: RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).stroke(.gray, lineWidth: 0.6) }
                RoundedRectangle(cornerRadius: 1.4).fill(.black).frame(width: 11, height: 4.3)
            }.offset(x: -5, y: -3)
            UnevenRoundedRectangle(bottomLeadingRadius: 5, bottomTrailingRadius: 5)
                .fill(LinearGradient(colors: [.gray, Color(white: 0.95), Color(white: 0.68), Color(white: 0.94), .gray],
                                     startPoint: .leading, endPoint: .trailing))
                .overlay(alignment: .top) { Capsule().fill(.gray.opacity(0.55)).frame(width: 17, height: 1.7) }
                .frame(width: 96, height: 4).offset(x: -5, y: 24)
            ZStack(alignment: .top) {
                wallpaper.hueRotation(.degrees(38)).clipShape(RoundedRectangle(cornerRadius: 4))
                    .frame(width: 21, height: 44)
                    .padding(1.6).background(.black, in: RoundedRectangle(cornerRadius: 5.6))
                    .overlay { RoundedRectangle(cornerRadius: 5.6).stroke(.gray, lineWidth: 0.75) }
                Capsule().fill(.black).frame(width: 7.5, height: 2.2).offset(y: 3)
            }.offset(x: 36, y: 8)
        }
        .shadow(color: .black.opacity(0.15), radius: 2, y: 1.5)
    }

    private var server: some View {
        VStack(spacing: 3) {
            ForEach(0..<2) { _ in
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.3)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 57, height: 20)
                    .overlay {
                        HStack {
                            Capsule().fill(.black.opacity(0.55)).frame(width: 25, height: 4)
                            Circle().fill(.mint).frame(width: 5)
                        }
                    }
            }
        }
        .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
    }

    private var nas: some View {
        ZStack {
            VStack(spacing: 2) {
                ForEach(0..<2) { _ in
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(LinearGradient(colors: [Color(white: 0.92), Color(white: 0.71), Color(white: 0.82)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 72, height: 25)
                        .overlay {
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(LinearGradient(colors: [Color(white: 0.35), Color(white: 0.13)],
                                                     startPoint: .top, endPoint: .bottom))
                                .padding(2)
                            HStack(spacing: 4) {
                                Capsule().fill(.black.opacity(0.65)).frame(width: 32, height: 3)
                                    .shadow(color: .white.opacity(0.45), radius: 0.4, y: 0.7)
                                Spacer()
                                Circle().fill(.mint).frame(width: 3.5).shadow(color: .mint, radius: 1.5)
                                Circle().fill(.white.opacity(0.55)).frame(width: 3)
                            }
                            .padding(.horizontal, 9)
                        }
                }
            }
            .shadow(color: .black.opacity(0.2), radius: 2, y: 2)
            .offset(x: -11, y: -4)
            folder.scaleEffect(0.72).offset(x: 24, y: 13)
        }
    }

    private var nearby: some View {
        Image(systemName: "dot.radiowaves.left.and.right")
            .font(.system(size: 45, weight: .medium))
            .foregroundStyle(.blue.gradient)
    }
}

/// Use the large artwork only where it introduces an action or an empty state.
struct ConnectionIntro: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let artwork: ConnectionArtwork.Kind
    let title: String
    let detail: String
    var height: CGFloat = 100
    var sideBySide = false

    var body: some View {
        let horizontal = sideBySide && !typeSize.isAccessibilitySize
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 12))
        layout {
            ConnectionArtwork(artwork, height: horizontal ? 80 : height).padding(.top, 4)
            VStack(alignment: horizontal ? .leading : .center, spacing: horizontal ? 6 : 12) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .lineSpacing(2).frame(maxWidth: 430, alignment: horizontal ? .leading : .center)
            }
        }
        .multilineTextAlignment(horizontal ? .leading : .center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

struct ConnectionPrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage { Label(title, systemImage: systemImage).labelStyle(.titleAndIcon) }
                else { Text(title) }
            }
            .font(.headline)
            .frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .frame(maxWidth: 480)
    }
}

struct ConnectionSectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.headline).foregroundStyle(Color(uiColor: .label))
            .textCase(nil).accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func groupedPageHeading() -> some View {
        font(.title3.bold())
            .foregroundStyle(Color(uiColor: .label))
            .textCase(nil)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 6, trailing: 4))
    }
}
