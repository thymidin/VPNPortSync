import Foundation
import Network

/// Minimal NAT-PMP client (RFC 6886), enough to request a port mapping
/// from a VPN gateway such as Proton VPN's (10.2.0.1).
enum NATPMP {
    enum Proto: UInt8 {
        case udp = 1
        case tcp = 2
    }

    struct Mapping {
        let publicPort: Int
        let lifetime: Int
    }

    enum Failure: LocalizedError {
        case timeout
        case badResponse
        case resultCode(Int)
        case connection(String)

        var errorDescription: String? {
            switch self {
            case .timeout: return String(localized: "No answer from the NAT-PMP gateway")
            case .badResponse: return String(localized: "Invalid NAT-PMP response")
            case .resultCode(let c): return String(localized: "NAT-PMP gateway refused the request (code \(c))")
            case .connection(let m): return String(localized: "NAT-PMP connection error: \(m)")
            }
        }
    }

    /// Asks the gateway for a mapping, retrying lost UDP packets with growing
    /// waits (1, 2 then 4 s) as RFC 6886 recommends.
    static func map(gateway: String, proto: Proto, lifetime: UInt32 = 60) async throws -> Mapping {
        var lastError: Error = Failure.timeout
        for wait in [1.0, 2.0, 4.0] {
            do {
                return try await mapOnce(gateway: gateway, proto: proto, lifetime: lifetime, timeout: wait)
            } catch Failure.timeout {
                lastError = Failure.timeout
                continue
            } catch {
                throw error
            }
        }
        throw lastError
    }

    /// One request. Internal port 0 and suggested public port 1 mirror
    /// `natpmpc -a 1 0 tcp 60`, which is what Proton expects.
    private static func mapOnce(gateway: String, proto: Proto, lifetime: UInt32,
                                timeout: TimeInterval) async throws -> Mapping {
        var request = Data([0, proto.rawValue, 0, 0])
        request.append(contentsOf: bigEndian16(0))       // internal port
        request.append(contentsOf: bigEndian16(1))       // suggested public port
        request.append(contentsOf: bigEndian32(lifetime))
        let payload = request

        let queue = DispatchQueue(label: "natpmp")
        let connection = NWConnection(host: NWEndpoint.Host(gateway), port: 5351, using: .udp)
        let gate = ResumeGate()

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Mapping, Error>) in
            func finish(_ result: Result<Mapping, Error>) {
                guard gate.claim() else { return }
                connection.cancel()
                cont.resume(with: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: payload, completion: .contentProcessed { error in
                        if let error { finish(.failure(Failure.connection(error.localizedDescription))) }
                    })
                    connection.receiveMessage { data, _, _, error in
                        if let error {
                            finish(.failure(Failure.connection(error.localizedDescription)))
                            return
                        }
                        guard let data else { finish(.failure(Failure.badResponse)); return }
                        finish(parse(data, proto: proto))
                    }
                case .failed(let error):
                    finish(.failure(Failure.connection(error.localizedDescription)))
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(Failure.timeout)) }
            connection.start(queue: queue)
        }
    }

    private static func parse(_ data: Data, proto: Proto) -> Result<Mapping, Error> {
        let b = [UInt8](data)
        guard b.count >= 16, b[0] == 0, b[1] == proto.rawValue + 128 else {
            return .failure(Failure.badResponse)
        }
        let result = Int(b[2]) << 8 | Int(b[3])
        guard result == 0 else { return .failure(Failure.resultCode(result)) }
        let port = Int(b[10]) << 8 | Int(b[11])
        let lifetime = Int(b[12]) << 24 | Int(b[13]) << 16 | Int(b[14]) << 8 | Int(b[15])
        guard port > 0 else { return .failure(Failure.badResponse) }
        return .success(Mapping(publicPort: port, lifetime: lifetime))
    }

    private static func bigEndian16(_ v: UInt16) -> [UInt8] {
        [UInt8(v >> 8), UInt8(v & 0xFF)]
    }

    private static func bigEndian32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
}

/// Makes sure a continuation is resumed exactly once.
final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
