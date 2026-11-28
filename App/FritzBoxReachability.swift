// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright © 2026 Aarne Aarebye

import Foundation
import Network
import Security
import PhoneCore
import FritzTR064
import SystemAdapters

/// Probes the TR-064 TLS port the client uses (no ATS involved).
///
/// With a pinned certificate the listener only counts if it is OUR FRITZ!Box: a TLS handshake is made and the
/// leaf certificate's SHA-256 (the pin format of `URLSessionTransport`) must match the stored pin. Another
/// FRITZ!Box on a visited network then counts as not reachable, so the VPN is started; it is reported as
/// `certificateMismatch` so that a replaced or reset home box can be named. Without a stored pin the probe is a
/// plain TCP connect.
///
/// The direct variant ("am I home?") additionally prohibits VPN interfaces (see `DirectPath`), so it succeeds
/// only when the box answers over Wi-Fi/Ethernet, never through our tunnel.
struct FritzBoxReachability: Reachability {
    let host: @Sendable () -> String
    let pinned: @Sendable () -> String?

    func probeFritzBox() async -> ProbeResult { await probe(direct: false, via: nil) }

    /// Tries each physical interface (bound to it, VPN types prohibited); reachable as soon as one reaches the box.
    func probeFritzBoxDirectly() async -> ProbeResult {
        var result = ProbeResult.unreachable
        for interface in await DirectPath.physicalInterfaces() {
            switch await probe(direct: true, via: interface) {
            case .reachable: return .reachable
            case .certificateMismatch: result = .certificateMismatch
            case .unreachable: break
            }
        }
        return result
    }

    private func probe(direct: Bool, via interface: NWInterface?) async -> ProbeResult {
        let rejected = Flag()
        let parameters: NWParameters
        var timeout: TimeInterval
        if let pin = pinned(), !pin.isEmpty {
            let tls = NWProtocolTLS.Options()
            // The FRITZ!Box certificate is self-signed: the pin, not the system trust store, decides.
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                let leaf = (SecTrustCopyCertificateChain(secTrust) as? [SecCertificate])?.first
                let der = leaf.map { SecCertificateCopyData($0) as Data }
                let matches = CertificatePinning.probeMatchesPin(leafDER: der, pinned: pin)
                if !matches, der != nil { rejected.set() }
                complete(matches)
            }, DispatchQueue.global())
            parameters = NWParameters(tls: tls)
            timeout = 5
        } else {
            parameters = .tcp
            timeout = 3
        }
        if direct {
            DirectPath.excludeVPN(parameters, boundTo: interface)
            timeout = 3
        }
        let conn = NWConnection(host: NWEndpoint.Host(host()),
                                port: NWEndpoint.Port(rawValue: UInt16(FritzTR064Client.defaultPort))!, using: parameters)
        return await withCheckedContinuation { cont in
            let box = OnceBox(cont)
            @Sendable func fail() { box.resume(rejected.isSet ? .certificateMismatch : .unreachable) }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: box.resume(.reachable); conn.cancel()   // TLS: handshake done and the pin matched
                case .waiting: fail(); conn.cancel()
                case .failed: fail(); conn.cancel()                  // includes a certificate that is not ours
                case .cancelled: fail()
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { fail(); conn.cancel() }
        }
    }
}

private final class Flag: @unchecked Sendable {
    private var value = false
    private let lock = NSLock()
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private final class OnceBox: @unchecked Sendable {
    private var cont: CheckedContinuation<ProbeResult, Never>?
    private let lock = NSLock()
    init(_ c: CheckedContinuation<ProbeResult, Never>) { cont = c }
    func resume(_ v: ProbeResult) { lock.lock(); let c = cont; cont = nil; lock.unlock(); c?.resume(returning: v) }
}
