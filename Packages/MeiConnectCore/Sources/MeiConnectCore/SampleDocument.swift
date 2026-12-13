import Foundation

extension MeiDocument {
    /// A starter document shown on first launch, so the window is not empty.
    public static func sample() -> MeiDocument {
        let key = Credential(name: "Default SSH key", keyPath: "~/.ssh/id_ed25519")
        let aws = Item(type: .folder, name: "AWS example", settings: Settings(
            aws: AWSSettings(profile: "default", region: "eu-west-1"),
            user: "ec2-user",
            transport: Transport(kind: .ssm, ssmMode: .ssh)
        ), children: [
            Item(type: .ssh, name: "web-1 (SSM)", settings: Settings(transport: Transport(kind: .ssm, target: "i-0123456789abcdef0", ssmMode: .ssh))),
            Item(type: .ssh, name: "web-1 shell (SSM)", settings: Settings(transport: Transport(kind: .ssm, target: "i-0123456789abcdef0", ssmMode: .shell))),
            Item(type: .tunnel, name: "database tunnel", settings: Settings(transport: Transport(kind: .ssm, target: "i-0123456789abcdef0")),
                 tunnel: TunnelSpec(mode: .ssmRemoteHost),
                 forwards: [PortForward(sourcePort: 15432, destination: "db.internal:5432")])
        ])
        let office = Item(type: .folder, name: "Office", children: [
            Item(type: .ssh, name: "bastion", host: "bastion.example.com", settings: Settings(user: "admin")),
            Item(type: .ssh, name: "app server via bastion", host: "10.0.0.20", settings: Settings(
                user: "admin", transport: Transport(kind: .sshJump, jumpHost: "admin@bastion.example.com"))),
            Item(type: .rdp, name: "dc01", host: "10.0.0.10")
        ])
        return MeiDocument(name: "My connections", settings: Settings(credential: key.id, terminal: .iterm2),
                           items: [aws, office], credentials: [key])
    }
}
