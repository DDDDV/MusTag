import SwiftUI

struct TagFieldDiffRow<Accessory: View>: View {
    private let label: String
    private let oldValue: String
    private let newValue: String
    private let strikeOriginal: Bool

    init(diff: TagFieldDiff, @ViewBuilder accessory: @escaping () -> Accessory) {
        label = diff.field.label
        oldValue = displayTag(diff.before)
        newValue = displayTag(diff.after)
        strikeOriginal = diff.kind != .added
        self.accessory = accessory
    }

    init(filename: FilenameDiff, @ViewBuilder accessory: @escaping () -> Accessory) {
        label = FilenameDiff.label
        oldValue = filename.before
        newValue = filename.after
        strikeOriginal = true
        self.accessory = accessory
    }

    @ViewBuilder var accessory: () -> Accessory
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    field
                    Spacer()
                    accessory()
                }
                stackedValues
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                field.frame(width: 64, alignment: .leading)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        before
                        arrow
                        after
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    stackedValues
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                accessory()
            }
        }
    }

    private var field: some View {
        Text(label).font(.caption).foregroundStyle(.secondary)
    }

    private var stackedValues: some View {
        VStack(alignment: .leading, spacing: 3) {
            before
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                arrow
                after
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var before: some View {
        Text(oldValue)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .strikethrough(strikeOriginal)
            .textSelection(.enabled)
    }

    private var after: some View {
        Text(newValue)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .textSelection(.enabled)
    }

    private var arrow: some View {
        Text("→").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
    }
}

struct PreviewActionBar<Caption: View, ActionButton: View>: View {
    @ViewBuilder var caption: () -> Caption
    @ViewBuilder var actionButton: () -> ActionButton

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            caption()
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            actionButton()
                .buttonStyle(PreviewPrimaryButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) { Divider() }
    }
}

struct PreviewPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(enabled ? Color(uiColor: .systemBackground) : Color(uiColor: .secondaryLabel))
            .frame(maxWidth: .infinity, minHeight: 46)
            .padding(.vertical, 2)
            .background(enabled ? Color(uiColor: .label) : Color(uiColor: .tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
