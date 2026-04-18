// HDIBindings.swift
// Gridex
//
// SAP HANA HDI (HANA Deployment Infrastructure) bindings model.
// Used for connecting to HANA via HDI containers.

import Foundation

/// HDI bindings extracted from VCAP_SERVICES or custom JSON config.
/// Each entry represents a service binding with connection credentials.
struct HDIBindings: Codable, Sendable, Hashable {
    var bindings: [HDIServiceBinding]?

    enum CodingKeys: String, CodingKey {
        case bindings
    }

    init(bindings: [HDIServiceBinding]? = nil) {
        self.bindings = bindings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // Handle both { "bindings": [...] } and [...] formats
        if let bindingsArray = try? container.decode([HDIServiceBinding].self, forKey: .bindings) {
            self.bindings = bindingsArray
        } else {
            // Try decoding as top-level array
            self.bindings = try? [HDIServiceBinding](from: decoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(bindings, forKey: .bindings)
    }
}

struct HDIServiceBinding: Codable, Sendable, Hashable, Identifiable {
    var id: String { name ?? host ?? "unknown" }
    var name: String?
    var host: String?
    var port: Int?
    var user: String?
    var password: String?
    var schema: String?
    var certificate: String?
    var type: String?

    enum CodingKeys: String, CodingKey {
        case name
        case host
        case port
        case user
        case password
        case schema
        case certificate
        case type
    }
}
