import Foundation
import Network
import zlib
@testable import WaveFlow

/// Un vrai serveur HTTP sur la boucle locale, qui rend le même corps, en gzip,
/// à chaque requête.
///
/// Pour ce que `StubServer` ne peut pas dire : `URLProtocol` passe à côté du
/// réseau, et ses métriques ne comptent aucun octet reçu. Chaque instance a son
/// port. `@unchecked Sendable` : rien n'y change après sa construction.
nonisolated final class LoopbackServer: @unchecked Sendable {

    let address: ServerAddress

    /// Ce que chaque réponse envoie de son corps, compressé.
    let sentBytes: Int

    var account: CatalogAccount { CatalogAccount(server: address.origin, username: "listener") }

    private let listener: NWListener

    /// - Parameter isCutHalfway: la connexion se ferme à la moitié du corps
    ///   annoncé.
    init(body: Data, isCutHalfway: Bool = false) async throws {
        let compressed = Self.gzip(body)
        let sent = isCutHalfway ? compressed.prefix(compressed.count / 2) : compressed
        sentBytes = sent.count
        let head = """
            HTTP/1.1 200 OK\r
            Content-Type: application/json\r
            Content-Encoding: gzip\r
            Content-Length: \(compressed.count)\r
            Connection: close\r
            \r

            """
        let response = Data(head.utf8) + sent

        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            // Une requête sans corps tient dans la première lecture.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                // `finalMessage` ferme le sens de l'envoi : sans lui, une réponse
                // coupée resterait attendue.
                connection.send(content: response, contentContext: .finalMessage, completion: .contentProcessed { _ in })
            }
        }
        let port = try await withCheckedThrowingContinuation { (ready: CheckedContinuation<UInt16, any Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    ready.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error):
                    listener.stateUpdateHandler = nil
                    ready.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        address = ServerAddress("http://127.0.0.1:\(port)")!
    }

    deinit { listener.cancel() }

    private static func gzip(_ data: Data) -> Data {
        var stream = z_stream()
        // 15 + 16 : la plus grande fenêtre, dans une enveloppe gzip.
        deflateInit2_(
            &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size),
        )
        defer { deflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: Int(deflateBound(&stream, UInt(data.count))))
        var input = [UInt8](data)
        let count = input.withUnsafeMutableBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                stream.next_in = source.baseAddress
                stream.avail_in = UInt32(source.count)
                stream.next_out = target.baseAddress
                stream.avail_out = UInt32(target.count)
                deflate(&stream, Z_FINISH)
                return Int(stream.total_out)
            }
        }
        return Data(output.prefix(count))
    }
}
