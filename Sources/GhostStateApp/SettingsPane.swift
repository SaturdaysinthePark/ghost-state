import AppKit
import SwiftUI

/// A page of Settings.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, memory, folders, notifications, huggingFace, updates, commandLine
    var id: SettingsPane { self }
    var title: String {
        switch self {
        case .general: "General"
        case .memory: "Memory"
        case .folders: "Model Folders"
        case .notifications: "Notifications"
        case .huggingFace: "Hugging Face"
        case .updates: "Updates"
        case .commandLine: "Command Line"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .memory: "memorychip"
        case .folders: "folder"
        case .notifications: "bell"
        case .huggingFace: "heart"
        case .updates: "arrow.triangle.2.circlepath"
        case .commandLine: "terminal"
        }
    }
    /// The same colours the main window's menu uses.
    var tint: Color {
        switch self {
        case .general: SidebarItem.compare.tint
        case .memory: SidebarItem.overview.tint
        case .folders: SidebarItem.models.tint
        case .notifications: SidebarItem.discover.tint
        case .huggingFace: SidebarItem.images.tint
        case .updates: SidebarItem.chat.tint
        case .commandLine: Color(red: 0.13, green: 0.14, blue: 0.17)
        }
    }
}

/// The left side of Settings: every page, with how it is set now under its name.
struct SettingsSidebar: View {
    @Binding var selection: SettingsPane
    let state: (SettingsPane) -> String
    @FocusState private var focused: Bool
    static let width: CGFloat = 216

    var body: some View {
        // No scroll view under the clear title bar: see `Sidebar`. `--check` clicks every row.
        VStack(alignment: .leading, spacing: 2) {
            Color.clear.frame(height: 42)
            ForEach(SettingsPane.allCases) { pane in
                SettingsRow(pane: pane, state: state(pane), selected: selection == pane) { selection = pane }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(width: Self.width)
        .focusable().focused($focused).focusEffectDisabled()
        .onMoveCommand { move in
            let all = SettingsPane.allCases
            guard let i = all.firstIndex(of: selection) else { return }
            if move == .up, i > 0 { selection = all[i - 1] }
            if move == .down, i < all.count - 1 { selection = all[i + 1] }
        }
    }
}

private struct SettingsRow: View {
    let pane: SettingsPane
    let state: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: pane.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? .white.opacity(0.2) : pane.tint))
                VStack(alignment: .leading, spacing: 0) {
                    Text(pane.title).fontWeight(.medium).foregroundStyle(selected ? .white : Spectral.ink)
                    Text(state).font(.caption).foregroundStyle(selected ? .white.opacity(0.9) : Spectral.inkSecondary).truncationMode(.middle)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: 42)
            .background {
                if selected { SelectedDots().clipShape(shape) } else if hovering { shape.fill(Spectral.hairline) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(pane.title)
        .accessibilityValue(state)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Lets the sidebar reach the top of the window, behind its close button.
struct ClearTitleBar: NSViewRepresentable {
    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
        }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}
}
