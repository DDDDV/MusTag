import AdaptyUIBuilder
import SwiftUI

// One resolver per flow. Remember what actually appeared, including Back and permission callbacks.
// Builder owns navigation and supplies the localized text and a fallback for each element.
@MainActor
final class OnboardingElements: AdaptyUICustomElementsResolver {
    private var lastCard: GuideCard?
    private var lastStep: GuideStep?

    func view(forType type: String, id: String, context: AdaptyUICustomElementContext) -> AnyView? {
        guard let step = GuideStep(rawValue: id) else { return nil }
        switch type {
        case "mustag_guide":
            guard let title = context.attributedString("title"),
                  let detail = context.attributedString("detail"),
                  !title.characters.isEmpty, !detail.characters.isEmpty else { return nil }
            let card = GuideCard(step: step, title: String(title.characters), detail: String(detail.characters))
            return AnyView(OnboardingGuide(card: card, previous: lastCard)
                .onAppear { self.lastCard = card })
        case "mustag_steps":
            return AnyView(GuideIndicator(step: step, previous: lastStep)
                .onAppear { self.lastStep = step })
        default:
            return nil
        }
    }
}

enum GuideStep: String, CaseIterable {
    case identify, album, transfer

    var symbol: String {
        switch self {
        case .identify: return "sparkles"
        case .album:
            if #available(iOS 26, *) { return "music.note.square.stack.fill" }
            return "music.note"
        case .transfer: return "wifi"
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

struct GuideCard {
    let step: GuideStep
    let title: String
    let detail: String

    static var first: Self {
        Self(step: .identify, title: L10n.text("Start with one song", "从一首歌开始"),
             detail: L10n.text("Import a song and let MusTag find the title, artist and cover art for free.",
                               "导入一首歌，MusTag 会免费识别歌名、艺术家和专辑封面。"))
    }
}

private extension Color {
    static let guideAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.333, blue: 0.459, alpha: 1)
            : UIColor(red: 1, green: 0.153, blue: 0.325, alpha: 1)
    })
}

// Adapty's iOS scroll view centers content across the full viewport, behind
// its pinned footer. The cover and the custom element need the same clearance.
struct GuideLayout {
    let height: CGFloat
    let header: CGFloat = 50
    let bottomGap: CGFloat = 2
    private let footer: CGFloat = 114  // insets, dots, gap and the 56 pt button
    private var contentHeight: CGFloat { height - header - bottomGap - footer - 16 }

    // Allow for the title, a four-line description and the gap below the symbol.
    var symbolSize: CGFloat { min(164, max(96, contentHeight - 174)) }
    // On tall surfaces center the guide between navigation and the action.
    var footerClearance: CGFloat { footer - min(header, max(0, contentHeight - 338)) }
}

extension EnvironmentValues {
    @Entry var guideLayout = GuideLayout(height: 0)
}

struct OnboardingGuide: View {
    let card: GuideCard
    @Environment(\.guideLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @State private var previous: GuideCard?
    @State private var progress: CGFloat = 0

    init(card: GuideCard, previous: GuideCard? = nil) {
        self.card = card
        _previous = State(initialValue: previous?.step == card.step ? nil : previous)
    }

    var body: some View {
        let source = reduceMotion ? nil : previous
        let forward = (source?.step.index ?? 0) < card.step.index
        let sign: CGFloat = forward == (direction == .leftToRight) ? 1 : -1
        VStack(spacing: 32) {
            GuideSymbol(from: source?.step ?? card.step, to: card.step, progress: source == nil ? 1 : progress)
                .frame(width: layout.symbolSize, height: layout.symbolSize)
                .accessibilityHidden(true)
            ZStack(alignment: .top) {
                if let source {
                    caption(source, offset: -sign * progress)
                        .accessibilityHidden(true)
                }
                caption(card, offset: source == nil ? 0 : sign * (1 - progress))
            }
            .frame(minHeight: 84, alignment: .top)
            .clipped()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, layout.footerClearance)
        .onAppear {
            guard source != nil else { return }
            withAnimation(.linear(duration: 0.72), completionCriteria: .removed) {
                progress = 1
            } completion: {
                previous = nil
            }
        }
    }

    private func caption(_ card: GuideCard, offset: CGFloat) -> some View {
        VStack(spacing: 10) {
            Text(card.title)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(Color.guideAccent)
                .accessibilityAddTraits(.isHeader)
            Text(card.detail)
                .font(.system(size: 16))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .lineLimit(nil)
        .frame(maxWidth: .infinity)
        .visualEffect { content, proxy in content.offset(x: offset * (proxy.size.width + 48)) }
        .animation(.timingCurve(0.2, 0.78, 0.18, 1, duration: 0.44), value: offset)
    }
}

// Blur joins the shrinking symbol's strokes into a single shape. Threshold the alpha
// after blurring so its edge stays crisp, then open the next symbol out of the same shape.
private struct GuideSymbol: View, Animatable {
    let from: GuideStep
    let to: GuideStep
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let middle: CGFloat = 0.43
            let phase = progress < middle ? progress / middle : (1 - progress) / (1 - middle)
            let amount = phase * phase * (2 - phase)
            let step = progress < middle ? from : to
            let image = context.resolve(Image(systemName: step.symbol))
            guard image.size.width > 0, image.size.height > 0 else { return }
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let scale = min(size.width / image.size.width, size.height / image.size.height)
            let width = image.size.width * scale * (1 - 0.77 * amount)
            let height = image.size.height * scale * (1 - 0.77 * amount)
            let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            if amount == 0 {
                context.draw(image, in: rect)
                return
            }
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: .degrees(32 * amount))
            context.translateBy(x: -center.x, y: -center.y)
            context.addFilter(.alphaThreshold(min: 0.42, color: .guideAccent))
            context.addFilter(.blur(radius: amount * 10))
            context.drawLayer { layer in
                if amount < 0.95 { layer.draw(image, in: rect) }
                let radius = 32 * amount
                let core = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                layer.fill(Path(roundedRect: core, cornerRadius: radius * 0.7), with: .color(.guideAccent))
            }
        }
        .font(.system(size: 150, weight: .semibold))
        .foregroundStyle(Color.guideAccent)
    }
}

private struct GuideIndicator: View {
    let step: GuideStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var active: GuideStep

    init(step: GuideStep, previous: GuideStep?) {
        self.step = step
        _active = State(initialValue: previous ?? step)
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(GuideStep.allCases, id: \.self) { item in
                Capsule()
                    .fill(Color.guideAccent.opacity(item == active ? 1 : 0.34))
                    .frame(width: item == active ? 24 : 8, height: 8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Page \(step.index + 1) of 3", "第 \(step.index + 1) 页，共 3 页"))
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.32)) { active = step }
        }
    }
}
