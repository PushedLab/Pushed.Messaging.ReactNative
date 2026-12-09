import Foundation
import CommonCrypto
import Security

@objc(PushedCoreClient)
public class PushedCoreClient: NSObject {
    private static func log(_ message: String) {
        print("[PushedCore] \(message)")
    }

    // Shared Keychain identifiers (same as in PushedIosLib)
    private static let clientTokenAccount = "pushed_token"
    private static let clientTokenService = "pushed_messaging_service"

    private static let kPushedAppGroupIdentifier = "group.ru.pushed.messaging"

    private static var sharedDefaults: UserDefaults? {
        return UserDefaults(suiteName: kPushedAppGroupIdentifier)
    }

    /// The App Group is the only store both processes share. The Keychain item is written
    /// without an access group, so it stays with the app, and its value is AES-encrypted
    /// with a key the extension does not have.
    public static func loadClientToken() -> String {
        if let token = sharedDefaults?.string(forKey: "pushedMessaging.clientToken"),
           !token.isEmpty {
            log("Loaded clientToken from App Group")
            return token
        }
        log("No clientToken in App Group — falling back to Keychain")
        return loadClientTokenFromKeychain()
    }

    /// Host of the environment the app registered in. A dev build must not confirm
    /// against production.
    private static var pubHost: String {
        return sharedDefaults?.string(forKey: "pushedMessaging.pubHost") ?? "pub.multipushed.ru"
    }

    /// Load client token from Keychain (shared between app and extension)
    @objc
    public static func loadClientTokenFromKeychain() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: clientTokenAccount,
            kSecAttrService as String: clientTokenService,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess, let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            log("No clientToken found in Keychain (status: \(status))")
            return ""
        }

        return decryptIfNeeded(token)
    }

    // MARK: - Token at rest

    /// The SDK stores the token AES-encrypted behind an "encrypted:" marker. Reading the
    /// raw Keychain value and sending it as the clientToken fails authorization, which is
    /// exactly what used to happen here. Mirrors PushedMessaging.getSecToken.
    private static let mainKey = "Rt9n4BbW7Y97fhUkyygddZ8sr8xPNYaU"
    private static let mainIv = "xjPamAwc7QLYQkhm"

    static func decryptIfNeeded(_ stored: String) -> String {
        guard let decrypted = aesDecrypt(stored), decrypted.hasPrefix("encrypted:") else {
            // Written before encryption was introduced — already plain.
            log("Keychain token is not encrypted, using as is")
            return stored
        }
        return decrypted.replacingOccurrences(of: "encrypted:", with: "")
    }

    private static func aesDecrypt(_ message: String) -> String? {
        guard let data = Data(base64Encoded: message),
              let ivData = mainIv.data(using: .utf8),
              let keyData = mainKey.data(using: .utf8) else { return nil }

        let cryptLength = size_t(data.count + kCCBlockSizeAES128)
        var cryptData = Data(count: cryptLength)
        var numBytesDecrypted: size_t = 0

        let cryptStatus = cryptData.withUnsafeMutableBytes { cryptBytes in
            data.withUnsafeBytes { dataBytes in
                ivData.withUnsafeBytes { ivBytes in
                    keyData.withUnsafeBytes { keyBytes in
                        CCCrypt(CCOperation(kCCDecrypt),
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyBytes, size_t(kCCKeySizeAES128),
                                ivBytes,
                                dataBytes, data.count,
                                cryptBytes, cryptLength,
                                &numBytesDecrypted)
                    }
                }
            }
        }

        guard UInt32(cryptStatus) == UInt32(kCCSuccess) else { return nil }
        cryptData.removeSubrange(numBytesDecrypted..<cryptData.count)
        return String(data: cryptData, encoding: .utf8)
    }

    /// Confirm APNs delivery (used by Notification Service Extension)
    @objc
    public static func confirmApnsDelivery(_ messageId: String) {
        confirmApnsDelivery(messageId) { _ in }
    }

    /// Confirm APNs delivery with completion flag (success/failure)
    public static func confirmApnsDelivery(_ messageId: String, completion: @escaping (Bool) -> Void) {
        log("Confirming APNs delivery for messageId: \(messageId)")

        let clientToken = loadClientToken()
        guard !clientToken.isEmpty else {
            log("ERROR: clientToken is empty")
            completion(false)
            return
        }

        let credentials = "\(clientToken):\(messageId)"
        guard let credentialsData = credentials.data(using: .utf8) else {
            log("ERROR: Could not encode credentials")
            completion(false)
            return
        }
        let basicAuth = "Basic \(credentialsData.base64EncodedString())"

        guard let url = URL(string: "https://\(pubHost)/v2/confirm?transportKind=Apns") else {
            log("ERROR: Invalid confirm URL")
            completion(false)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(basicAuth, forHTTPHeaderField: "Authorization")

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                log("Confirm request error: \(error.localizedDescription)")
                completion(false)
                return
            }
            guard let http = response as? HTTPURLResponse else {
                log("ERROR: No HTTPURLResponse")
                completion(false)
                return
            }
            let body = data.flatMap { String(data: $0, encoding: .utf8) } ?? "<no body>"
            if (200...299).contains(http.statusCode) {
                log("Confirm APNs SUCCESS: status=\(http.statusCode), body=\(body)")
                completion(true)
            } else {
                log("Confirm APNs ERROR: status=\(http.statusCode), body=\(body)")
                completion(false)
            }
        }

        task.resume()
    }

    /// Send client interaction (1=SHOW, 2=CLICK)
    @objc
    public static func sendInteraction(_ interaction: Int, messageId: String) {
        guard interaction == 1 || interaction == 2 else {
            log("ERROR: Unsupported interaction value: \(interaction)")
            return
        }
        let interactionName = interaction == 1 ? "SHOW" : "CLICK"
        log("Starting \(interactionName) interaction for messageId: \(messageId)")

        let clientToken = loadClientToken()
        guard !clientToken.isEmpty else {
            log("ERROR: clientToken is empty")
            return
        }

        let urlString = "https://api.multipushed.ru/v2/mobile-push/confirm-client-interaction?clientInteraction=\(interaction)"
        guard let url = URL(string: urlString) else {
            log("ERROR: Invalid interaction URL: \(urlString)")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")

        let basicAuth = "Basic " + Data("\(clientToken):\(messageId)".utf8).base64EncodedString()
        request.addValue(basicAuth, forHTTPHeaderField: "Authorization")

        let body: [String: Any] = [
            "clientToken": clientToken,
            "messageId": messageId
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            log("ERROR: JSON Serialization Error: \(error.localizedDescription)")
            return
        }

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                log("\(interactionName) request error: \(error.localizedDescription)")
                return
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                log("ERROR: No HTTPURLResponse")
                return
            }

            let status = httpResponse.statusCode
            let responseBody = data.flatMap { String(data: $0, encoding: .utf8) } ?? "<no body>"

            if (200...299).contains(status) {
                log("\(interactionName) SUCCESS - Status: \(status), Body: \(responseBody)")
            } else {
                log("\(interactionName) ERROR - Status: \(status), Body: \(responseBody)")
            }
        }

        task.resume()
    }
}


