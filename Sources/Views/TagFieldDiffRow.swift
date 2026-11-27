import SwiftUI

extension TagDiffKind {
    func tint(for scheme: ColorScheme) -> Color {
        switch self {
        case .added: scheme == .dark ? Color(red: 0.35, green: 0.85, blue: 0.58) : Color(red: 0.08, green: 0.50, blue: 0.28)
        case .modified: scheme == .dark ? Color(red: 1, green: 0.72, blue: 0.30) : Color(red: 0.72, green: 0.38, blue: 0.02)
        case .cleared: .red
        }
    }

    var symbol: String {
        switch self {
        case .added: "+"
        case .modified: "~"
        case .cleared: "−"
        }
    }
}

struct TagFieldDiffRow<Accessory: View>: View {
    let diff: TagFieldDiff
    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.colorScheme) private var colorScheme
    private var tint: Color { diff.kind.tint(for: colorScheme) }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        fieldLabel
                        Spacer()
                        accessory()
                    }
                    diffValueView
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 8) {
                    fieldLabel
                    diffValueView
                        .frame(maxWidth: .infinity, alignment: .leading)
                    accessory()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var fieldLabel: some View {
        HStack(spacing: 4) {
            Text(diff.kind.symbol)
                .font(.caption2.monospaced().weight(.bold))
                .foregroundStyle(tint)
                .padding(2)
                .background(tint.opacity(colorScheme == .dark ? 0.18 : 0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .accessibilityHidden(true)

            Text(diff.field.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 68, alignment: .leading)
    }

    private var diffValueView: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                beforeValue
                arrow
                afterValue
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 2) {
                beforeValue
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    arrow
                    afterValue
                }
            }
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var beforeValue: some View {
        Text(displayTag(diff.before))
            .font(.caption)
            .foregroundStyle(.secondary)
            .strikethrough(diff.kind != .added)
            .textSelection(.enabled)
    }

    private var afterValue: some View {
        Text(displayTag(diff.after))
            .font(.subheadline.weight(.medium))
            .foregroundStyle(targetColor)
            .textSelection(.enabled)
    }

    private var arrow: some View {
        Image(systemName: "arrow.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private var targetColor: Color {
        diff.kind == .cleared ? .red : .indigo
    }
}
