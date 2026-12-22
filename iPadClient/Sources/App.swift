import SwiftUI

@main
struct OpenSidePadApp: App {
    @StateObject private var session = Session()
    @Environment(\.scenePhase) private var scenePhase
    @State private var scanned: Pairing?

    var body: some Scene {
        WindowGroup {
            Group {
                if session.state == .streaming {
                    StreamingView(session: session)
                } else {
                    ConnectView(session: session)
                }
            }
            .onOpenURL { url in
                scanned = Pairing(url: url)
                if scanned == nil { session.error = "That is not an OpenSidePad pairing code." }
            }
            // Any app or web page can open this link, so ask first.
            .alert("Connect to \(scanned?.name ?? "")?", isPresented: .init(get: { scanned != nil }, set: { if !$0 { scanned = nil } }), presenting: scanned) { pairing in
                Button("Connect") { session.connect(to: pairing) }
                Button("Cancel", role: .cancel) {}
            } message: { Text($0.host) }
        }
        .onChange(of: scenePhase) { session.scenePhaseChanged(to: $0) }
    }
}

private struct StreamingView: View {
    @ObservedObject var session: Session
    @State private var confirming = false

    var body: some View {
        DisplayView(display: session.display) { confirming = true }
            .ignoresSafeArea()
            .alert("Disconnect?", isPresented: $confirming) {
                Button("Disconnect", role: .destructive) { session.disconnect() }
                Button("Cancel", role: .cancel) {}
            }
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .defersSystemGestures(on: .all)
    }
}

private struct ConnectView: View {
    @ObservedObject var session: Session
    @State private var host = ""
    @State private var port = "54321"
    @State private var code = ""

    private var digits: String { code.filter { $0.isASCII && $0.isNumber } }
    private var trimmedHost: String { host.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            Form {
                if let error = session.error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
                if session.state == .connecting {
                    Section {
                        HStack {
                            ProgressView()
                            Text("Connecting…").padding(.leading, 8)
                            Spacer()
                            Button("Cancel") { session.disconnect() }
                        }
                    }
                } else {
                    if let pairing = session.pairing {
                        Section("Paired computer") {
                            Button { session.connect(to: pairing) } label: {
                                Label("Reconnect to \(pairing.name)", systemImage: "display")
                            }
                        }
                    }
                    Section {
                        Text("On the computer, open OpenSidePad → Connection and choose Wireless. "
                            + "Then scan the QR code with this iPad's Camera app.")
                    } header: { Text("Pair with the QR code") }
                    Section("Or type the pairing code") {
                        TextField("Computer's IP address", text: $host)
                            .keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                        TextField("Port", text: $port).keyboardType(.numberPad)
                        TextField("8-digit code", text: $code).keyboardType(.numbersAndPunctuation)
                        Button("Pair") {
                            if let port = UInt16(port) { session.pair(host: trimmedHost, port: port, code: digits) }
                        }
                        .disabled(trimmedHost.isEmpty || (UInt16(port) ?? 0) == 0 || digits.count != 8)
                    }
                }
            }
            .navigationTitle("OpenSidePad")
        }
    }
}
