import SwiftUI
import TranscriberCore
import TranscriberStore

struct SearchView: View {
    @Environment(AppState.self) private var state
    @FocusState private var focused: Bool
    @State private var hits: [SearchHit]?
    @State private var scopes: Set<SearchScope> = Set(SearchScope.allCases)

    var body: some View {
        @Bindable var state = state

        VStack(spacing: 0) {
            if state.searchText.isEmpty {
                ContentUnavailableView {
                    Label("Search everything", systemImage: "magnifyingglass")
                } description: {
                    Text("Search transcripts, notes, action items and bookmarks. "
                         + "Use quotes for an exact phrase. Select a result to jump to that moment.")
                }
            } else if let hits {
                results(for: hits)
            } else {
                ProgressView("Searching…")
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $state.searchText, placement: .toolbar, prompt: "Search recordings")
        .searchFocused($focused)
        .onAppear {
            focused = true
            state.focusSearch = false
        }
        // Debounced: search walks every matching recording's segments, and
        // running that per keystroke makes typing feel like wading.
        .task(id: state.searchText) {
            hits = nil
            guard !state.searchText.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            await runSearch()
        }
        .onChange(of: state.focusSearch) { _, wanted in
            if wanted { focused = true; state.focusSearch = false }
        }
    }

    private func results(for hits: [SearchHit]) -> some View {
        let visible = hits.filter { scopes.contains($0.scope) }
        return VStack(spacing: 0) {
            HStack {
                Text("\(visible.count) result\(visible.count == 1 ? "" : "s")")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Spacer()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        scopeToggles
                    }
                    .toggleStyle(.button)
                    .buttonStyle(.accessoryBar)
                    .font(.caption)
                    .fixedSize()
                    Menu("Filters", systemImage: "line.3.horizontal.decrease.circle") {
                        scopeToggles
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
            // Leave the filters within reach even when they hide every hit.
            Group {
                if hits.isEmpty {
                    ContentUnavailableView.search(text: state.searchText)
                } else if visible.isEmpty {
                    ContentUnavailableView {
                        Label("No results in these filters", systemImage: "line.3.horizontal.decrease.circle")
                    } actions: {
                        Button("Show All Results") { scopes = Set(SearchScope.allCases) }
                    }
                } else {
                    resultList(visible)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var scopeToggles: some View {
        ForEach(SearchScope.allCases, id: \.self) { scope in
            Toggle(scope.label, isOn: Binding(
                get: { scopes.contains(scope) },
                set: { on in
                    if on { scopes.insert(scope) } else { scopes.remove(scope) }
                }
            ))
        }
    }

    private func resultList(_ visible: [SearchHit]) -> some View {
        List(visible) { hit in
            Button {
                state.open(hit)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(hit.recordingTitle)
                            .font(.callout.weight(.medium))
                        if let ms = hit.atMs {
                            Text(TimeFormat.short(ms: ms))
                                .font(.system(.caption, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.tint)
                        }
                        Text(hit.scope.label)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.quaternary))
                        Spacer()
                        Text(hit.recordingDate, style: .date)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    HighlightedText(text: hit.snippet, highlights: hit.highlights)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, 3)
        }
        .listStyle(.inset)
    }

    /// Off the main actor: a library with a long meeting in it made each
    /// search a half-second stall of the window. The answer is dropped if the
    /// text moved on while it ran.
    private func runSearch() async {
        let query = state.searchText
        let found = (try? await SearchReader.search(query, in: state.container)) ?? []
        guard !Task.isCancelled, query == state.searchText else { return }
        hits = found
    }
}
