import Foundation
import MeiConnectCore
import Observation

/// The background processes of one open Tunnel item, with their combined output.
@Observable
final class TunnelRun {
    let itemName: String
    let forwards: [PortForward]
    private(set) var log = ""
    private(set) var runningCount = 0
    private(set) var startedAt = Date()
    private(set) var busyPorts: [Int] = []
    /// True once every local port listens (or, with only remote forwards, after a short wait).
    private(set) var isReady = false

    @ObservationIgnored private let commands: [TerminalCommand]
    @ObservationIgnored private var processes: [Process] = []
    /// Bumped on every start and stop, so late exits of old processes are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var onStateChange: ((Bool) -> Void)?

    var isRunning: Bool { runningCount > 0 }
    var processCount: Int { commands.count }

    init(itemName: String, forwards: [PortForward], commands: [TerminalCommand]) {
        self.itemName = itemName
        self.forwards = forwards
        self.commands = commands
    }

    func start() {
        stop()
        let current = generation
        startedAt = Date()
        busyPorts = SessionStore.busyLocalPorts(forwards)
        if !busyPorts.isEmpty {
            append("[MeiConnect] Local port \(busyPorts.map(String.init).joined(separator: ", ")) is already in use on this Mac.\n")
        }
        for command in commands {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [command.executable] + command.arguments
            process.environment = command.processEnvironment(base: ProcessInfo.processInfo.environment)
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                DispatchQueue.main.async { self?.append(text) }
            }
            process.terminationHandler = { [weak self] finished in
                pipe.fileHandleForReading.readabilityHandler = nil
                let status = finished.terminationStatus
                let reason = finished.terminationReason
                DispatchQueue.main.async { self?.ended(status: status, reason: reason, generation: current) }
            }
            do {
                try process.run()
                processes.append(process)
                runningCount += 1
            } catch {
                append("[MeiConnect] Could not start \(command.executable): \(error.localizedDescription)\n")
            }
        }
        if runningCount > 0 {
            append("[MeiConnect] Opening \(forwards.count) tunnel(s)…\n")
            waitUntilReady(generation: current, attempt: 0)
        }
        onStateChange?(isRunning)
    }

    func stop() {
        for process in processes where process.isRunning {
            process.terminate()
        }
        processes.removeAll()
        generation += 1
        isReady = false
        if runningCount > 0 {
            runningCount = 0
            append("[MeiConnect] Tunnels closed.\n")
            onStateChange?(false)
        }
    }

    /// Polls the local ports once a second; ssh -N prints nothing when it succeeds.
    private func waitUntilReady(generation: Int, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, generation == self.generation, self.isRunning, !self.isReady else { return }
            let local = self.forwards.filter { $0.location != .remote }.map(\.sourcePort)
                .filter { !self.busyPorts.contains($0) }
            let listening = local.filter(SessionStore.isListening(port:))
            if local.isEmpty ? attempt >= 2 : listening.count == local.count {
                self.isReady = true
                self.append("[MeiConnect] Tunnels are up.\n")
            } else if attempt < 120 {
                self.waitUntilReady(generation: generation, attempt: attempt + 1)
            }
        }
    }

    private func ended(status: Int32, reason: Process.TerminationReason, generation: Int) {
        guard generation == self.generation else { return }
        runningCount = max(0, runningCount - 1)
        if runningCount == 0 { isReady = false }
        if reason == .uncaughtSignal {
            append("[MeiConnect] Tunnel process stopped.\n")
        } else if status == 255 {
            append("[MeiConnect] SSH error (exit code 255). See the messages above.\n")
        } else {
            append("[MeiConnect] Tunnel process ended (exit code \(status)).\n")
        }
        onStateChange?(isRunning)
    }

    private func append(_ text: String) {
        log += text
        if log.count > 200_000 { log = String(log.suffix(150_000)) }
    }
}
