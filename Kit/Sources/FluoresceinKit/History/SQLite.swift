import Foundation
import SQLite3

/// One connection to an SQLite database, with the little the history needs: statements
/// run once with bound values, rows read by column, and transactions.
final class SQLiteConnection {
    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private let handle: OpaquePointer

    init(url: URL, readOnly: Bool) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) | SQLITE_OPEN_NOMUTEX
        var opened: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &opened, flags, nil)
        guard status == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(status))
            sqlite3_close_v2(opened)
            throw Failure(errorDescription: message)
        }
        handle = opened
        // The app writes while the tool reads; a reader waits out a write this long.
        sqlite3_busy_timeout(handle, 2_000)
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// Runs statements that take no values, such as a schema.
    func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    /// Runs one statement with `values` bound to its `?` placeholders, in order.
    func run(_ sql: String, _ values: (any SQLiteValue)?...) throws {
        try withStatement(sql, values) { statement in
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                status = sqlite3_step(statement)
            }
            try check(status, done: SQLITE_DONE)
        }
    }

    /// Runs one query and makes a value of each row it returns.
    func rows<Row>(_ sql: String, _ values: (any SQLiteValue)?..., make: (SQLiteRow) -> Row) throws -> [Row] {
        try withStatement(sql, values) { statement in
            var rows: [Row] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                rows.append(make(SQLiteRow(statement: statement)))
                status = sqlite3_step(statement)
            }
            try check(status, done: SQLITE_DONE)
            return rows
        }
    }

    var lastInsertedRow: Int64 {
        sqlite3_last_insert_rowid(handle)
    }

    /// Runs `body` as one transaction: all of its writes land, or none do.
    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func withStatement<Result>(
        _ sql: String, _ values: [(any SQLiteValue)?], _ body: (OpaquePointer) throws -> Result,
    ) throws -> Result {
        var prepared: OpaquePointer?
        try check(sqlite3_prepare_v3(handle, sql, -1, 0, &prepared, nil))
        guard let statement = prepared else { throw Failure(errorDescription: "Empty statement: \(sql)") }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            try check(value.map { $0.bind(to: statement, at: index) } ?? sqlite3_bind_null(statement, index))
        }
        return try body(statement)
    }

    private func check(_ status: Int32, done: Int32 = SQLITE_OK) throws {
        guard status == done || status == SQLITE_OK else {
            throw Failure(errorDescription: String(cString: sqlite3_errmsg(handle)))
        }
    }
}

/// One row of a query's result, read by column index.
struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    func integer(_ column: Int32) -> Int64? {
        isNull(column) ? nil : sqlite3_column_int64(statement, column)
    }

    func real(_ column: Int32) -> Double? {
        isNull(column) ? nil : sqlite3_column_double(statement, column)
    }

    func text(_ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    private func isNull(_ column: Int32) -> Bool {
        sqlite3_column_type(statement, column) == SQLITE_NULL
    }
}

/// A Swift value that can fill a statement's placeholder.
protocol SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32
}

extension Int64: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        sqlite3_bind_int64(statement, index, self)
    }
}

extension Int: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        sqlite3_bind_int64(statement, index, Int64(self))
    }
}

extension UInt64: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        sqlite3_bind_int64(statement, index, Int64(clamping: self))
    }
}

extension Double: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        sqlite3_bind_double(statement, index, self)
    }
}

extension Bool: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        sqlite3_bind_int(statement, index, self ? 1 : 0)
    }
}

extension String: SQLiteValue {
    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        // SQLITE_TRANSIENT: SQLite copies the text, which outlives this call's buffer.
        sqlite3_bind_text(statement, index, self, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}
