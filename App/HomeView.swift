import OrgoKit
import SwiftUI

struct HomeView: View {
    let model: AppModel
    @State private var editing: ConnectionProfile?
    @State private var adding: ConnectionProfile?
    @State private var signingIn = false
    @State private var confirmsSignOut = false
    @State private var help: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Direct VNC") {
                    ForEach(model.profiles.filter { $0.kind == .direct }) { profile in
                        Button { open(profile) } label: { directRow(profile) }
                            .swipeActions {
                                Button("Edit") { editing = profile }
                                Button("Delete", role: .destructive) { model.delete(profile) }
                            }
                    }
                    Button("Add Direct VNC", systemImage: "plus") { adding = .macMini() }
                }
                Section("Orgo") {
                    if model.hasKey {
                        if let problem = model.problem {
                            Text(problem).foregroundStyle(.red)
                        }
                        ForEach(model.computers) { computer in
                            Button { model.open(computer) } label: { orgoRow(computer) }
                                .disabled(computer.system == nil)
                        }
                        if model.computers.isEmpty, model.problem == nil {
                            if model.isLoading { ProgressView() } else { Text("No computers").foregroundStyle(.secondary) }
                        }
                    } else {
                        Button("Sign in to Orgo") { signingIn = true }
                    }
                }
            }
            .navigationTitle("Computers")
            .toolbar {
                Button("Help", systemImage: "questionmark.circle") {
                    help = "Direct VNC reaches a Mac over Tailscale or the local network. Use the Mac account name and password, or a VNC password if Screen Sharing asks for one. Orgo still uses your API key."
                }
                if model.hasKey {
                    Button("Remove API Key", systemImage: "key.slash") { confirmsSignOut = true }
                }
            }
            .confirmationDialog("Remove your Orgo key from this phone?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Remove Key", role: .destructive, action: model.signOut)
            }
            .refreshable { await model.refresh() }
            .task {
                await model.reopenLast()
                if model.hasKey { await model.refresh() }
            }
            .sheet(item: $editing) { profile in
                ProfileEditor(model: model, profile: profile)
            }
            .sheet(item: $adding) { profile in
                ProfileEditor(model: model, profile: profile)
            }
            .sheet(isPresented: $signingIn) {
                KeyEntryView(model: model)
            }
            .overlay {
                if let help {
                    HelpPopup(text: help) { self.help = nil }
                }
            }
        }
    }

    private func open(_ profile: ConnectionProfile) {
        if profile.username.isEmpty, Keychain.vncPassword(for: profile.id) == nil {
            editing = profile
        } else {
            model.open(profile)
        }
    }

    private func directRow(_ profile: ConnectionProfile) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "macmini").frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name)
                Text("\(profile.host):\(profile.port)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }

    private func icon(_ system: OperatingSystem?) -> String {
        switch system {
        case .linux: "desktopcomputer"
        case .windows: "pc"
        case .mac: "macmini"
        case nil: "iphone"
        }
    }

    private func orgoRow(_ computer: Computer) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(computer.system)).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(computer.name)
                Text(computer.system == nil ? "Phones can't be opened here" : computer.workspace)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(computer.isRunning ? "Running" : computer.status.capitalized)
                .font(.footnote)
                .foregroundStyle(computer.isRunning ? .green : .secondary)
        }
        .contentShape(.rect)
    }
}

struct ProfileEditor: View {
    let model: AppModel
    @State var profile: ConnectionProfile
    @State private var password = ""
    @State private var portText = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $profile.name)
                    TextField("Host", text: $profile.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Port", text: $portText)
                        .keyboardType(.numberPad)
                    TextField("Mac user name", text: $profile.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                } footer: {
                    Text("The password stays in this phone's Keychain. Leave the user name empty only if the Mac uses a VNC password.")
                }
            }
            .navigationTitle(profile.name.isEmpty ? "Direct VNC" : profile.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!canSave)
                }
            }
            .onAppear {
                portText = String(profile.port == 0 ? ConnectionProfile.macMiniPort : profile.port)
                if profile.host.isEmpty { profile.host = ConnectionProfile.macMiniHost }
                password = Keychain.vncPassword(for: profile.id) ?? ""
            }
        }
        .tint(.white)
    }

    private var canSave: Bool {
        !profile.name.trimmingCharacters(in: .whitespaces).isEmpty
            && !profile.host.trimmingCharacters(in: .whitespaces).isEmpty
            && UInt16(portText) != nil
    }

    private func save() {
        profile.host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.username = profile.username.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.port = UInt16(portText) ?? ConnectionProfile.macMiniPort
        profile.kind = .direct
        model.save(profile, password: password)
        dismiss()
        model.open(profile)
    }
}

/// A short explanation. A tap anywhere on it puts it away.
struct HelpPopup: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            Text(text)
                .multilineTextAlignment(.center)
                .padding(22)
                .frame(maxWidth: 320)
                .background(.ultraThinMaterial, in: .rect(cornerRadius: 18))
                .padding(24)
        }
        .contentShape(.rect)
        .onTapGesture(perform: dismiss)
    }
}
