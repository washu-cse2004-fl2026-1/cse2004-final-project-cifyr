import SwiftUI

// Form controls lettered in pencil on paper, so a settings page reads like a notebook page rather than a stock list.
// Every control takes a title written above or beside it and keeps a 44 pt finger target.

// A heading in the index's style ("math ———") with its controls under it and a pencilled note at the end.
struct GraphiteFormSection<Content: View>: View {
    let title: String
    var note: String?
    var noteID: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(title.lowercased())
                    .font(.graphiteLabel(size: 22, relativeTo: .title3))
                    .foregroundStyle(GraphitePalette.graphite)
                    .fixedSize()
                SketchLine(seed: "form-heading-\(title)", lineWidth: 0.8, ink: .faint, roughness: 0.3)
                    .frame(height: 6)
            }
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
            content
            if let note {
                Text(note)
                    .font(.graphiteSmall)
                    .foregroundStyle(GraphitePalette.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(noteID ?? "")
            }
        }
    }
}

// A line to write on: the title above, the text on a pencil rule.
struct GraphiteTextField: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var isSecure = false
    var keyboard: UIKeyboardType = .default
    // On the field itself, so UI tests reach it as a text field rather than its label.
    var identifier = ""
    var onSubmit: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.lowercased())
                .font(.graphiteLabel(size: 16, relativeTo: .footnote))
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .accessibilityHidden(true)
            field
                .font(.graphiteLabel(size: 19))
                .foregroundStyle(GraphitePalette.graphite)
                .tint(GraphitePalette.pencilBlue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(keyboard)
                .submitLabel(.done)
                .onSubmit(onSubmit)
                .frame(minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
                .overlay(alignment: .bottom) {
                    SketchLine(from: UnitPoint(x: 0, y: 0.5), to: UnitPoint(x: 1, y: 0.4), seed: "field-\(title)",
                               lineWidth: 1.1, ink: .graphiteSoft, roughness: 0.4)
                        .frame(height: 6)
                        .offset(y: 2)
                }
        }
    }

    @ViewBuilder private var field: some View {
        let prompt = Text(prompt).foregroundStyle(GraphitePalette.faint)
        if isSecure {
            SecureField("", text: $text, prompt: prompt)
        } else {
            TextField("", text: $text, prompt: prompt)
        }
    }
}

// A pencilled box that's ticked when on. The whole row is the target, as with a switch.
struct GraphiteToggle: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 14) {
                Text(title)
                    .font(.graphiteLabel(size: 18))
                    .foregroundStyle(GraphitePalette.graphite)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 12)
                ZStack {
                    SketchRoundedRect(cornerRadius: 5, seed: "toggle-box-\(title)", lineWidth: 1.3, ink: .graphiteSoft)
                    if isOn {
                        GraphiteSketchView(seed: "toggle-tick-\(title)", ink: .pencilBlue) { pen, size in
                            let w = size.width, h = size.height
                            pen.line(w * 0.18, h * 0.52, w * 0.42, h * 0.78, width: 2, roughness: 0.3)
                            pen.line(w * 0.42, h * 0.78, w * 0.9, h * 0.1, width: 2, roughness: 0.3)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(width: 26, height: 26)
                .animation(.snappy(duration: 0.15), value: isOn)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

// A drop-down: the title above, the chosen option on a pencilled card with a drawn chevron, a menu of the rest.
struct GraphiteMenuPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var identifier = ""

    private var chosenTitle: String { options.first { $0.value == selection }?.title ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.lowercased())
                .font(.graphiteLabel(size: 16, relativeTo: .footnote))
                .foregroundStyle(GraphitePalette.graphiteSoft)
                .accessibilityHidden(true)
            Menu {
                ForEach(options, id: \.value) { option in
                    Button { selection = option.value } label: {
                        if option.value == selection {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(chosenTitle)
                        .font(.graphiteLabel(size: 19))
                        .foregroundStyle(GraphitePalette.graphite)
                    Spacer(minLength: 8)
                    GraphiteSketchView(seed: "picker-chevron-\(title)", ink: .graphiteSoft) { pen, size in
                        let w = size.width, h = size.height
                        pen.line(w * 0.1, h * 0.3, w * 0.5, h * 0.72, width: 1.4, roughness: 0.3)
                        pen.line(w * 0.5, h * 0.72, w * 0.9, h * 0.3, width: 1.4, roughness: 0.3)
                    }
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: 360, minHeight: 46)
                .background(GraphitePalette.sheet, in: RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous))
                .overlay { SketchRoundedRect(cornerRadius: EtchTheme.Radius.control, seed: "picker-\(title)", lineWidth: 1.2, ink: .graphiteSoft) }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(chosenTitle)
            .accessibilityIdentifier(identifier)
        }
    }
}

// A lettered action with a pencilled underline; destructive ones are in red pencil.
struct GraphiteFormButton: View {
    let title: String
    var icon: GraphiteIconName?
    var isDestructive = false
    var isEnabled = true
    let action: () -> Void

    private var ink: GraphiteInk { isDestructive ? .pencilRed : .pencilBlue }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon {
                    GraphiteIcon(icon, size: 22, ink: ink, seed: "form-button-\(title)")
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                }
                Text(title.lowercased())
                    .font(.graphiteLabel(size: 18))
                    .foregroundStyle(ink.color)
                    .graphiteUnderline(seed: "form-button-line-\(title)", lineWidth: 1, offset: 1, ink: ink)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }
}

// A fact lettered in plain graphite, such as "key saved on this iPad".
struct GraphiteFormNote: View {
    let text: String
    var isProblem = false

    var body: some View {
        Text(text)
            .font(.graphiteLabel(size: 17))
            .foregroundStyle(isProblem ? GraphitePalette.pencilRed : GraphitePalette.graphiteSoft)
            .fixedSize(horizontal: false, vertical: true)
    }
}
