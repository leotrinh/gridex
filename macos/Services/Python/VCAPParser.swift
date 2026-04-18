// VCAPParser.swift
// Gridex
//
// Parses VCAP_SERVICES (Cloud Foundry) and custom Gridex JSON formats
// into ConnectionConfig for SAP HANA connections.

import Foundation

enum VCAPParserError: Error, LocalizedError {
    case invalidJSON(String)
    case missingCredentials
    case missingHost
    case missingPort
    case missingUser
    case missingPassword
    case noHANAService

    var errorDescription: String? {
        switch self {
        case .invalidJSON(let msg): return "Invalid JSON: \(msg)"
        case .missingCredentials: return "No credentials found in VCAP_SERVICES"
        case .missingHost: return "Missing 'host' in credentials"
        case .missingPort: return "Missing 'port' in credentials"
        case .missingUser: return "Missing 'user' in credentials"
        case .missingPassword: return "Missing 'password' in credentials"
        case .noHANAService: return "No HANA service found in VCAP_SERVICES"
        }
    }
}

/// Parses connection configuration from VCAP_SERVICES and custom JSON formats.
struct VCAPParser {
    /// Parse VCAP_SERVICES JSON (Cloud Foundry format).
    /// Returns the first HANA service credentials found.
    func parseVCAP(_ json: String) throws -> ConnectionConfig {
        guard let data = json.data(using: .utf8) else {
            throw VCAPParserError.invalidJSON("Cannot decode UTF-8")
        }

        let vcap: [String: Any]
        do {
            vcap = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        } catch {
            throw VCAPParserError.invalidJSON(error.localizedDescription)
        }

        // Look for hana service (HANA cockpit or HANA Cloud)
        let hanaServices: [[String: Any]]
        if let hana = vcap["hana"] as? [[String: Any]] {
            hanaServices = hana
        } else if let hanaCloud = vcap["hana-cloud"] as? [[String: Any]] {
            hanaServices = [hanaCloud]
        } else if let hanaSQL = vcap["hana-sql"] as? [[String: Any]] {
            hanaServices = [hanaSQL]
        } else {
            throw VCAPParserError.noHANAService
        }

        guard let service = hanaServices.first else {
            throw VCAPParserError.noHANAService
        }

        let name = service["name"] as? String ?? "HANA"

        guard let credentials = service["credentials"] as? [String: Any] else {
            throw VCAPParserError.missingCredentials
        }

        guard let host = credentials["host"] as? String else {
            throw VCAPParserError.missingHost
        }

        guard let port = credentials["port"] as? Int else {
            throw VCAPParserError.missingPort
        }

        guard let user = credentials["user"] as? String else {
            throw VCAPParserError.missingUser
        }

        guard let password = credentials["password"] as? String else {
            throw VCAPParserError.missingPassword
        }

        let database = credentials["database"] as? String
        let container = credentials["container"] as? String

        var config = ConnectionConfig(
            name: name,
            databaseType: .hana,
            host: host,
            port: port,
            database: database,
            username: user
        )

        if let container = container {
            config.hdiContainerName = container
            config.useHDI = true
        }

        return config
    }

    /// Parse custom Gridex JSON connection format.
    /// Supports both direct credentials and HDI container bindings.
    func parseCustomJSON(_ json: String) throws -> ConnectionConfig {
        guard let data = json.data(using: .utf8) else {
            throw VCAPParserError.invalidJSON("Cannot decode UTF-8")
        }

        let dict: [String: Any]
        do {
            dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        } catch {
            throw VCAPParserError.invalidJSON(error.localizedDescription)
        }

        let host = dict["host"] as? String ?? "localhost"
        let port = dict["port"] as? Int ?? 30013
        let user = dict["user"] as? String ?? dict["username"] as? String
        let password = dict["password"] as? String
        let database = dict["database"] as? String
        let container = dict["container"] as? String ?? dict["hdi_container"] as? String
        let hdibindings = dict["hdibindings"] as? String ?? dict["bindings"] as? String
        let name = dict["name"] as? String ?? "HANA"
        let useHDI = dict["useHDI"] as? Bool ?? dict["hdi"] as? Bool ?? (container != nil)

        // If bindings are provided as a JSON string, parse them
        var parsedBindings: String? = hdibindings
        if let bindingsStr = hdibindings,
           let bindingsData = bindingsStr.data(using: .utf8),
           let bindingsDict = try? JSONSerialization.jsonObject(with: bindingsData) as? [String: Any] {
            // Extract user/password from HDI bindings if not directly provided
            if user == nil, let bindingUser = bindingsDict["user"] as? String ?? bindingsDict["username"] as? String {
                var mutableConfig = ConnectionConfig(
                    name: name,
                    databaseType: .hana,
                    host: host,
                    port: port,
                    database: database ?? bindingsDict["database"] as? String,
                    username: bindingUser
                )
                mutableConfig.hdiContainerName = container
                mutableConfig.hdibindings = hdibindings
                mutableConfig.useHDI = useHDI
                return mutableConfig
            }
        }

        var config = ConnectionConfig(
            name: name,
            databaseType: .hana,
            host: host,
            port: port,
            database: database,
            username: user
        )

        config.hdiContainerName = container
        config.hdibindings = parsedBindings
        config.useHDI = useHDI

        return config
    }
}
