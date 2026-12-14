import SwiftUI

/// An RDP tab: the desktop, or what is needed to get there.
struct RDPTabView: View {
    @Bindable var session: RDPSession
    let isActive: Bool
    let onClose: () -> Void

    private enum Field { case user, password }
    @FocusState private var field: Field?

    var body: some View {
        ZStack {
            // Always here, so the desktop starts with the tab's size.
            RDPHost(view: session.view, isActive: isActive, isConnected: session.isConnected)
                .opacity(session.isConnected ? 1 : 0)
            if !session.isConnected {
                VStack(spacing: 14) {
                    ItemGlyph(type: .rdp, filled: session.isRunning, glyphColor: Color(nsColor: .windowBackgroundColor))
                        .scaleEffect(2.4)
                        .frame(width: 40, height: 40)
                    Text(session.itemName).font(.title3.weight(.semibold))
                    content
                }
                .frame(maxWidth: 460)
                .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .signIn(let reason):
            if let reason {
                Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            VStack(spacing: 8) {
                TextField("User", text: $session.username, prompt: Text(verbatim: #"user, DOMAIN\user or user@domain"#))
                    .focused($field, equals: .user)
                SecureField("Password", text: $session.password, prompt: Text("password"))
                    .focused($field, equals: .password)
            }
            .textFieldStyle(.roundedBorder)
            .frame(width: 300)
            .onSubmit(signIn)
            .onAppear { focusIfActive() }
            .onChange(of: isActive) { focusIfActive() }
            Button("Connect", action: signIn)
                .buttonStyle(.borderedProminent)
                .disabled(session.username.isEmpty || session.password.isEmpty)
            Text("To skip this next time, give the connection a credential with a password.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .connecting(let text):
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.secondary)
            Button("Cancel") { session.stop() }
        case .certificate(let certificate, let hasChanged):
            if hasChanged {
                Label("This server's certificate has changed since you last connected. That is normal after the server was reinstalled or its certificate renewed; otherwise someone may be intercepting the connection.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Text("This Mac cannot confirm the server's identity. Most Windows servers use a certificate they made themselves, so this is usual the first time.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Grid(alignment: .leadingFirstTextBaseline, verticalSpacing: 6) {
                GridRow { Text("Server").foregroundStyle(.secondary); Text(certificate.subject) }
                GridRow { Text("Issuer").foregroundStyle(.secondary); Text(certificate.issuer) }
                GridRow {
                    Text("SHA-256").foregroundStyle(.secondary)
                    Text(certificate.fingerprint).font(.system(size: 11, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)
            HStack {
                Button("Cancel") { session.answerCertificate(trust: false) }
                Button(hasChanged ? "Trust the New Certificate" : "Trust and Connect") { session.answerCertificate(trust: true) }
                    .buttonStyle(.borderedProminent)
            }
        case .ended(let message):
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if !session.log.isEmpty {
                ScrollView {
                    Text(session.log)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: 110)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Button("Close", action: onClose)
                Button("Reconnect") { session.start() }
                    .buttonStyle(.borderedProminent)
            }
        case .connected:
            EmptyView()
        }
    }

    private func focusIfActive() {
        if isActive { field = session.username.isEmpty ? .user : .password }
    }

    private func signIn() {
        guard !session.username.isEmpty, !session.password.isEmpty else { return }
        session.start()
    }
}

/// Hosts the session's desktop view, which outlives tab switches.
private struct RDPHost: NSViewRepresentable {
    let view: RDPView
    let isActive: Bool
    let isConnected: Bool

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container { attach(to: container) }
        view.isActive = isActive
        if isActive, isConnected {
            DispatchQueue.main.async { view.takeKeyboard() }
        }
    }

    private func attach(to container: NSView) {
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
    }
}
