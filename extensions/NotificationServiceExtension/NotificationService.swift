//
//  NotificationService.swift
//  NotificationServiceExtension
//
//  Decrypts the body of an incoming push before iOS displays it. The server sends the
//  ciphertext as the notification body with mutable-content set; this extension opens the
//  shared Stick Protocol database in the app group, decrypts, and rewrites title/body.
//
//  Installed into ios/NotificationServiceExtension by plugins/withNotificationServiceExtension.js.
//  Ported from the pre-Expo project (ios/NotificationServiceExtension on main).
//

// `internal import`: the Expo-generated ExpoModulesProvider.swift in this target imports StickProtocol as
// internal, and Swift rejects a module imported with mixed access levels.
internal import UserNotifications
internal import Alamofire
internal import SimpleKeychain
internal import SwiftyJSON
internal import YapDatabase
internal import StickProtocol

// The extension's bundle id is "<app bundle id>.NotificationServiceExtension"; the app's id
// selects the keychain service, the app group and the shared database for both variants.
private let appBundleId: String = {
  let own = Bundle.main.bundleIdentifier ?? "com.stiiick.NotificationServiceExtension"
  return own.replacingOccurrences(of: ".NotificationServiceExtension", with: "")
}()
private let isDebugVariant = appBundleId.hasSuffix(".debug")
private let serverURL = "https://www.sticknet.org"

private enum SharedDatabase {
  static let database: YapDatabase = DatabaseSetup.setupDatabase(withBundleId: appBundleId)
}

class NotificationService: UNNotificationServiceExtension {

  var contentHandler: ((UNNotificationContent) -> Void)?
  var bestAttemptContent: UNMutableNotificationContent?
  lazy var stickProtocol = SP(service: appBundleId, accessGroup: "group." + appBundleId, db: SharedDatabase.database)

  override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    self.contentHandler = contentHandler
    bestAttemptContent = request.content.mutableCopy() as? UNMutableNotificationContent
    guard let bestAttemptContent = bestAttemptContent else {
      contentHandler(request.content)
      return
    }
    let data = bestAttemptContent.userInfo
    guard let channelId = data["channel_id"] as? String, channelId != "other_channel",
          let memberId = data["member_id"] as? String,
          let stickId = data["stick_id"] as? String else {
      contentHandler(bestAttemptContent)
      return
    }

    if stickProtocol.sessionExists(senderId: memberId, stickId: stickId) {
      applyDecryptedContent(bestAttemptContent, memberId: memberId, stickId: stickId)
      contentHandler(bestAttemptContent)
      return
    }

    // No sticky session yet for this sender/stick: fetch the sender key, then decrypt.
    let keychain = SimpleKeychain(service: appBundleId + ".auth_token", accessGroup: "group." + appBundleId, synchronizable: true)
    let authToken = (try? keychain.string(forKey: "AuthToken")) ?? ""
    let headers: HTTPHeaders = ["Authorization": "Token \(authToken)", "Accept": "application/json"]
    let params: [String: Any] = [
      "stick_id": stickId,
      "member_id": memberId,
      "is_invitation": channelId == "invitation_channel",
      "is_dev": isDebugVariant,
    ]
    AF.request(serverURL + "/api/fetch-sk/", method: .post, parameters: params, encoding: JSONEncoding.default, headers: headers)
      .validate()
      .responseData { [weak self] response in
        guard let self = self else { return }
        switch response.result {
        case .success(let value):
          let senderKey = JSON(value)["sender_key"]
          self.stickProtocol.initStickySession(
            senderId: memberId,
            stickId: stickId,
            cipherSenderKey: senderKey["key"].string,
            identityKeyId: senderKey["identity_key_id"].intValue
          )
          self.applyDecryptedContent(bestAttemptContent, memberId: memberId, stickId: stickId)
        case .failure:
          self.applyFallbackContent(bestAttemptContent)
        }
        contentHandler(bestAttemptContent)
      }
  }

  private func applyDecryptedContent(_ content: UNMutableNotificationContent, memberId: String, stickId: String) {
    guard let decrypted = stickProtocol.decryptText(senderId: memberId, stickId: stickId, cipher: content.body, isSticky: true) else {
      applyFallbackContent(content)
      return
    }
    let notification = JSON(parseJSON: decrypted)
    content.title = notification["title"].stringValue
    content.body = notification["body"].stringValue
  }

  private func applyFallbackContent(_ content: UNMutableNotificationContent) {
    content.title = "Sticknet"
    content.body = "Check out your new notifications"
  }

  override func serviceExtensionTimeWillExpire() {
    // iOS is about to kill the extension: deliver a readable placeholder instead of the ciphertext.
    if let contentHandler = contentHandler, let bestAttemptContent = bestAttemptContent {
      applyFallbackContent(bestAttemptContent)
      contentHandler(bestAttemptContent)
    }
  }
}
