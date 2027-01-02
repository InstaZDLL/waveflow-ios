import Foundation
import SQLite3

/// Un échec de SQLite, réduit à son code : le message de SQLite peut citer la
/// requête, et rien n'en a besoin.
nonisolated struct SQLiteFailure: Error, Equatable {

    let code: Int32

    /// Vrai si le fichier n'est pas une base, ou n'en est plus une qui se
    /// relise : le rouvrir échouerait pareil. Un disque plein ou un accès
    /// refusé, eux, passent.
    var isUnusableFile: Bool { code & 0xFF == SQLITE_CORRUPT || code & 0xFF == SQLITE_NOTADB }
}

/// Ce qu'il faut du SQLite du système, et rien de plus : ouvrir, préparer,
/// lier, avancer, et une transaction.
///
/// Une connexion ne sert qu'un fil à la fois : son propriétaire la tient sous
/// son verrou (`SQLiteCatalogCopyRepository`), celui de SQLite est éteint.
nonisolated final class SQLiteDatabase {

    private let handle: OpaquePointer

    init(url: URL) throws {
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(
            url.path(percentEncoded: false),
            &opened,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX,
            nil,
        )
        // SQLite rend une connexion même en échec, à fermer comme une autre.
        guard code == SQLITE_OK, let opened else {
            sqlite3_close_v2(opened)
            throw SQLiteFailure(code: code)
        }
        handle = opened
    }

    deinit { sqlite3_close_v2(handle) }

    func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw SQLiteFailure(code: code) }
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else { throw SQLiteFailure(code: code) }
        return SQLiteStatement(statement)
    }

    /// Prépare et exécute une requête qui ne rend rien.
    func run(_ sql: String, _ values: [(any SQLiteValue)?] = []) throws {
        try prepare(sql).run(values)
    }

    /// Exécute `work` d'un bloc : tout s'écrit, ou rien.
    func transaction<Result>(_ work: () throws -> Result) throws -> Result {
        // Immédiate : le droit d'écrire se prend au départ, pas au milieu.
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try execute("COMMIT")
            return result
        } catch {
            // Un échec grave a pu déjà la défaire ; il n'y a alors rien à
            // défaire, et c'est l'échec d'origine qui compte.
            try? execute("ROLLBACK")
            throw error
        }
    }
}

/// Une valeur que SQLite range.
nonisolated protocol SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32
}

nonisolated extension String: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        // `SQLITE_TRANSIENT`, une macro que Swift n'importe pas : SQLite copie
        // le texte, qui ne survit pas à l'appel.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        // La longueur est dite : un tag peut porter un caractère nul, où le
        // texte s'arrêterait sinon.
        return sqlite3_bind_text(statement, index, self, Int32(utf8.count), transient)
    }
}

nonisolated extension Int64: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        sqlite3_bind_int64(statement, index, self)
    }
}

nonisolated extension Int: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        Int64(self).bind(to: statement, at: index)
    }
}

nonisolated extension Bool: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        Int64(self ? 1 : 0).bind(to: statement, at: index)
    }
}

/// Une requête préparée, réutilisable d'une ligne à l'autre.
nonisolated final class SQLiteStatement {

    private let statement: OpaquePointer

    fileprivate init(_ statement: OpaquePointer) {
        self.statement = statement
    }

    deinit { sqlite3_finalize(statement) }

    /// L'exécute avec `values`, sans lire de ligne.
    func run(_ values: [(any SQLiteValue)?] = []) throws {
        try rows(values) { _ in }
    }

    /// L'exécute avec `values`, et passe chaque ligne à `read`.
    func rows(_ values: [(any SQLiteValue)?] = [], _ read: (SQLiteRow) throws -> Void) throws {
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code = value?.bind(to: statement, at: index) ?? sqlite3_bind_null(statement, index)
            guard code == SQLITE_OK else { throw SQLiteFailure(code: code) }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try read(SQLiteRow(statement: statement))
            case SQLITE_DONE: return
            case let code: throw SQLiteFailure(code: code)
            }
        }
    }

    /// Vrai si la requête, avec `values`, rend au moins une ligne.
    func hasRow(_ values: [(any SQLiteValue)?]) throws -> Bool {
        var found = false
        try rows(values) { _ in found = true }
        return found
    }
}

/// La ligne courante d'une requête, valable le temps de sa lecture.
nonisolated struct SQLiteRow {

    fileprivate let statement: OpaquePointer

    func text(_ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
    }

    func integer(_ column: Int32) -> Int64? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
    }

    func flag(_ column: Int32) -> Bool { sqlite3_column_int64(statement, column) != 0 }
}
