// ConnectionConfig.swift
// Gridex
//
// Configuration needed to establish a database connection.

import Foundation

struct ConnectionConfig: Codable, Sendable, Hashable, Identifiable {
    let id: UUID
    var name: String
    var databaseType: DatabaseType
    var host: String?
    var port: Int?
    var database: String?
    var username: String?
    var sslEnabled: Bool
    var colorTag: ColorTag?
    var group: String?

    // SQLite-specific
    var filePath: String?

    // SSH Tunnel
    var sshConfig: SSHTunnelConfig?

    // SAP HANA HDI
    var hdiContainerName: String?
    var hdibindings: String?
    var useHDI: Bool

    init(
        id: UUID = UUID(),
        name: String,
        databaseType: DatabaseType,
        host: String? = nil,
        port: Int? = nil,
        database: String? = nil,
        username: String? = nil,
        sslEnabled: Bool = false,
        colorTag: ColorTag? = nil,
        group: String? = nil,
        filePath: String? = nil,
        sshConfig: SSHTunnelConfig? = nil,
        hdiContainerName: String? = nil,
        hdibindings: String? = nil,
        useHDI: Bool = false
    ) {
        self.id = id
        self.name = name
        self.databaseType = databaseType
        self.host = host
        self.port = port
        self.database = database
        self.username = username
        self.sslEnabled = sslEnabled
        self.colorTag = colorTag
        self.group = group
        self.filePath = filePath
        self.sshConfig = sshConfig
        self.hdiContainerName = hdiContainerName
        self.hdibindings = hdibindings
        self.useHDI = useHDI
    }

    var displayHost: String {
        if databaseType == .sqlite {
            return filePath ?? "Unknown"
        }
        if databaseType == .hana, let container = hdiContainerName, useHDI {
            return "HDI: \(container)"
        }
        return "\(host ?? "localhost"):\(port ?? databaseType.defaultPort)"
    }
}

struct SSHTunnelConfig: Codable, Sendable, Hashable {
    var host: String
    var port: Int
    var username: String
    var authMethod: SSHAuthMethod
    var keyPath: String?

    init(host: String, port: Int = 22, username: String, authMethod: SSHAuthMethod = .password, keyPath: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.keyPath = keyPath
    }
}
