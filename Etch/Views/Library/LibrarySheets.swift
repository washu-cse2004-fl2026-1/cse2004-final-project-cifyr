import SwiftUI

enum NotebookTitle {
    // File names like "exam2_2024_student" have no spaces, so the line would break mid-word with a hyphen.
    // A zero-width space after each underscore lets it wrap there instead.
    static func wrappable(_ name: String) -> String {
        name.replacingOccurrences(of: "_", with: "_\u{200B}")
    }
}

struct PaperSample: View {
    let style: PaperStyle

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.992, green: 0.978, blue: 0.941)))
            let spacing: CGFloat = 16
            let ink = Color(red: 0.38, green: 0.43, blue: 0.44).opacity(0.18)
            switch style {
            case .blank:
                break
            case .ruled:
                var path = Path()
                for y in stride(from: spacing * 2, through: size.height, by: spacing) {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(ink), lineWidth: 1)
            case .grid:
                var path = Path()
                for x in stride(from: spacing, through: size.width, by: spacing) {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: spacing, through: size.height, by: spacing) {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(ink), lineWidth: 1)
            case .dotted:
                for x in stride(from: spacing, through: size.width, by: spacing) {
                    for y in stride(from: spacing, through: size.height, by: spacing) {
                        context.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(ink))
                    }
                }
            }
        }
        .background(Color(red: 0.992, green: 0.978, blue: 0.941))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(EtchTheme.line)
        }
    }
}

struct NameEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let prompt: String
    let onSave: (String) async -> Void
    @State private var value: String
    @FocusState private var isFocused: Bool

    init(title: String, prompt: String, initialValue: String = "", onSave: @escaping (String) async -> Void) {
        self.title = title
        self.prompt = prompt
        self.onSave = onSave
        _value = State(initialValue: initialValue)
    }

    var body: some View {
        NavigationStack {
            TextField(prompt, text: $value)
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit(save)
                .etchField()
                .padding(.horizontal, EtchTheme.Space.lg)
                .padding(.top, EtchTheme.Space.xs)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(EtchTheme.canvas)
                .onAppear { isFocused = true }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save)
                            .disabled(trimmed.isEmpty)
                    }
                }
        }
        // Sized to the one field: a taller sheet only adds empty space under it.
        .presentationDetents([.height(150)])
    }

    private var trimmed: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty else { return }
        Task { await onSave(trimmed); dismiss() }
    }
}
