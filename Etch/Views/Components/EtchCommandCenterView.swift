import SwiftUI

struct EtchCommandCenterView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var selectedIntent: EtchIntent?
    @FocusState private var searchFocused: Bool
    @AccessibilityFocusState private var searchAccessibilityFocused: Bool

    private var suggestions: [EtchSuggestion] { store.suggestions(limit: 3) }

    private var availableActions: [EtchIntent] {
        PredictionEngine.applicableIntents(for: store.currentPredictionContext)
    }

    private var filteredActions: [EtchIntent] {
        guard !query.isEmpty else {
            let suggested = Set(suggestions.map(\.intent))
            return availableActions.filter { !suggested.contains($0) }
        }
        return availableActions.filter {
            $0.title.localizedStandardContains(query) ||
                $0.subtitle.localizedStandardContains(query) ||
                $0.rawValue.localizedStandardContains(query)
        }
    }

    private var visibleActions: [EtchIntent] {
        if query.isEmpty {
            return Array(suggestions.map(\.intent) + filteredActions).uniqued()
        }
        return filteredActions
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                backdrop
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)

                commandPanel
                    .frame(
                        width: panelWidth(for: geometry.size),
                        height: panelHeight(for: geometry.size)
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 16 : 32)
            }
            .ignoresSafeArea()
        }
        .onAppear {
            selectedIntent = visibleActions.first
            searchFocused = true
            searchAccessibilityFocused = true
        }
        .onChange(of: query) { _, _ in selectedIntent = visibleActions.first }
        .onKeyPress(.downArrow) {
            moveSelection(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
        .onKeyPress(.return) {
            guard let selectedIntent else { return .ignored }
            perform(selectedIntent)
            return .handled
        }
    }

    private var backdrop: some View {
        Group {
            if reduceTransparency {
                Color.black.opacity(0.38)
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(0.12))
            }
        }
    }

    private var commandPanel: some View {
        VStack(spacing: 0) {
            searchField
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if query.isEmpty, !suggestions.isEmpty {
                            sectionLabel("Suggested")
                            ForEach(suggestions) { suggestion in
                                actionRow(
                                    suggestion.intent,
                                    reason: suggestion.reason,
                                    isSuggested: true
                                )
                            }
                        }

                        if !filteredActions.isEmpty {
                            sectionLabel(query.isEmpty ? "All actions" : "Results")
                            ForEach(filteredActions) { intent in
                                actionRow(intent, reason: intent.subtitle, isSuggested: false)
                            }
                        } else if !query.isEmpty {
                            emptyResults
                        }
                    }
                    .id(query.isEmpty ? "suggested-actions" : "filtered-actions")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .scrollDismissesKeyboard(.never)
                .onChange(of: selectedIntent) { _, intent in
                    guard let intent else { return }
                    if reduceMotion {
                        proxy.scrollTo(intent, anchor: .center)
                    } else {
                        withAnimation(.easeOut(duration: 0.14)) {
                            proxy.scrollTo(intent, anchor: .center)
                        }
                    }
                }
            }

            if !dynamicTypeSize.isAccessibilitySize {
                Divider()
                keyboardFooter
            }
        }
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(EtchTheme.panel)
            } else {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(EtchTheme.panel.opacity(0.76))
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(EtchTheme.ink.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(reduceTransparency ? 0 : 0.18), radius: 34, y: 18)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Center")
        .accessibilityIdentifier("CommandCenter")
        .accessibilityAction(.escape, close)
    }

    private var searchField: some View {
        HStack(spacing: 11) {
            Image(systemName: "command")
                .font(.body.weight(.semibold))
                .foregroundStyle(EtchTheme.accent)
                .accessibilityHidden(true)
            TextField("Search actions", text: $query)
                .focused($searchFocused)
                .accessibilityFocused($searchAccessibilityFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { if let selectedIntent { perform(selectedIntent) } }
                .onKeyPress(.escape) {
                    close()
                    return .handled
                }
                .accessibilityLabel("Search actions")
                .accessibilityIdentifier("CommandCenterSearch")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(EtchTheme.muted)
                    .accessibilityLabel("Clear search")
            }

            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .background {
                        Circle()
                            .fill(EtchTheme.ink.opacity(0.07))
                            .frame(width: 32, height: 32)
                    }
            }
            .buttonStyle(.plain)
            .foregroundStyle(EtchTheme.ink)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close Command Center")
            .accessibilityHint("Returns to your workspace")
            .accessibilityIdentifier("CommandCenterClose")
        }
        .padding(.leading, 18)
        .padding(.trailing, 8)
        .frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 68 : 58)
        .background(EtchTheme.canvas.opacity(reduceTransparency ? 1 : 0.72))
    }

    private func actionRow(_ intent: EtchIntent, reason: String, isSuggested: Bool) -> some View {
        Button { perform(intent) } label: {
            HStack(spacing: 12) {
                Image(systemName: intent.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(selectedIntent == intent || isSuggested ? EtchTheme.accent : EtchTheme.ink)
                    .frame(width: 38, height: 38)
                    .background(
                        (selectedIntent == intent || isSuggested ? EtchTheme.accent : EtchTheme.ink).opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(intent.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(EtchTheme.ink)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(EtchTheme.muted)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                Spacer()
                if let hint = intent.keyboardHint, !dynamicTypeSize.isAccessibilitySize {
                    Text(hint)
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(EtchTheme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(EtchTheme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                if selectedIntent == intent {
                    Image(systemName: "arrow.turn.down.left")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(EtchTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(intent.title). \(reason)")
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 64 : 54)
            .contentShape(Rectangle())
            .background {
                if selectedIntent == intent {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(EtchTheme.accent.opacity(reduceTransparency ? 0.2 : 0.14))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(EtchTheme.accent.opacity(0.34), lineWidth: 1)
                        }
                }
            }
        }
        .buttonStyle(.plain)
        .id(intent)
        .onHover { hovering in
            if hovering { selectedIntent = intent }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(intent.title). \(reason)")
        .accessibilityValue(selectedIntent == intent ? "Selected" : "")
        .accessibilityHint(intent.keyboardHint.map { "Keyboard shortcut \($0)" } ?? "Runs this action")
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(EtchTheme.muted)
            .textCase(.uppercase)
            .tracking(0.6)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private var emptyResults: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.title3)
                .foregroundStyle(EtchTheme.muted)
            Text("No actions found")
                .font(.body.weight(.semibold))
                .foregroundStyle(EtchTheme.ink)
            Text("Try a shorter search.")
                .font(.caption)
                .foregroundStyle(EtchTheme.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .accessibilityElement(children: .combine)
    }

    private var keyboardFooter: some View {
        HStack(spacing: 14) {
            Label("Move", systemImage: "arrow.up.arrow.down")
            Label("Run", systemImage: "return")
            Spacer(minLength: 0)
            Text("esc")
                .font(.caption.monospaced().weight(.medium))
            Text("close")
        }
        .font(.caption)
        .foregroundStyle(EtchTheme.muted)
        .padding(.horizontal, 18)
        .frame(minHeight: 38)
        .accessibilityHidden(true)
    }

    private func moveSelection(by offset: Int) {
        let actions = visibleActions
        guard !actions.isEmpty else { return }
        let currentIndex = selectedIntent.flatMap { actions.firstIndex(of: $0) } ?? 0
        selectedIntent = actions[(currentIndex + offset + actions.count) % actions.count]
    }

    private func panelWidth(for size: CGSize) -> CGFloat {
        let inset: CGFloat = dynamicTypeSize.isAccessibilitySize ? 32 : 64
        return min(dynamicTypeSize.isAccessibilitySize ? 720 : 660, max(0, size.width - inset))
    }

    private func panelHeight(for size: CGSize) -> CGFloat {
        let availableHeight = max(0, size.height - (dynamicTypeSize.isAccessibilitySize ? 32 : 80))
        let rowHeight: CGFloat = dynamicTypeSize.isAccessibilitySize ? 70 : 58
        let sectionCount: CGFloat = query.isEmpty && !suggestions.isEmpty ? 2 : 1
        let desiredHeight = (dynamicTypeSize.isAccessibilitySize ? 108 : 98)
            + CGFloat(visibleActions.count) * rowHeight
            + sectionCount * 30
        return min(availableHeight, min(dynamicTypeSize.isAccessibilitySize ? 760 : 620, max(280, desiredHeight)))
    }

    private func close() {
        searchFocused = false
        searchAccessibilityFocused = false
        store.isCommandCenterPresented = false
    }

    private func perform(_ intent: EtchIntent) {
        close()
        Task { await store.performIntent(intent) }
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
