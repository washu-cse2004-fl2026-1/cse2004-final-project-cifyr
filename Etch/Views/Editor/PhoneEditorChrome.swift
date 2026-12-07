import PencilKit
import SwiftUI

@MainActor
enum EtchDevice {
    // The iPhone wears the iPad's chrome; with no Pencil, one finger writes and text can also be typed.
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
}

// Whether the iPhone's composer is up, typing text to write in the writer's hand.
enum PhoneEditorMode: Equatable {
    case read, type
}

struct PhoneComposer: View {
    @Binding var text: String
    let onWrite: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(GraphitePalette.graphiteSoft)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("phone-type-cancel")
            TextField("Type to write it in your hand", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .font(.system(size: 17))
                .focused($focused)
                .submitLabel(.done)
                .padding(.vertical, 11)
                .accessibilityIdentifier("phone-type-field")
            Button(action: onWrite) {
                Text("Write")
                    .font(.graphiteLabel(size: 18, relativeTo: .body))
                    .foregroundStyle(canWrite ? GraphitePalette.paper : GraphitePalette.graphiteSoft)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(canWrite ? GraphitePalette.graphite : GraphitePalette.paperShade))
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)
            .padding(.bottom, 2)
            .accessibilityIdentifier("phone-type-write")
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .etchFloating(RoundedRectangle(cornerRadius: EtchTheme.Radius.card, style: .continuous), seed: "phone-composer")
        .onAppear { focused = true }
    }

    private var canWrite: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
