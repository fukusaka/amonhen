import AmonhenKit
import SwiftUI

/// SSH 先の「接続」のページ（macOS の SSH Hosts > Connection）: SSH 先と状態、Check Connection、使っているエンジン、
/// 合うエンジンがないときに送るか。
struct HostConnectionView: View {
    let location: String
    /// 開いているリポジトリ（そのエンジンが SSH 先で動いている）。
    let repository: Repository
    @State private var state: CheckState = .connected
    @State private var engine: String?
    @State private var push: Bool?

    enum CheckState: Equatable {
        case connected
        case checking
        case checked(milliseconds: Int)
        case failed(String)
    }

    private var authority: String { Session.authority(of: location) ?? location }

    var body: some View {
        Form {
            Section("Connection") {
                LabeledContent("Host") { Text(authority).textSelection(.enabled) }
                LabeledContent("State") { stateText }
                Button("Check Connection") { check() }.disabled(state == .checking)
            }
            Section {
                LabeledContent("In use") {
                    Text(engine ?? "Unknown").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Picker("When none fits", selection: Binding(get: { push }, set: { push = $0; Session.setPush($0, for: authority) })) {
                    Text("Ask before sending one").tag(Bool?.none)
                    Text("Send one without asking").tag(Bool?.some(true))
                    Text("Don’t send one").tag(Bool?.some(false))
                }
            } header: {
                Text("Engine")
            } footer: {
                Text("Amon Hen runs its engine on the host: the amonhen on the host’s PATH if it is this build, else one sent earlier, else the one Amon Hen sends.")
            }
        }
        .onAppear {
            push = Session.push(for: authority)
            let repository = repository
            Task.detached { let found = repository.remoteEngine; await MainActor.run { engine = found } }
        }
    }

    @ViewBuilder private var stateText: some View {
        switch state {
        case .connected: Text("Connected").foregroundStyle(.secondary)
        case .checking: HStack(spacing: 6) { ProgressView(); Text("Checking…").foregroundStyle(.secondary) }
        case .checked(let ms): Text("Connected (\(ms) ms)").foregroundStyle(.secondary)
        case .failed(let reason): Text(reason).foregroundStyle(.red).textSelection(.enabled)
        }
    }

    /// 新しくつないで、エンジンが SSH 先で動くかを確かめる（開いているリポジトリはそのまま）。
    private func check() {
        state = .checking
        guard let url = URL(string: location), let host = url.host else { return }
        let target = "ssh://" + (url.user.map { "\($0)@" } ?? "") + host + (url.port.map { ":\($0)" } ?? "")
        Task.detached {
            let start = Date()
            let result: Result<String?, Error> = Result { try Session.shared.check(target).remoteEngine }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            await MainActor.run {
                switch result {
                case .success(let found):
                    if let found { engine = found }
                    state = .checked(milliseconds: ms)
                case .failure(let error):
                    state = .failed("\(error)")
                }
            }
        }
    }
}
