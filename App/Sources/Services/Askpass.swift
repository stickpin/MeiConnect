import Foundation
import MeiConnectCore

enum Askpass {
    /// Returns an exit code when this process was started as an askpass helper, nil otherwise.
    static func runIfRequested() -> Int32? {
        let env = ProcessInfo.processInfo.environment
        guard let ref = env[askpassSecretRefKey], !ref.isEmpty,
              env["SSH_ASKPASS"] != nil else { return nil }
        let prompt = CommandLine.arguments.dropFirst().joined(separator: " ").lowercased()
        // Host key questions must stay with the user; answering them blindly would be unsafe.
        if prompt.contains("yes/no") || prompt.contains("fingerprint") {
            return 1
        }
        guard let secret = try? Keychain.read(account: ref) else {
            FileHandle.standardError.write(Data("MeiConnect: no Keychain secret for this credential\n".utf8))
            return 1
        }
        FileHandle.standardOutput.write(Data((secret + "\n").utf8))
        return 0
    }
}
