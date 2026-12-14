import LocalAuthentication
import MeiConnectCore
import SwiftUI

/// Asks for a locked document's password, or a fingerprint first when that is set up.
struct UnlockView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let closed: ClosedDocument
    @State private var password = ""
    @State private var useTouchID = false
    @State private var isWorking = false
    @State private var message: String?
    @State private var context: LAContext?
    @FocusState private var passwordFocused: Bool

    private var hasTouchIDKey: Bool { model.hasTouchIDKey(closed) }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.doc").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("“\(closed.name)” is locked").font(.headline)
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .focused($passwordFocused)
                .onSubmit(unlock)
                .disabled(isWorking)
            if TouchID.isAvailable {
                Toggle("Unlock with Touch ID next time", isOn: $useTouchID)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let message {
                Text(message).foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if hasTouchIDKey {
                    Button { askTouchID() } label: { Label("Touch ID", systemImage: "touchid") }
                        .disabled(isWorking)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Unlock", action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            useTouchID = hasTouchIDKey
            passwordFocused = true
            if hasTouchIDKey { askTouchID() }
        }
        .onDisappear { context?.invalidate() }
    }

    private func unlock() {
        guard !password.isEmpty, !isWorking else { return }
        run {
            do {
                try await model.unlock(closed, password: password, useTouchID: useTouchID)
                dismiss()
            } catch {
                message = error.localizedDescription
                password = ""
                passwordFocused = true
            }
        }
    }

    private func askTouchID() {
        let context = LAContext()
        self.context = context
        run {
            do {
                try await model.unlockWithTouchID(closed, context: context)
                dismiss()
            } catch {
                if !TouchID.wasCancelled(error) {
                    message = "Touch ID did not work, for example because the fingerprints on this Mac changed. Use the password."
                }
                passwordFocused = true
            }
        }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        isWorking = true
        message = nil
        Task { @MainActor in
            await work()
            isWorking = false
        }
    }
}

/// Sets, changes or removes a document's password.
struct ProtectionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let documentID: String
    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var useTouchID = false
    @State private var isWorking = false
    @State private var message: String?

    private var open: OpenDocument? { model.document(id: documentID) }
    private var isEncrypted: Bool { open?.key != nil }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if isEncrypted {
                        SecureField("Current password", text: $current)
                    }
                    SecureField("New password", text: $new)
                    SecureField("Repeat new password", text: $again)
                } header: {
                    Text("“\(open?.document.name ?? "")” \(isEncrypted ? "is encrypted" : "is not encrypted")")
                } footer: {
                    Text("The whole file is encrypted with this password (AES-256). Nobody can recover it: if you forget it, the connections in the file are lost. The passwords of your credentials stay in the macOS Keychain and are never in the file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Toggle("Unlock with Touch ID on this Mac", isOn: $useTouchID)
                        .disabled(!TouchID.isAvailable)
                    if !TouchID.isAvailable {
                        Text("Touch ID is not available or not set up on this Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            if let message {
                Text(message).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal)
            }
            HStack {
                if isEncrypted {
                    Button("Remove Password", role: .destructive) { apply(nil) }
                        .disabled(isWorking || current.isEmpty)
                }
                Spacer()
                Button(isEncrypted ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isEncrypted ? "Change Password" : "Encrypt") { apply(new) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || new.isEmpty || again.isEmpty || (isEncrypted && current.isEmpty))
            }
            .padding()
        }
        .frame(width: 480, height: 400)
        .onAppear {
            useTouchID = TouchID.isAvailable && (open?.key.map { TouchID.hasKey(for: $0.derivation) } ?? true)
        }
        .onChange(of: useTouchID) { _, on in
            // An encrypted document changes at once; otherwise the choice waits for "Encrypt".
            guard let key = open?.key, !isWorking, TouchID.hasKey(for: key.derivation) != on else { return }
            model.setTouchID(on, for: key)
            if let problem = model.alertMessage {
                model.alertMessage = nil
                message = problem
                useTouchID = false
            }
        }
    }

    private func apply(_ password: String?) {
        guard password == nil || new == again else {
            message = "The two new passwords are not the same."
            return
        }
        isWorking = true
        message = nil
        Task { @MainActor in
            do {
                try await model.checkPassword(current, documentID: documentID)
                try await model.setPassword(password, documentID: documentID, useTouchID: useTouchID)
                dismiss()
            } catch {
                message = error.localizedDescription
            }
            isWorking = false
        }
    }
}
