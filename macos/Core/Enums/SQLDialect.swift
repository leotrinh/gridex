// SQLDialect.swift
// Gridex

import Foundation

enum SQLDialect: Sendable {
    case postgresql
    case mysql
    case sqlite
    case redis
    case mongodb
    case mssql
    case hana

    func quoteIdentifier(_ identifier: String) -> String {
        switch self {
        case .postgresql, .sqlite, .hana:
            return "\"\(identifier.replacingOccurrences(of: "\"", with: "\"\""))\""
        case .mysql:
            return "`\(identifier.replacingOccurrences(of: "`", with: "``"))`"
        case .mssql:
            return "[\(identifier.replacingOccurrences(of: "]", with: "]]"))]"
        case .redis, .mongodb:
            return identifier // No quoting for non-SQL databases
        }
    }

    var limitClause: String {
        "LIMIT"
    }

    var offsetClause: String {
        "OFFSET"
    }

    var parameterPlaceholder: (Int) -> String {
        switch self {
        case .postgresql:
            return { "$\($0)" }
        case .mssql:
            return { "@p\($0)" }
        case .mysql, .sqlite, .hana, .redis, .mongodb:
            return { _ in "?" }
        }
    }
}
