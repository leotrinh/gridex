// HANAModels.swift
// Gridex
//
// SAP HANA result mapping to Gridex RowValue/QueryResult types.

import Foundation

/// Maps HANA column type codes to human-readable type names.
enum HANAColumnType: Int {
    case string = 0
    case decimal = 1
    case integer = 2
    case double = 3
    case date = 4
    case time = 5
    case timestamp = 6
    case boolean = 7
    case nvarchar = 8
    case varchar = 9
    case alphanum = 10
    case shordate = 11
    case blob = 12
    case clob = 13
    case nclob = 14
    case bin = 15
    case varbin = 16
    case dateT = 17
    case timeT = 18
    case timestampT = 19
    case seconddate = 20
    case doubleT = 21
    case float = 22
    case bfloat16 = 23
    case stgeometry = 24
    case stpoint = 25
    case text = 26
    case btext = 27
    case shoretext = 28
    case lob = 29
    case array = 30
    case itab = 31
    case clob2 = 32
    case varbit = 33
    // HANA Cloud types
    case json = 46
    case bigint = 47
    case smallint = 48
    case tinyint = 49
    case smalldecimal = 50
    case real = 51
    case nstring = 52
    case nclob2 = 53
    case booleanT = 54

    var gridexTypeName: String {
        switch self {
        case .string, .varchar, .nvarchar, .alphanum, .text, .btext, .shoretext:
            return "VARCHAR"
        case .decimal, .smalldecimal:
            return "DECIMAL"
        case .integer, .smallint, .tinyint, .bigint:
            return "INTEGER"
        case .double, .doubleT, .float, .bfloat16:
            return "DOUBLE"
        case .date, .dateT, .shortdate, .seconddate:
            return "DATE"
        case .time, .timeT:
            return "TIME"
        case .timestamp, .timestampT:
            return "TIMESTAMP"
        case .boolean, .booleanT:
            return "BOOLEAN"
        case .blob, .bin, .varbin:
            return "BLOB"
        case .clob, .clob2, .nclob, .nclob2:
            return "CLOB"
        case .stgeometry, .stpoint:
            return "ST_GEOMETRY"
        case .lob:
            return "LOB"
        case .array, .itab:
            return "ARRAY"
        case .varbit:
            return "VARBIT"
        case .json, .nstring:
            return "NVARCHAR"
        case .real:
            return "REAL"
        }
    }
}

/// Decodes a HANA cell value (from JSON) into a Gridex RowValue.
enum HANAResultDecoder {
    /// Convert a HANA row (array of values) and column metadata into Gridex RowValues.
    static func decodeRow(_ values: [Any?], columns: [HANAColumnMetadata]) -> [RowValue] {
        zip(values, columns).map { value, column in
            decodeCell(value, typeCode: column.typeCode, precision: column.precision, scale: column.scale)
        }
    }

    static func decodeCell(_ value: Any?, typeCode: Int, precision: Int?, scale: Int?) -> RowValue {
        guard let value = value else { return .null }

        if let type = HANAColumnType(rawValue: typeCode) {
            switch type {
            case .integer, .smallint, .tinyint, .bigint:
                if let i = value as? Int { return .integer(Int64(i)) }
                if let i64 = value as? Int64 { return .integer(i64) }
                if let i32 = value as? Int32 { return .integer(Int64(i32)) }
                if let i16 = value as? Int16 { return .integer(Int64(i16)) }
                if let i8 = value as? Int8 { return .integer(Int64(i8)) }
                if let str = value as? String, let i = Int64(str) { return .integer(i) }
                return .string(String(describing: value))

            case .double, .doubleT, .float, .bfloat16:
                if let d = value as? Double { return .double(d) }
                if let f = value as? Float { return .double(Double(f)) }
                if let str = value as? String, let d = Double(str) { return .double(d) }
                return .string(String(describing: value))

            case .decimal, .smalldecimal:
                if let d = value as? Double { return .double(d) }
                if let str = value as? String, let d = Double(str) { return .double(d) }
                return .string(String(describing: value))

            case .real:
                if let f = value as? Float { return .double(Double(f)) }
                return .double(0)

            case .boolean, .booleanT:
                if let b = value as? Bool { return .boolean(b) }
                if let i = value as? Int { return .boolean(i != 0) }
                if let str = value as? String { return .boolean(str.uppercased() == "TRUE" || str == "1") }
                return .boolean(false)

            case .date, .dateT, .shortdate, .seconddate:
                if let str = value as? String { return parseDate(str) }
                if let ts = value as? Int {
                    // HANA stores dates as integer offsets from 0000-12-31
                    return parseHANADateOffset(ts)
                }
                return .null

            case .time, .timeT:
                if let str = value as? String { return .string(str) }
                return .null

            case .timestamp, .timestampT:
                if let str = value as? String { return parseTimestamp(str) }
                return .null

            case .string, .varchar, .nvarchar, .alphanum, .nstring, .text, .btext, .shoretext:
                if let str = value as? String { return .string(str) }
                return .string(String(describing: value))

            case .blob, .bin, .varbin:
                if let data = value as? Data { return .data(data) }
                if let str = value as? String { return .data(Data(base64Encoded: str) ?? Data()) }
                return .data(Data())

            case .clob, .clob2, .nclob, .nclob2, .lob:
                if let str = value as? String { return .string(str) }
                return .string(String(describing: value))

            case .stgeometry, .stpoint:
                if let str = value as? String { return .json(str) }
                return .string(String(describing: value))

            case .varbit:
                if let str = value as? String { return .string(str) }
                return .string(String(describing: value))

            case .array, .itab:
                if let arr = value as? [Any] {
                    return .array(arr.compactMap { item -> RowValue? in
                        decodeCell(item, typeCode: 2, precision: nil, scale: nil)
                    })
                }
                return .null

            case .json:
                if let str = value as? String { return .json(str) }
                return .json(String(describing: value))
            }
        }

        // Fallback: try to infer type
        if let d = value as? Double { return .double(d) }
        if let i = value as? Int { return .integer(Int64(i)) }
        if let i64 = value as? Int64 { return .integer(i64) }
        if let b = value as? Bool { return .boolean(b) }
        if let str = value as? String { return .string(str) }
        return .string(String(describing: value))
    }

