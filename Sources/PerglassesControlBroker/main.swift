import PerglassesControl
import Foundation
import Security

/// Per-connection XPC session wrapper verifying caller signing identifier via Security.framework.
/// Only `com.perglasses.app.macOS` (human UI) may call `mintGrantJSON` or `revokeGrants`;
/// `Helpers/perglasses` MCP callers are restricted strictly to `executeControlJSON` and `statusJSON`.
final class ControlXPCPeer: NSObject, PerglassesControlXPCProtocol, @unchecked Sendable {
    let broker: AXBroker
    let isHumanUI: Bool
    let peerPID: Int32

    init(broker: AXBroker, isHumanUI: Bool, peerPID: Int32) {
        self.broker = broker
        self.isHumanUI = isHumanUI
        self.peerPID = peerPID
    }

    func executeControlJSON(_ requestJSON: String, reply: @escaping (String) -> Void) {
        guard let data = requestJSON.data(using: .utf8),
              let req = try? JSONDecoder().decode(ControlRPCRequest.self, from: data) else {
            reply("{\"ok\":false,\"error\":\"invalid_request_json\"}")
            return
        }
        reply(broker.execute(req, authenticatedPeerPID: peerPID))
    }

    func mintGrantJSON(_ requestJSON: String, reply: @escaping (String) -> Void) {
        guard isHumanUI else {
            broker.audit.append(ControlAuditEntry(
                operation: "mint_grant",
                outcome: "denied",
                errorCode: ControlErrorCode.unauthorizedCaller.rawValue
            ))
            reply("{\"ok\":false,\"error_code\":\"unauthorized_caller\"}")
            return
        }
        guard let data = requestJSON.data(using: .utf8),
              let req = try? JSONDecoder().decode(MintGrantRequest.self, from: data) else {
            reply("{\"ok\":false,\"error\":\"invalid_mint_json\"}")
            return
        }
        reply(broker.mintGrant(req))
    }

    func revokeGrants(_ reason: String, reply: @escaping (String) -> Void) {
        guard isHumanUI else {
            reply("{\"ok\":false,\"error_code\":\"unauthorized_caller\"}")
            return
        }
        broker.revokeAll(reason: reason)
        reply("{\"ok\":true,\"revoked\":true}")
    }

    func statusJSON(_ reply: @escaping (String) -> Void) {
        // NEVER disclose raw bearer `grant_id` tokens to non-human-UI XPC peers!
        reply(broker.statusJSON(includeBearerGrantIDs: isHumanUI))
    }

    func setSheetOpen(_ open: Bool, reply: @escaping (String) -> Void) {
        guard isHumanUI else {
            reply("{\"ok\":false,\"error_code\":\"unauthorized_caller\"}")
            return
        }
        broker.setSheetOpen(open)
        reply("{\"ok\":true,\"sheet_open\":\(open ? "true" : "false")}")
    }

    func pauseGrant(_ reason: String, reply: @escaping (String) -> Void) {
        guard isHumanUI else {
            reply("{\"ok\":false,\"error_code\":\"unauthorized_caller\"}")
            return
        }
        broker.pauseGrant(reason: reason)
        reply("{\"ok\":true,\"paused\":true}")
    }

    func resumeGrant(_ reply: @escaping (String) -> Void) {
        guard isHumanUI else {
            reply("{\"ok\":false,\"error_code\":\"unauthorized_caller\"}")
            return
        }
        broker.resumeGrant()
        reply("{\"ok\":true,\"resumed\":true}")
    }

    func approveActionOnce(_ grantID: String, fingerprint: String, reply: @escaping (String) -> Void) {
        guard isHumanUI else {
            reply("{\"ok\":false,\"error_code\":\"unauthorized_caller\"}")
            return
        }
        reply(broker.approveActionOnce(grantID: grantID, fingerprint: fingerprint))
    }

    func reconcileReceiptJSON(_ idempotencyKey: String, principalID: String, runID: String, grantID: String, requestFingerprint: String, reply: @escaping (String) -> Void) {
        reply(broker.reconcileReceipt(
            idempotencyKey: idempotencyKey,
            principalID: principalID,
            runID: runID,
            grantID: grantID,
            requestFingerprint: requestFingerprint,
            authenticatedPeerPID: peerPID
        ))
    }
}

/// XPC service delegate enforcing `NSXPCConnection.setCodeSigningRequirement` (Team ID `G5AR6VCNMA`) on every peer.
final class ControlXPCDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let broker = AXBroker()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        // Kernel-enforced bidirectional Team ID pin — rejects unsigned or foreign-signed callers automatically.
        newConnection.setCodeSigningRequirement(ControlXPCConstants.codeSigningRequirement)
        let peerPID = newConnection.processIdentifier
        let isHumanUI = Self.signingIdentifier(for: peerPID) == "com.perglasses.app.macOS"
        let peer = ControlXPCPeer(broker: broker, isHumanUI: isHumanUI, peerPID: peerPID)
        newConnection.exportedInterface = NSXPCInterface(with: PerglassesControlXPCProtocol.self)
        newConnection.exportedObject = peer
        if isHumanUI {
            // Only human UI disconnect revokes the grant; unrelated MCP disconnects never clobber an active session.
            newConnection.invalidationHandler = { [weak self] in
                self?.broker.revokeAll(reason: "ui_xpc_disconnected")
            }
            newConnection.interruptionHandler = { [weak self] in
                self?.broker.revokeAll(reason: "ui_xpc_interrupted")
            }
        }
        newConnection.resume()
        return true
    }

    private static func signingIdentifier(for pid: pid_t) -> String? {
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoIdentifier as String] as? String
    }
}

let delegate = ControlXPCDelegate()
let listener = NSXPCListener(machServiceName: ControlXPCConstants.machServiceName)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
