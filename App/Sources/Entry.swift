import Foundation
import MeiConnectCore

/// The app's real entry point. When OpenSSH starts this binary as its `SSH_ASKPASS`
/// helper, it prints the secret from the Keychain and exits before any UI starts.
@main
enum Entry {
    static func main() {
        if let code = Askpass.runIfRequested() {
            exit(code)
        }
        MeiConnectApp.main()
    }
}
