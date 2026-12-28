import OrgoKit
import SwiftUI

/// The computer in use. Upright, it is a laptop: screen above the fold, keyboard and trackpad below. Sideways, the screen
/// fills the phone, and the keyboard comes up on request.
struct LaptopView: View {
    let connection: Connection
    let leave: () -> Void
    @State private var showsKeyboard = false

    var body: some View {
        GeometryReader { proxy in
            let area = proxy.size
            let insets = proxy.safeAreaInsets
            if area.height + insets.top + insets.bottom > area.width + insets.leading + insets.trailing {
                laptop(proxy)
            } else {
                sideways(area)
            }
        }
        .background(.black)
        .persistentSystemOverlays(.hidden)
        // The trackpad reaches the bottom edge, so one swipe there must not leave the app.
        .defersSystemGestures(on: .bottom)
        .statusBarHidden()
    }

    private func laptop(_ proxy: GeometryProxy) -> some View {
        // The crease is reported only while the phone is partly folded. Flat, or on the outer screen, split by shape.
        let crease = proxy.reservedRegions(kind: .division).first { $0.isActive && $0.frame.width > $0.frame.height }?.frame
        let split = crease?.minY ?? min(proxy.size.width * 0.72, proxy.size.height * 0.5)
        let screen = CGSize(width: proxy.size.width, height: max(split, 0))
        // On the outer screen the camera keeps one whole side clear, but it sits beside the desktop, not the keyboard.
        let (left, right) = (proxy.safeAreaInsets.leading, proxy.safeAreaInsets.trailing)
        let spareBottom = max(proxy.safeAreaInsets.bottom - 8, 0)
        let base = proxy.size.height + spareBottom - split - (crease?.height ?? 0)
        let hasButtons = connection.trackpad.showsButtons
        return VStack(spacing: 0) {
            display.frame(height: screen.height)
            Color.clear.frame(height: crease?.height ?? 0)
            VStack(spacing: 8) {
                ControlStrip(connection: connection, screenSpace: screen, leave: leave)
                Keyboard(connection: connection)
                TrackpadArea(connection: connection)
                    .frame(width: (proxy.size.width + left + right) * 0.64, height: min(max(base * (hasButtons ? 0.35 : 0.3), 80), 200))
            }
            .padding(6)
            .frame(maxHeight: .infinity)
            .padding(.leading, -left)
            .padding(.trailing, -right)
        }
        .padding(.bottom, -spareBottom)
    }

    private func sideways(_ area: CGSize) -> some View {
        VStack(spacing: 6) {
            display.overlay(alignment: .topTrailing) {
                HStack {
                    Button(showsKeyboard ? "Hide keyboard" : "Show keyboard", systemImage: showsKeyboard ? "keyboard.chevron.compact.down" : "keyboard") {
                        withAnimation(.snappy) { showsKeyboard.toggle() }
                    }
                    ComputerMenu(connection: connection, screenSpace: area, leave: leave)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .padding(10)
            }
            if showsKeyboard {
                Keyboard(connection: connection)
                    .frame(height: min(area.height * 0.46, 250))
                    .padding(.horizontal, 6)
                    .transition(.move(edge: .bottom))
            }
        }
    }

    private var display: some View {
        RemoteScreen(connection: connection)
            .overlay { StatusOverlay(connection: connection) }
    }
}

/// The trackpad, with its two click buttons under it.
private struct TrackpadArea: View {
    let connection: Connection

    var body: some View {
        let hasButtons = connection.trackpad.showsButtons
        VStack(spacing: 3) {
            Trackpad(connection: connection)
                .clipShape(.rect(topLeadingRadius: 14, bottomLeadingRadius: hasButtons ? 4 : 14, bottomTrailingRadius: hasButtons ? 4 : 14, topTrailingRadius: 14, style: .continuous))
            if hasButtons {
                HStack(spacing: 3) {
                    ClickButton(connection: connection, holder: .leftButton)
                        .clipShape(.rect(topLeadingRadius: 4, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 4, style: .continuous))
                    ClickButton(connection: connection, holder: .rightButton)
                        .clipShape(.rect(topLeadingRadius: 4, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 4, style: .continuous))
                }
                .frame(height: 44)
            }
        }
    }
}

/// The slim row above the keyboard.
struct ControlStrip: View {
    let connection: Connection
    let screenSpace: CGSize
    let leave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(connection.state == .live ? .green : .orange)
                .frame(width: 7, height: 7)
                .accessibilityLabel(connection.state == .live ? "Connected" : "Not connected")
            Text(connection.notice ?? connection.title).lineLimit(1)
            Spacer()
            PasteButton(payloadType: String.self) { texts in
                Task { @MainActor in if let text = texts.first { connection.paste(text) } }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            ComputerMenu(connection: connection, screenSpace: screenSpace, leave: leave)
                .labelStyle(.iconOnly)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

struct ComputerMenu: View {
    let connection: Connection
    let screenSpace: CGSize
    let leave: () -> Void
    @State private var confirmsFit = false
    @State private var showsTrackpad = false

    var body: some View {
        Menu("Computer", systemImage: "ellipsis.circle") {
            Button("Trackpad", systemImage: "hand.point.up.left") { showsTrackpad = true }
            if connection.canResize, connection.usesOrgo {
                Button("Fit Screen to Duo", systemImage: "arrow.up.left.and.arrow.down.right") { confirmsFit = true }
            }
            Button("Reconnect", systemImage: "arrow.clockwise") { connection.retry() }
            Button("All Computers", systemImage: "square.grid.2x2", action: leave)
        }
        .confirmationDialog("Change this computer's screen size?", isPresented: $confirmsFit, titleVisibility: .visible) {
            Button("Fit to Duo") { connection.fitScreen(to: screenSpace) }
        } message: {
            Text("Anyone else using \(connection.title), including agents, will see the new size.")
        }
        .sheet(isPresented: $showsTrackpad) { TrackpadSettingsView(settings: connection.trackpad, os: connection.os) }
    }
}

struct StatusOverlay: View {
    let connection: Connection

    var body: some View {
        switch connection.state {
        case .live:
            EmptyView()
        case .working(let message):
            VStack(spacing: 12) {
                ProgressView()
                Text(message)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.6))
        case .stopped(let message):
            VStack(spacing: 14) {
                Text(message).multilineTextAlignment(.center)
                Button("Connect Again") { connection.retry() }.buttonStyle(.glass)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.75))
        }
    }
}
