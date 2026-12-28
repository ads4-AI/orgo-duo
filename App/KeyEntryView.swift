import SwiftUI

struct KeyEntryView: View {
    let model: AppModel
    @State private var key = ""
    @State private var isChecking = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("Duo Mini Mac").font(.largeTitle.bold())
            Text("Your cloud computer, as a laptop that folds.").foregroundStyle(.secondary)
            SecureField("Orgo API key", text: $key)
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(connect)
                .padding(14)
                .background(.quaternary, in: .rect(cornerRadius: 12))
            Button(action: connect) {
                Group { if isChecking { ProgressView().tint(.black) } else { Text("Connect") } }
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
            .disabled(key.isEmpty || isChecking)
            if let problem = model.problem { Text(problem).foregroundStyle(.red).multilineTextAlignment(.center) }
            Link("Get a key on orgo.ai", destination: URL(string: "https://www.orgo.ai/settings/api-keys")!)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Text("The key stays in this phone's Keychain.").font(.footnote).foregroundStyle(.tertiary)
            Button("Cancel") { dismiss() }
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 380)
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(.black)
    }

    private func connect() {
        guard !key.isEmpty, !isChecking else { return }
        isChecking = true
        Task {
            await model.signIn(key: key)
            isChecking = false
            if model.hasKey { dismiss() }
        }
    }
}
