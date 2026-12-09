import Foundation
import React
import UIKit
import PushedMessagingiOSLibrary

/// Bridge between React Native and PushedMessagingiOSLibrary.
///
/// Everything below the bridge lives in the shared native SDK — this file only
/// translates its API into promises and events. The only iOS code this package still
/// owns is PushedExtensionHelper/PushedCoreClient, which a Notification Service
/// Extension can link without pulling in UIKit or React.
private func isAppExtension() -> Bool {
    return Bundle.main.bundlePath.hasSuffix(".appex")
}

/// The SDK reads the applicationId from here when refreshing the client token.
private let kApplicationIdDefaultsKey = "pushed_plugin_applicationId"

/// Reported to the server instead of the native SDK's own version. Without it every React
/// Native install looks like a native one in the dashboard.
///
/// Keep in sync with the version in package.json.
private let kPushedReactNativeVersion = "1.2.1"
private let kPushedSdkVersion = "iOS React Native \(kPushedReactNativeVersion)"

@objc(PushedReactNative)
public class PushedReactNative: RCTEventEmitter {

    /// startService resolves once, but the token can arrive either immediately (already
    /// stored) or later over the network. Kept here so the callback resolves at most once.
    private var pendingTokenResolve: RCTPromiseResolveBlock?

    /// The bridge owns the instance, so the AppDelegate cannot reach it directly.
    private static weak var shared: PushedReactNative?

    /// messageIds already handed to JS. The SDK forwards an APNS copy of a message that
    /// may have arrived over the socket first, and the host has to tell them apart itself.
    private static var deliveredMessageIds: [String] = []

    /// APNS messages arrive here instead of through the AppDelegate: React Native owns
    /// the AppDelegate, so the SDK cannot forward anything into this module on its own.
    private static func deliverApnsMessage(_ userInfo: [AnyHashable: Any]) {
        guard let module = shared else { return }

        var payload: [String: Any] = [:]
        for (key, value) in userInfo {
            guard let key = key as? String, key != "aps" else { continue }
            payload[key] = value
        }

        if let messageId = payload["messageId"] as? String {
            if deliveredMessageIds.contains(messageId) { return }
            deliveredMessageIds.append(messageId)
            if deliveredMessageIds.count > 50 { deliveredMessageIds.removeFirst() }
        }

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        module.sendPushReceived(json)
    }

    /// Lets the socket path share the dedup list with the APNS one.
    private static func noteDelivered(_ message: String) {
        guard let data = message.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let json = parsed as? [String: Any],
              let messageId = json["messageId"] as? String else { return }
        guard !deliveredMessageIds.contains(messageId) else { return }
        deliveredMessageIds.append(messageId)
        if deliveredMessageIds.count > 50 { deliveredMessageIds.removeFirst() }
    }

