import OrgoKit
import SwiftUI

struct ComputersView: View {
    let model: AppModel
    @State private var confirmsSignOut = false

    var body: some View {
        NavigationStack {
            List {
                if let problem = model.problem {
                    Text(problem).foregroundStyle(.red)
                }
                ForEach(model.computers) { computer in
                    Button { model.open(computer) } label: { row(computer) }
                        .disabled(computer.system == nil)
                }
            }
            .overlay {
                if model.computers.isEmpty, model.problem == nil {
                    if model.isLoading {
                        ProgressView()
                    } else {
                        ContentUnavailableView("No computers", systemImage: "desktopcomputer", description: Text("Create one on orgo.ai, then pull to refresh."))
                    }
                }
            }
            .navigationTitle("Computers")
            .toolbar {
                Button("Remove API Key", systemImage: "key.slash") { confirmsSignOut = true }
                    .confirmationDialog("Remove your Orgo key from this phone?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                        Button("Remove Key", role: .destructive, action: model.signOut)
                    }
            }
            .refreshable { await model.refresh() }
            .task { await model.computers.isEmpty ? model.reopenLast() : model.refresh() }
        }
    }

    private func icon(_ system: OperatingSystem?) -> String {
        switch system {
        case .linux: "desktopcomputer"
        case .windows: "pc"
        case .mac: "macmini"
        case nil: "iphone"
        }
    }

    private func row(_ computer: Computer) -> some View {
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
