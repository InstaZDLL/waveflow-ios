import Foundation

/// Les URL de lecture des morceaux du serveur, obtenues par ticket.
///
/// `AVPlayer` ne pose pas d'en-tête sur ses requêtes de plages : il lit donc
/// l'URL scellée d'un ticket (`POST /tracks/{id}/stream-ticket`), comme le
/// `RemoteStreamResolver` d'Android. Le ticket se demande **au chargement** du
/// morceau, jamais à la construction de la file : il ne vit qu'une heure, et
/// ceux de la fin d'un long album seraient périmés avant d'être atteints.
///
/// Un seul ticket est retenu, celui du dernier morceau demandé : seul le
/// morceau courant se lit, et le suivant demandera le sien à son tour. Il
/// resert tant qu'il n'est pas près de son échéance — une reprise, un saut,
/// une répétition du même morceau —, comme le guide du serveur le permet
/// (« Cache the URL only until `expires_at` »). Rien n'est écrit sur disque.
///
/// Rien que Foundation : la règle se vérifie dans le harnais Linux, sur
/// `InMemoryCatalogSource` et une horloge à la main. `PlaybackController`
/// décide *quand* demander ; cette pièce, *s'il faut* demander.
@MainActor
final class StreamResolver {

    private let source: any CatalogSource
    private let now: () -> Date

    /// Le dernier ticket obtenu, avec le morceau qu'il ouvre et l'heure de
    /// l'appareil à sa réception.
    private var held: (id: QueueTrack.ID, ticket: StreamTicket, receivedAt: Date)?

    init(source: any CatalogSource, now: @escaping () -> Date = Date.init) {
        self.source = source
        self.now = now
    }

    /// Une URL encore valable pour `track` : le ticket retenu s'il l'ouvre et
    /// n'est pas périmé, un nouveau sinon.
    ///
    /// Lève ce que lève [CatalogSource.streamTicket(trackID:for:)] : en
    /// particulier `CancellationError` quand la connexion n'est plus celle du
    /// compte du morceau — aucune demande ne part alors.
    func url(for track: RemoteTrack) async throws -> URL {
        let id = QueueTrack.remote(track).id
        if let held, held.id == id, !Self.isStale(held, at: now()) { return held.ticket.url }

        let ticket = try await source.streamTicket(trackID: track.song.id, for: track.account)
        held = (id, ticket, now())
        return ticket.url
    }

    /// Le prochain accès à `track` devra-t-il demander un ticket ? Vrai sans
    /// ticket retenu pour lui, ou quand le sien approche de son échéance.
    func needsTicket(for track: RemoteTrack) -> Bool {
        guard let held, held.id == QueueTrack.remote(track).id else { return true }
        return Self.isStale(held, at: now())
    }

    /// Un ticket près de son échéance — mais jamais dans la minute qui suit
    /// sa réception. L'échéance est l'heure du serveur : une horloge de
    /// l'appareil en avance d'une heure, ou un serveur aux tickets courts,
    /// rendrait chaque ticket périmé dès son arrivée, et le saut qui rétablit
    /// la position d'une reprise en redemanderait un, puis un autre, sans fin.
    /// Le serveur, lui, refuse un vrai ticket expiré par un 404, et l'item en
    /// échec est réessayé une fois.
    private static func isStale(
        _ held: (id: QueueTrack.ID, ticket: StreamTicket, receivedAt: Date),
        at now: Date,
    ) -> Bool {
        held.ticket.isStale(at: now) && now >= held.receivedAt.addingTimeInterval(StreamTicket.margin)
    }

    /// Oublie le ticket retenu : la file est passée à l'appareil, ou le
    /// serveur a refusé une plage — un ticket révoqué n'a plus rien à ouvrir,
    /// même avant son échéance.
    func forget() { held = nil }
}
