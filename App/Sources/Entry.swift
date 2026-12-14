import Foundation
import MeiConnectCore

/// The app's real entry point. When OpenSSH starts this binary as its `SSH_ASKPASS`
/// helper, it prints the stored secret and exits before any UI starts. With `--ssm-session` it
/// runs an AWS SSM session instead.
@main
enum Entry {
    static func main() {
        // First: ssh passes its askpass settings on to the ProxyCommand.
        if let code = SSMHelper.runIfRequested() ?? Askpass.runIfRequested() {
            exit(code)
        }
        MeiConnectApp.main()
    }
}
