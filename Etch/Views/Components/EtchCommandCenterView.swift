import SwiftUI

struct EtchCommandCenterView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedIntent: EtchIntent?
    @FocusState private var searchFocused: Bool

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

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField

                ScrollViewReader { proxy in
                    List {
                        if query.isEmpty, !suggestions.isEmpty {
                            Section("Suggested") {
                                ForEach(suggestions) { suggestion in
                                    actionRow(
                                        suggestion.intent,
                                        reason: suggestion.reason,
                                        isSuggested: true
                                    )
                                }
                            }
                        }

                        Section(query.isEmpty ? "All Actions" : "Results") {
                            ForEach(filteredActions) { intent in
                                actionRow(intent, reason: intent.subtitle, isSuggested: false)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onChange(of: selectedIntent) { _, intent in
                        if let intent { withAnimation { proxy.scrollTo(intent, anchor: .center) } }
                    }
                }
            }
            .background(EtchTheme.panel)
            .navigationTitle("Command Center")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .presentationDetents([.height(560), .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            selectedIntent = suggestions.first?.intent ?? availableActions.first
            searchFocused = true
        }
        .onChange(of: query) { _, _ in selectedIntent = filteredActions.first }
        .onKeyPress(.downArrow) {
            moveSelection(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(by: -1)
            return .handled
        }
    }

    private var searchField: some View {
        HStack(spacing: 12) {
            Image(systemName: "command")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(EtchTheme.accent)
                .accessibilityHidden(true)
            TextField("Search actions", text: $query)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { if let selectedIntent { perform(selectedIntent) } }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(EtchTheme.muted)
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .background(EtchTheme.canvas)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func actionRow(_ intent: EtchIntent, reason: String, isSuggested: Bool) -> some View {
        Button { perform(intent) } label: {
            HStack(spacing: 14) {
                Image(systemName: intent.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isSuggested ? EtchTheme.accent : EtchTheme.ink)
                    .frame(width: 40, height: 40)
                    .background((isSuggested ? EtchTheme.accent : EtchTheme.ink).opacity(0.08), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 2) {
                    Text(intent.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(EtchTheme.ink)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(EtchTheme.muted)
                        .lineLimit(1)
                }
                Spacer()
                if let hint = intent.keyboardHint {
                    Text(hint)
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(EtchTheme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(EtchTheme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
                if selectedIntent == intent {
                    Image(systemName: "return")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(EtchTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(intent)
        .listRowBackground(selectedIntent == intent ? EtchTheme.accent.opacity(0.09) : Color.clear)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(intent.title). \(reason)")
        .accessibilityHint(intent.keyboardHint.map { "Keyboard shortcut \($0)" } ?? "Runs this action")
    }

    private func moveSelection(by offset: Int) {
        let actions = query.isEmpty
            ? Array(suggestions.map(\.intent) + availableActions).uniqued()
            : filteredActions
        guard !actions.isEmpty else { return }
        let currentIndex = selectedIntent.flatMap { actions.firstIndex(of: $0) } ?? 0
        selectedIntent = actions[(currentIndex + offset + actions.count) % actions.count]
    }

    private func perform(_ intent: EtchIntent) {
        dismiss()
        Task { await store.performIntent(intent) }
    }
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
