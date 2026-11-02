import SwiftUI

// Arc-style sidebar that slides over the page: every notebook one tap away, most recent first, without leaving the page.
struct NotebookSwitcherView: View {
    @EnvironmentObject private var store: AppStore
    let currentNotebookID: UUID
    let onSwitch: (UUID) -> Void
    let onNewNotebook: () -> Void
    let onLibrary: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: EtchTheme.Space.sm) {
            HStack(spacing: 8) {
                Text("Notebooks")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(EtchTheme.ink)
                Spacer()
                // Flat inside the panel: only top-level surfaces float.
                Button(action: onLibrary) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(EtchTheme.ink)
                        .frame(width: 36, height: 36)
                        .background(EtchTheme.panel, in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open the library")
                .accessibilityIdentifier("switcher-library")
            }

            Button(action: onNewNotebook) {
                Label("New notebook", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(EtchTheme.accent)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 12)
                    // An action, not a state: no fill, so it can't be mistaken for the selected notebook below.
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("switcher-new-notebook")

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(notebooks) { notebook in
                        Button {
                            if notebook.id == currentNotebookID { onClose() } else { onSwitch(notebook.id) }
                        } label: {
                            row(for: notebook)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("switcher-notebook")
                        .accessibilityLabel(notebook.name)
                        .accessibilityAddTraits(notebook.id == currentNotebookID ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
        .padding(EtchTheme.Space.md)
        .frame(width: 320)
        .frame(maxHeight: .infinity, alignment: .top)
        .etchFloatingCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notebook-switcher")
    }

    private var notebooks: [Notebook] {
        store.library.notebooks.sorted {
            ($0.lastOpenedAt ?? $0.updatedAt) > ($1.lastOpenedAt ?? $1.updatedAt)
        }
    }

    private func row(for notebook: Notebook) -> some View {
        let isCurrent = notebook.id == currentNotebookID
        return HStack(spacing: 12) {
            ZStack(alignment: .leading) {
                if let preview = store.notebookPreviews[notebook.id] {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFill()
                } else {
                    EtchTheme.canvas
                }
                EtchTheme.coverColor(notebook.cover)
                    .frame(width: 4)
            }
            .frame(width: 40, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(EtchTheme.line) }

            VStack(alignment: .leading, spacing: 2) {
                Text(notebook.name)
                    .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(EtchTheme.ink)
                    .lineLimit(1)
                Text(notebook.pages.count == 1 ? "1 page" : "\(notebook.pages.count) pages")
                    .font(.caption)
                    .foregroundStyle(EtchTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(
            isCurrent ? EtchTheme.accentSoft : Color.clear,
            in: RoundedRectangle(cornerRadius: EtchTheme.Radius.control, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}
