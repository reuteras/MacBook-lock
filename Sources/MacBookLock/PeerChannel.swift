import Foundation
import Network
import PeerLink

extension PeerHost {
    var endpoint: NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 47_820)
    }
}

/// One connected UDP socket to the PC. It sends and receives only datagrams from that peer and
/// never listens on a port (spec G6).
@MainActor
final class PeerChannel {
    private let connection: NWConnection
    private(set) var hasFailed = false
    let address: PeerHost
    let created = Date()
    var onDatagram: (@MainActor (Data) -> Void)?

    init(address: PeerHost) {
        self.address = address
        let parameters = NWParameters.udp
        // Peer Lock is for the local network only.
        parameters.prohibitedInterfaceTypes = [.cellular]
        connection = NWConnection(to: address.endpoint, using: parameters)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.stateChanged(state) }
        }
        connection.start(queue: .main)
        receive()
    }

    func send(_ datagram: Data) {
        connection.send(content: datagram, completion: .contentProcessed { error in
            // ICMP "port unreachable" shows up here while the agent is not running.
            if let error { AppLog.info("Peer Lock: send failed: \(error)") }
        })
    }

    func cancel() {
        onDatagram = nil
        connection.cancel()
    }

    /// The IP address the socket is connected to, once the name has resolved.
    var remoteIP: String? {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return "\(address)"
        default: return nil
        }
    }

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .failed(let error):
            hasFailed = true
            AppLog.info("Peer Lock: connection to \(address.text) failed: \(error)")
        case .waiting(let error):
            AppLog.info("Peer Lock: waiting for \(address.text): \(error)")
        default:
            break
        }
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !data.isEmpty, data.count <= PeerFrame.maxSize {
                    self.onDatagram?(data)
                }
                if error == nil, !self.hasFailed {
                    self.receive()
                } else {
                    // For example ICMP "port unreachable" while the agent is not listening. The
                    // owner opens a new socket on its next tick.
                    self.hasFailed = true
                }
            }
        }
    }
}
