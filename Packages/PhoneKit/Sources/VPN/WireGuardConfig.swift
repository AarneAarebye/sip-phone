// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright © 2026 Aarne Aarebye

import Foundation

/// Light structural check of a wg-quick config, done in the app before anything touches the system.
/// The full parse happens in the tunnel provider (WireGuardKit types). Error messages never include
/// values from the config, so they are safe to show and log.
public enum WireGuardConfigCheck {
    /// Returns the first peer's `Endpoint` (host:port, used as the VPN's display server address).
    public static func validate(_ text: String) throws -> String {
        var sections: [(name: String, keys: [String: String])] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = (raw.firstIndex(of: "#").map { raw[..<$0] } ?? raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                sections.append((line.lowercased(), [:]))
            } else if let eq = line.firstIndex(of: "="), !sections.isEmpty {
                let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                sections[sections.count - 1].keys[key] = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            } else {
                throw VPNError.invalidConfig("Unexpected line outside [Interface] or [Peer] sections.")
            }
        }
        let interfaces = sections.filter { $0.name == "[interface]" }
        guard interfaces.count == 1, let iface = interfaces.first?.keys else {
            throw VPNError.invalidConfig("The configuration must contain exactly one [Interface] section.")
        }
        guard isKey(iface["privatekey"]) else { throw VPNError.invalidConfig("[Interface] PrivateKey is missing or isn’t a valid WireGuard key") }
        guard iface["address"]?.isEmpty == false else { throw VPNError.invalidConfig("[Interface] Address is missing") }
        let peers = sections.filter { $0.name == "[peer]" }.map(\.keys)
        guard !peers.isEmpty else { throw VPNError.invalidConfig("No [Peer] section") }
        guard peers.allSatisfy({ isKey($0["publickey"]) }) else { throw VPNError.invalidConfig("[Peer] PublicKey is missing or isn’t a valid WireGuard key") }
        guard let endpoint = peers.compactMap({ $0["endpoint"] }).first(where: { $0.contains(":") }) else {
            throw VPNError.invalidConfig("[Peer] Endpoint (host:port) is missing")
        }
        return endpoint
    }

    private static func isKey(_ value: String?) -> Bool {
        guard let value, let data = Data(base64Encoded: value) else { return false }
        return data.count == 32
    }
}

/// The one place where the wg-quick config crosses from the app to the system-extension tunnel.
///
/// It travels in the `options` of `NETunnelProviderSession.startTunnel(options:)`: kept in memory only,
/// never written to the VPN preferences (`providerConfiguration`/`passwordReference`). A system extension
/// runs as root outside the user session and cannot read the user's (data protection) keychain, so the
/// app reads the config from its own keychain and hands it over at every start. Consequence: the tunnel
/// can only be started by this app (a start from System Settings has no options and fails cleanly).
///
/// `splitTunnel` tells the extension that the config was rewritten for a split tunnel (see `SplitTunnelConfig`),
/// so its DNS servers answer only for the home domain instead of every lookup.
public enum TunnelConfigHandoff {
    static let optionKey = "wgQuickConfig"
    static let splitTunnelKey = "splitTunnel"
    public static func startOptions(config: String, splitTunnel: Bool = false) -> [String: NSObject] {
        var options: [String: NSObject] = [optionKey: config as NSString]
        if splitTunnel { options[splitTunnelKey] = NSNumber(value: true) }
        return options
    }
    public static func config(fromStartOptions options: [String: NSObject]?) -> String? {
        (options?[optionKey] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    public static func isSplitTunnel(startOptions options: [String: NSObject]?) -> Bool {
        (options?[splitTunnelKey] as? NSNumber)?.boolValue ?? false
    }
    /// The DNS domains the tunnel's DNS servers answer for in split mode (the FRITZ!Box's local domain plus
    /// any search domains of the config); every other lookup uses the Mac's normal DNS.
    public static let splitDNSDomains = ["fritz.box"]
}