    private static func parseDate(_ str: String) -> RowValue {
        let formatters: [String, String] = [
            "yyyy-MM-dd": "yyyy-MM-dd",
            "yyyy-MM-dd HH:mm:ss": "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss.SSS": "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy/MM/dd": "yyyy/MM/dd",
            "dd.MM.yyyy": "dd.MM.yyyy"
        ]
        for (format, _) in formatters {
            let df = DateFormatter()
            df.dateFormat = format
            df.timeZone = TimeZone(identifier: "UTC")
            if let date = df.date(from: str) { return .date(date) }
        }
        return .string(str)
    }

    private static func parseTimestamp(_ str: String) -> RowValue {
        let formatters: [String, String] = [
            "yyyy-MM-dd HH:mm:ss": "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm:ss.SSS": "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-ddTHH:mm:ss": "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-ddTHH:mm:ssZ": "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-ddTHH:mm:ss.SSSZ": "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        ]
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "UTC")
        for (format, _) in formatters {
            df.dateFormat = format
            if let date = df.date(from: str) { return .date(date) }
        }
        return .string(str)
    }

    /// Parse HANA date offset (days from 0000-12-31).
    private static func parseHANADateOffset(_ offset: Int) -> RowValue {
        guard offset > 0 else { return .null }
        var components = DateComponents()
        components.year = 0
        components.month = 12
        components.day = 31
        // HANA epoch is 0000-12-31, add offset
        components.day! += offset
        let calendar = Calendar(identifier: .gregorian)
        if let date = calendar.date(from: components) {
            return .date(date)
        }
        return .string("\(offset) days since 0000-12-31")
    }
}

/// Column metadata returned from HANA cursor description.
struct HANAColumnMetadata: Sendable {
    let name: String
    let typeCode: Int
    let displaySize: Int?
    let internalSize: Int?
    let precision: Int?
    let scale: Int?
    let nullOk: Bool?

    init(name: String, typeCode: Int, displaySize: Int? = nil, internalSize: Int? = nil, precision: Int? = nil, scale: Int? = nil, nullOk: Bool? = nil) {
        self.name = name
        self.typeCode = typeCode
        self.displaySize = displaySize
        self.internalSize = internalSize
        self.precision = precision
        self.scale = scale
        self.nullOk = nullOk
    }

    init(from dict: [String: Any]) {
        self.name = dict["name"] as? String ?? ""
        self.typeCode = dict["type_code"] as? Int ?? 0
        self.displaySize = dict["display_size"] as? Int
        self.internalSize = dict["internal_size"] as? Int
        self.precision = dict["precision"] as? Int
        self.scale = dict["scale"] as? Int
        self.nullOk = dict["null_ok"] as? Bool
    }

    func toColumnHeader() -> ColumnHeader {
        let typeName = HANAColumnType(rawValue: typeCode)?.gridexTypeName ?? "UNKNOWN"
        return ColumnHeader(name: name, dataType: typeName, isNullable: nullOk ?? true, tableName: nil)
    }
}