    /// Must be called from application(_:didFinishLaunchingWithOptions:) before it
    /// returns — BGTaskScheduler refuses handlers registered later, and submitting a task
    /// whose identifier is permitted in Info.plist but has no handler kills the app.
    ///
    /// Cannot live in startService: JS calls that long after launch.
    @objc public static func registerBackgroundTasks() {
        if #available(iOS 13.0, *) {
            PushedMessagingiOSLibrary.registerBackgroundTaskHandlersAtLaunch()
        }
    }

    @objc(startService:applicationId:withResolver:withRejecter:)
    func startService(serviceName: String,
                      applicationId: String?,
                      resolve: @escaping RCTPromiseResolveBlock,
                      reject: @escaping RCTPromiseRejectBlock) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            if isAppExtension() {
                reject("APP_EXTENSION", "startService is not available in an app extension", nil)
                return
            }
            guard let appDelegate = UIApplication.shared.delegate else {
                reject("NO_DELEGATE", "UIApplication.shared.delegate is nil", nil)
                return
            }

            if let applicationId = applicationId, !applicationId.isEmpty {
                UserDefaults.standard.set(applicationId, forKey: kApplicationIdDefaultsKey)
            }

            Self.shared = self
            self.pendingTokenResolve = resolve

            // React Native owns the AppDelegate, so the SDK must not look the original
            // implementations up on the live object — that resolves back to its own proxy.
            PushedMessagingiOSLibrary.hostOwnsAppDelegate = false

            PushedMessagingiOSLibrary.onApnsMessageReceived = { userInfo in
                Self.deliverApnsMessage(userInfo)
            }

            PushedMessagingiOSLibrary.onClientTokenReceived = { [weak self] token in
                // The token can be issued long after startService resolved — on a cold
                // start, or after a reset — so it has to reach JS as an event too.
                self?.sendEvent(withName: "TOKEN_UPDATED", body: ["token": token])
                self?.resolveToken(token)
            }

            PushedMessagingiOSLibrary.onWebSocketMessageReceived = { [weak self] message in
                Self.noteDelivered(message)
                self?.sendPushReceived(message)
                // Handled here — the JS layer decides whether to display anything
                return true
            }

            PushedMessagingiOSLibrary.setup(appDelegate,
                                            askPermissions: true,
                                            loggerEnabled: true,
                                            useAPNS: true,
                                            enableWebSocket: true,
                                            sdkVersion: kPushedSdkVersion)

            // A token stored from a previous launch is available right away
            if let token = PushedMessagingiOSLibrary.clientToken, !token.isEmpty {
                self.resolveToken(token)
            }
        }
    }

    private func resolveToken(_ token: String) {
        guard let resolve = pendingTokenResolve else { return }
        pendingTokenResolve = nil
        resolve(token)
    }

    // MARK: - VoIP

    /// PushKit + CallKit. Off until the host asks for it: a voip token requires a VoIP
    /// Services Certificate and the `voip` background mode, and registering without them
    /// fails. `callerName` is the label on the system call screen.
    @objc(enableVoip:withResolver:withRejecter:)
    func enableVoip(callerName: String?,
                    resolve: @escaping RCTPromiseResolveBlock,
                    reject: @escaping RCTPromiseRejectBlock) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            // PushKit issues the token asynchronously, so on a first launch it does not
            // exist yet when this resolves. The event is the only way JS gets it then.
            PushedMessagingiOSLibrary.onVoipTokenReceived = { [weak self] voipToken in
                self?.sendEvent(withName: "VOIP_TOKEN_UPDATED", body: ["voipToken": voipToken])
            }

            PushedMessagingiOSLibrary.onIncomingCall = { [weak self] call in
                self?.sendCallEvent("CALL_INCOMING", call)
            }
            PushedMessagingiOSLibrary.onCallAnswered = { [weak self] call in
                self?.sendCallEvent("CALL_ANSWERED", call)
            }
            PushedMessagingiOSLibrary.onCallDeclined = { [weak self] call in
                self?.sendCallEvent("CALL_DECLINED", call)
            }

            let name = (callerName?.isEmpty ?? true) ? "Pushed" : callerName!
            PushedMessagingiOSLibrary.enableVoip(callerName: name)
            resolve(PushedMessagingiOSLibrary.voipToken)
        }
    }

    @objc(disableVoip:withRejecter:)
    func disableVoip(resolve: @escaping RCTPromiseResolveBlock,
                     reject: @escaping RCTPromiseRejectBlock) {
        PushedMessagingiOSLibrary.disableVoip()
        resolve(nil)
    }

    /// Dismisses the system call screen: remote hangup, or the JS side gave up on the call.
    @objc(endCall:withResolver:withRejecter:)
    func endCall(callId: String,
                 resolve: @escaping RCTPromiseResolveBlock,
                 reject: @escaping RCTPromiseRejectBlock) {
        PushedMessagingiOSLibrary.reportCallEnded(callId)
        resolve(nil)
    }

    private func sendCallEvent(_ name: String, _ call: PushedCall) {
        var body: [String: Any] = [
            "callId": call.callId,
            "displayName": call.displayName,
        ]
        // The payload is whatever the backend put in the voip push, so it is only passed
        // on when it survives JSON encoding.
        if JSONSerialization.isValidJSONObject(call.payload),
           let data = try? JSONSerialization.data(withJSONObject: call.payload),
           let json = String(data: data, encoding: .utf8) {
            body["payload"] = json
        }
        sendEvent(withName: name, body: body)
    }

    @objc(stopService:withRejecter:)
    func stopService(resolve: RCTPromiseResolveBlock, reject: RCTPromiseRejectBlock) {
        PushedMessagingiOSLibrary.disableWebSocket()
        PushedMessagingiOSLibrary.disableAPNS()
        resolve(nil)
    }

    /// Drops the stored client token so the next startService registers a fresh one.
    /// Needed when a token ends up owned by the wrong Pushed application: ownership is
    /// claimed by whoever publishes into it first and only a new token can undo that.
    @objc(resetToken:withRejecter:)
    func resetToken(resolve: @escaping RCTPromiseResolveBlock,
                    reject: @escaping RCTPromiseRejectBlock) {
        PushedMessagingiOSLibrary.clearTokenForTesting()
        resolve(true)
    }

    @objc(addListener:)
    override public func addListener(_ eventName: String) {
        super.addListener(eventName)
    }

    @objc(removeListeners:)
    override public func removeListeners(_ count: Double) {
        super.removeListeners(count)
    }

    override static public func moduleName() -> String! {
        return "PushedReactNative"
    }

    override public func supportedEvents() -> [String]! {
        return [
            "PUSH_RECEIVED",
            "TOKEN_UPDATED",
            "VOIP_TOKEN_UPDATED",
            "CALL_INCOMING",
            "CALL_ANSWERED",
            "CALL_DECLINED",
        ]
    }

    /// `shouldDisplay` carries the SDK's rule on who draws the banner: false when iOS
    /// already presents the APNS alert itself, or when this message was shown earlier by
    /// the notification extension. The payload reaches JS either way — only the display is
    /// gated, so the UI can still update.
    @objc public func sendPushReceived(_ message: String) {
        let messageId = Self.messageId(from: message)
        let shouldDisplay: Bool
        if let messageId = messageId {
            shouldDisplay = PushedMessagingiOSLibrary.shouldHostDisplayNotification(messageId: messageId)
        } else {
            shouldDisplay = PushedMessagingiOSLibrary.shouldHostDisplayWebSocketNotification
        }

        sendEvent(withName: "PUSH_RECEIVED", body: [
            "message": message,
            "shouldDisplay": shouldDisplay,
        ])
    }

    private static func messageId(from message: String) -> String? {
        guard let data = message.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let json = parsed as? [String: Any] else { return nil }
        return json["messageId"] as? String
    }

    override static public func requiresMainQueueSetup() -> Bool {
        return true
    }

    // MARK: - Application ID

    /// Lets the JS layer set the applicationId before the token is created.
    @objc(setApplicationId:)
    func setApplicationId(applicationId: String) {
        UserDefaults.standard.set(applicationId, forKey: kApplicationIdDefaultsKey)
        PushedMessagingiOSLibrary.refreshTokenWithApplicationId(applicationId)
    }
}
