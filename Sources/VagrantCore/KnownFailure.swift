import Foundation

/// A failure of a vagrant command that the app recognizes from its output, so it can
/// explain what went wrong, and recover where that is safe. Add a case per scenario.
public enum KnownFailure: Equatable, Sendable {
    /// Another vagrant process holds the machine's lock.
    case machineLocked
    /// VMware refused a forwarded port that another machine claimed first. Happens when
    /// two machines start at the same time: both pick the same free port for SSH.
    case forwardedPortCollision(ports: [Int])

    public static func detect(in output: String) -> KnownFailure? {
        if VagrantClient.isMachineLockedError(output) { return .machineLocked }

        // Vagrant hard-wraps its messages, so compare with whitespace collapsed.
        let words = output.split(whereSeparator: \.isWhitespace)
        let flat = words.joined(separator: " ")
        let collision = "forwarded ports would collide with existing forwarded ports on VMware network devices"
        if flat.contains(collision) {
            // The message ends in "...port collisions and try again:" followed by the ports.
            var ports: [Int] = []
            if let marker = flat.range(of: "try again:", options: .backwards) {
                for word in flat[marker.upperBound...].split(whereSeparator: { $0 == " " || $0 == "," }) {
                    guard let port = Int(word) else { break }
                    ports.append(port)
                }
            }
            return .forwardedPortCollision(ports: ports)
        }
        return nil
    }

    /// Whether running the same command again is expected to fix it. Vagrant picks its
    /// ports anew on each run, so a collision from a race is gone the second time.
    public var recoversByRetrying: Bool {
        switch self {
        case .machineLocked: return false
        case .forwardedPortCollision: return true
        }
    }

    public var explanation: String {
        switch self {
        case .machineLocked:
            return "Another Vagrant command is still working on this machine. Try again when it finishes."
        case .forwardedPortCollision(let ports):
            let which: String
            switch ports.count {
            case 0: which = "A forwarded port"
            case 1: which = "Forwarded port \(ports[0])"
            default: which = "Forwarded ports \(ports.map(String.init).joined(separator: ", "))"
            }
            return "\(which) was claimed by another machine first. This happens when two machines start at the same time."
        }
    }
}

/// Lets one action at a time through a critical stretch; the others wait in order.
/// Used so machines starting together don't pick the same forwarded port.
public struct StartQueue<ID: Hashable> {
    public private(set) var holder: ID?
    public private(set) var waiting: [ID] = []

    public init() {}

    /// Returns true when `id` may go now; otherwise it waits until `leave` hands it the turn.
    public mutating func enter(_ id: ID) -> Bool {
        if holder == nil || holder == id {
            holder = id
            return true
        }
        if !waiting.contains(id) { waiting.append(id) }
        return false
    }

    /// `id` is past the critical stretch, or gave up waiting. Returns whose turn it is now, if it changed.
    public mutating func leave(_ id: ID) -> ID? {
        waiting.removeAll { $0 == id }
        guard holder == id else { return nil }
        holder = waiting.isEmpty ? nil : waiting.removeFirst()
        return holder
    }
}

extension VagrantClient {
    /// Whether `vagrant up` / `reload` claims forwarded ports, so it must take its turn in the start queue.
    public static func claimsForwardedPorts(_ arguments: [String]) -> Bool {
        guard let subcommand = arguments.first(where: { !$0.hasPrefix("-") }) else { return false }
        return subcommand == "up" || subcommand == "reload"
    }

    /// True once the output shows the ports are registered: from here another machine can start safely.
    public static func hasClaimedForwardedPorts(_ output: String) -> Bool {
        output.contains("Waiting for machine to boot") || output.contains("Machine booted and ready")
    }
}
