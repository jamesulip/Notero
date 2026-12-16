import SwiftData
import SwiftUI
import TranscriberCore
import TranscriberStore

struct SidebarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.modelContext) private var context
    @Query(sort: \StoredRecording.createdAt, order: .reverse)
    private var recordings: [StoredRecording]

    @State private var filter: Filter = .all
    /// The list's own selection. A set, so several rows can be picked and
    /// deleted together; `state.route` follows it whenever exactly one row is
    /// selected, and it follows `state.route` when something else navigates.
    @State private var selection: Set<Route> = []
    @State private var pendingDelete: [StoredRecording] = []
    /// The row whose title is open for editing in place.
    @State private var renaming: UUID?

    enum Filter: String, CaseIterable, Identifiable {
        case all, active, favorites, meetings
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return "All"
            case .active: return "Active"
            case .favorites: return "Favorites"
            case .meetings: return "Meetings"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            libraryHeader
            list
            footer
        }
        .onChange(of: selection) { _, picked in
            // One row is a navigation; several are a selection to act on, and
            // the detail keeps showing whatever it was showing.
            if picked.count == 1, let only = picked.first, state.route != only {
                state.route = only
            }
        }
        .onChange(of: state.route, initial: true) { _, route in
            if let route, !selection.contains(route) { selection = [route] }
            if route == nil { selection = [] }
        }
        .onChange(of: state.settings.isAdvanced) { _, advanced in
            if !advanced { filter = .all }
        }
        .onDeleteCommand { pendingDelete = selectedRecordings }
        .confirmationDialog(
            deleteTitle, isPresented: Binding(
                get: { !pendingDelete.isEmpty },
                set: { if !$0 { pendingDelete = [] } }
            ), titleVisibility: .visible
        ) {
            Button(pendingDelete.count == 1 ? "Delete" : "Delete \(pendingDelete.count) Recordings",
                   role: .destructive) {
                state.delete(pendingDelete)
                pendingDelete = []
            }
        } message: {
            Text("The app removes the audio and the transcript from this Mac. You cannot undo this.")
        }
    }

    private var list: some View {
        let visible = filtered
        return List(selection: $selection) {
            ForEach(RecordingStore.group(visible), id: \.bucket.id) { section in
                Section(section.bucket.label) {
                    ForEach(section.items) { recording in
                        HistoryRow(recording: recording, renaming: $renaming)
                            .tag(Route.recording(recording.id))
                            .contextMenu { menu(for: recording) }
                    }
                }
            }

            if visible.isEmpty {
                ContentUnavailableView {
                    Label(filter == .all ? "No recordings yet" : "No recordings match",
                          systemImage: filter == .active ? "hourglass" : "waveform")
                } description: {
                    Text(filter == .all
                         ? "Click Record, or drop an audio or video file on the window."
                         : (filter == .active ? "No recording or transcription is in progress."
                            : "No recording matches this filter."))
                }
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.sidebar)
    }

    private var filtered: [StoredRecording] {
        switch filter {
        case .all: return recordings
        case .active:
            return recordings.filter { state.progress[$0.id] != nil || $0.status.isBusy }
        case .favorites: return recordings.filter(\.isFavorite)
        case .meetings: return recordings.filter { $0.kind == .meeting }
        }
    }

    private var selectedRecordings: [StoredRecording] {
        recordings.filter { selection.contains(.recording($0.id)) }
    }

    private var deleteTitle: String {
        switch pendingDelete.count {
        case 0: return ""
        case 1: return "Delete “\(pendingDelete[0].title)”?"
        default: return "Delete \(pendingDelete.count) recordings?"
        }
    }

    // Keep this above the list so rows cannot scroll beneath the window controls.
    private var libraryHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 7) {
                Text("Recordings")
                    .font(.title3.weight(.semibold))
                if !recordings.isEmpty {
                    Text(recordings.count, format: .number)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .accessibilityLabel("\(recordings.count) recordings in the library")
                }
                Spacer(minLength: 0)
                Button {
                    state.route = .search
                    state.focusSearch = true
                } label: {
                    Label("Search recordings", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Search all recordings (⇧⌘F)")
            }

            if state.settings.isAdvanced {
                // A segmented picker clips its labels instead of reporting overflow.
                ViewThatFits(in: .horizontal) {
                    filterPicker.pickerStyle(.segmented).frame(width: 236)
                    filterPicker.pickerStyle(.menu)
                }
                .labelsHidden()
                .help("Active shows recordings in progress or in the queue")
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background { Rectangle().fill(.bar).ignoresSafeArea(edges: .top) }
    }

    private var filterPicker: some View {
        Picker("Show", selection: $filter) {
            ForEach(Filter.allCases) { Text($0.label).tag($0) }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                // The one switch between the two modes that is always on
                // screen. Settings and the View menu have the same switch.
                Button {
                    withAnimation(.snappy) { state.settings.isAdvanced.toggle() }
                } label: {
                    Label(state.settings.isAdvanced ? "Advanced mode" : "Simple mode",
                          systemImage: "slider.horizontal.3")
                        .font(.callout)
                        .lineLimit(1)
                }
                .help(state.settings.isAdvanced
                      ? "Advanced mode. Click to change to Simple mode, which has fewer controls."
                      : "Simple mode. Click to change to Advanced mode, which shows all controls.")

                Spacer()
                if state.settings.isAdvanced {
                    Button {
                        state.route = .benchmark
                    } label: {
                        Label("Benchmark", systemImage: "speedometer")
                    }
                    .help("Measure the model tiers on this Mac (⇧⌘K)")
                    .labelStyle(.iconOnly)
                }
                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings (⌘,)")
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    @ViewBuilder
    private func menu(for recording: StoredRecording) -> some View {
        Button("Rename", systemImage: "pencil") { renaming = recording.id }
        Button(recording.isFavorite ? "Remove from Favorites" : "Add to Favorites",
               systemImage: recording.isFavorite ? "star.slash" : "star") {
            recording.isFavorite.toggle()
            try? context.save()
        }
        if recording.hasAudio {
            if state.settings.isAdvanced {
                RerunItems(recording: recording)
            } else {
                Button("Transcribe Again", systemImage: "arrow.clockwise") {
                    state.retranscribe(recording)
                }
            }
            Button("Show the Audio in Finder", systemImage: "folder") {
                if let url = recording.audioURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        if recording.kind == .recording, state.settings.isAdvanced {
            Button("Make This a Meeting", systemImage: RecordingKind.meeting.symbol) {
                recording.kind = .meeting
                try? context.save()
            }
        }
        Divider()
        // Right-clicking inside a multi-selection acts on all of it; outside
        // it, on the row under the pointer alone.
        let selected = selectedRecordings
        if selected.count > 1, selected.contains(where: { $0.id == recording.id }) {
            Button("Delete \(selected.count) Recordings…", systemImage: "trash", role: .destructive) {
                pendingDelete = selected
            }
        } else {
            Button("Delete…", systemImage: "trash", role: .destructive) {
                pendingDelete = [recording]
            }
        }
    }
}

struct HistoryRow: View {
    @Environment(AppState.self) private var state
    @Environment(\.modelContext) private var context
    let recording: StoredRecording
    @Binding var renaming: UUID?

    @Environment(\.backgroundProminence) private var prominence
    @State private var draft = ""
    @FocusState private var editing: Bool

    private var isRenaming: Bool { renaming == recording.id }

    private var kindColor: Color {
        if prominence == .increased { return .white }
        switch recording.kind {
        case .meeting: return .indigo
        case .recording: return .blue
        case .note: return .orange
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: recording.kind.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(kindColor)
                .frame(width: 32, height: 32)
                .background(kindColor.opacity(0.13),
                            in: RoundedRectangle(cornerRadius: 9))
                .accessibilityLabel(recording.kind.label)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if isRenaming {
                        TextField("Title", text: $draft)
                            .textFieldStyle(.plain)
                            .focused($editing)
                            .onSubmit { commitRename() }
                            .onExitCommand { renaming = nil }
                            .onAppear {
                                draft = recording.title
                                editing = true
                            }
                            .onChange(of: editing) { _, focused in
                                // Clicking away commits, as Finder does.
                                if !focused, isRenaming { commitRename() }
                            }
                    } else {
                        Text(recording.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .help(recording.title)
                    }
                    Spacer(minLength: 0)
                    if recording.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("Favorite")
                    }
                }
                HStack(spacing: 6) {
                    if recording.durationMs > 0 {
                        let duration = Text(TimeFormat.duration(ms: recording.durationMs))
                            .monospacedDigit()
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                Text(recording.createdAt, style: .time)
                                Text("·")
                                duration
                            }
                            .fixedSize()
                            duration
                        }
                    } else {
                        Text(recording.createdAt, style: .time)
                    }
                    if let count = recording.speakers?.count, count > 1 {
                        Label("\(count)", systemImage: "person.2")
                            .labelStyle(.titleAndIcon)
                            .accessibilityLabel("\(count) speakers")
                            .fixedSize()
                    }
                    if recording.items?.isEmpty == false {
                        Image(systemName: "note.text")
                            .accessibilityLabel("Meeting items")
                    }
                    if let warning = recording.warningMessage {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityLabel(warning)
                            .help(warning)
                    }
                }
                .font(.caption)
                .lineLimit(1)
                .foregroundStyle(.secondary)

                if let progress = state.progress[recording.id] {
                    StatusChip(status: progress.status, fraction: progress.fraction,
                               remaining: progress.remaining)
                } else if state.isLive(recording.id), state.isPaused {
                    Label("Paused", systemImage: "pause.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if recording.status.isBusy {
                    // Preparing and recording are live-path states; they never
                    // get a queue entry, so they need the stored status.
                    StatusChip(status: recording.status, fraction: 0)
                } else if recording.status == .failed {
                    StatusChip(status: .failed, fraction: 0)
                } else if recording.status == .cancelled {
                    StatusChip(status: .cancelled, fraction: 0)
                }
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !isRenaming { renaming = recording.id }
        }
    }

    private func commitRename() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != recording.title {
            recording.title = trimmed
            recording.updatedAt = Date()
            RecordingStore.reindex(recording)
            try? context.save()
        }
        renaming = nil
    }
}
