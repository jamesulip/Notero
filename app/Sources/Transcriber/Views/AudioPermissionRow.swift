import AppKit
import SwiftUI
import TranscriberEngine

typealias MicrophonePermissionRow = AudioPermissionRow<MicrophoneAccess>
typealias SystemAudioPermissionRow = AudioPermissionRow<SystemAudioAccess>

protocol AudioPermission: Sendable {
    static var current: Self { get }
    static func request() async -> Self
    static var systemSettingsURL: URL { get }
    static var title: String { get }
    var label: String { get }
    var detail: String { get }
    var canRequest: Bool { get }
    var needsSystemSettings: Bool { get }
    var indicator: (symbol: String, tint: Color) { get }
}

extension MicrophoneAccess: AudioPermission {
    static var title: String { "Microphone access" }
    var indicator: (symbol: String, tint: Color) {
        switch self {
        case .granted: ("checkmark.circle.fill", .green)
        case .notDetermined: ("questionmark.circle", .secondary)
        case .denied: ("exclamationmark.triangle.fill", .orange)
        case .restricted: ("lock.fill", .orange)
        }
    }
}

extension SystemAudioAccess: AudioPermission {
    static var title: String { "System audio access" }
    var indicator: (symbol: String, tint: Color) {
        switch self {
        case .granted: ("checkmark.circle.fill", .green)
        case .notDetermined, .unknown: ("questionmark.circle", .secondary)
        case .denied: ("exclamationmark.triangle.fill", .orange)
        }
    }
}

/// macOS prompts only once. After denial, direct the user to the matching
/// Settings pane and recheck access when the app becomes active again.
struct AudioPermissionRow<Access: AudioPermission>: View {
    @State private var access = Access.current
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // One line when it fits, the state and button on a second line in
            // a narrow window.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    title
                    Spacer(minLength: 8)
                    status.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    status
                }
            }

            Text(access.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        // Re-read on activation, so granting it in System Settings and coming
        // back shows the new state instead of the stale one.
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification
        )) { _ in
            access = .current
        }
        .onAppear { access = .current }
    }

    private var title: some View {
        HStack(spacing: 7) {
            Image(systemName: access.indicator.symbol)
                .foregroundStyle(access.indicator.tint)
            Text(Access.title)
        }
        .fixedSize()
    }

    private var status: some View {
        HStack(spacing: 7) {
            Text(access.label)
                .foregroundStyle(.secondary)
            action
        }
    }

    @ViewBuilder
    private var action: some View {
        if access.canRequest {
            Button("Ask Permission") {
                asking = true
                Task {
                    access = await Access.request()
                    asking = false
                }
            }
            .disabled(asking)
        } else if access.needsSystemSettings {
            Button("Open System Settings") {
                NSWorkspace.shared.open(Access.systemSettingsURL)
            }
        }
    }
}
