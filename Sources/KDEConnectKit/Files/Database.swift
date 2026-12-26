import Foundation
import SQLite3

/// Just enough of SQLite. Not for more than one thread at a time.
final class Database {
  enum Value { case int(Int64), bytes([UInt8]) }
  struct Failure: Error { let code: Int32 }
  struct Row {
    fileprivate let statement: OpaquePointer
    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func bytes(_ column: Int32) -> [UInt8] {
      guard let start = sqlite3_column_blob(statement, column) else { return [] }
      return Array(UnsafeRawBufferPointer(start: start, count: Int(sqlite3_column_bytes(statement, column))))
    }
  }
  private var handle: OpaquePointer?
  private var statements: [String: OpaquePointer] = [:]

  init(_ file: URL) throws {
    let code = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
    guard code == SQLITE_OK else {
      sqlite3_close(handle)
      handle = nil
      throw Failure(code: code)
    }
  }
  deinit {
    for statement in statements.values { sqlite3_finalize(statement) }
    sqlite3_close(handle)
  }

  func run(_ sql: String, _ values: Value...) throws { _ = try all(sql, values) { _ in } }
  func rows<T>(_ sql: String, _ values: Value..., read: (Row) -> T) throws -> [T] { try all(sql, values, read) }
  var lastID: Int64 { sqlite3_last_insert_rowid(handle) }

  func transaction<T>(_ work: () throws -> T) throws -> T {
    try run("BEGIN IMMEDIATE")
    do {
      let result = try work()
      try run("COMMIT")
      return result
    } catch {
      try? run("ROLLBACK")
      throw error
    }
  }

  private func all<T>(_ sql: String, _ values: [Value], _ read: (Row) -> T) throws -> [T] {
    var statement = statements[sql]
    if statement == nil {
      try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
      statements[sql] = statement
    }
    guard let statement else { throw Failure(code: SQLITE_MISUSE) }
    defer {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
    }
    for (index, value) in values.enumerated() {
      switch value {
      case .int(let number): try check(sqlite3_bind_int64(statement, Int32(index + 1), number))
      case .bytes(let bytes): // copied, because it must live as long as the statement
        try check(bytes.isEmpty ? sqlite3_bind_zeroblob(statement, Int32(index + 1), 0)
          : sqlite3_bind_blob(statement, Int32(index + 1), bytes, Int32(bytes.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
      }
    }
    var result: [T] = []
    while true {
      let code = sqlite3_step(statement)
      if code == SQLITE_DONE { return result }
      guard code == SQLITE_ROW else { throw Failure(code: code) }
      result.append(read(Row(statement: statement)))
    }
  }
  private func check(_ code: Int32) throws { if code != SQLITE_OK { throw Failure(code: code) } }
}
