#if os(iOS)
import Flutter
import UIKit
#else
import FlutterMacOS
import Cocoa
#endif
import AuthenticationServices
import CryptoKit
import LocalAuthentication

/// Explicit recovery only. The normal startup path never reads these credentials.
enum VoiceRecovery {
  private static let queue = DispatchQueue(label: "meeting_summary.voice_recovery", qos: .userInitiated)

  @MainActor
  static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
    let messenger = registrar.messenger()
    #else
    let messenger = registrar.messenger
    #endif
    FlutterMethodChannel(name: "meeting_summary/voice_recovery", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "passkeys", "passkey":
          if #available(macOS 15, iOS 18, *) {
            if call.method == "passkeys" { result(true) }
            else { VoicePasskey.begin(args, result: result) }
          } else {
            result(call.method == "passkeys" ? false : nil)
          }
        case "biometry", "save", "read", "exists", "delete":
          queue.async {
            do {
              let value = try biometric(call.method, args)
              DispatchQueue.main.async { result(value) }
            } catch {
              DispatchQueue.main.async { result(FlutterError(code: "biometric_recovery", message: nil, details: nil)) }
            }
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  /// The key representation is opaque to the application. Its private operation
  /// requires the enrolled biometric set, even if an app copy omits its UI.
  private struct Backup: Codable {
    let enclaveKey: Data
    let peer: Data
    let ciphertext: Data
  }

  private static func biometric(_ operation: String, _ args: [String: Any]) throws -> Any? {
    let context = LAContext()
    defer { context.invalidate() }
    if operation == "biometry" {
      guard SecureEnclave.isAvailable, context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
      else { return nil }
      switch context.biometryType {
      case .touchID: return "Touch ID"
      case .faceID: return "Face ID"
      default: return nil
      }
    }

    guard let scope = args["scope"] as? String, !scope.isEmpty, let installation = args["installation"] as? String
    else { throw Failure.invalid }
    #if os(macOS)
    guard !installation.isEmpty else { throw Failure.invalid }
    #endif
    let binding = Data(SHA256.hash(data: Data("\(scope)\0\(installation)".utf8)))
    let manager = FileManager.default
    var directory = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("VoiceRecovery", isDirectory: true)
    let file = directory.appendingPathComponent(binding.map { String(format: "%02x", $0) }.joined())
    let exists = manager.fileExists(atPath: file.path)
    if operation == "exists" { return exists }
    if operation == "delete" {
      if exists { try manager.removeItem(at: file) }
      return nil
    }
    if operation == "read", !exists { return nil }

    guard let reason = args["reason"] as? String, !reason.isEmpty, SecureEnclave.isAvailable,
          context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    else { throw Failure.invalid }
    context.localizedReason = reason
    context.localizedFallbackTitle = ""
    context.touchIDAuthenticationAllowableReuseDuration = 0
    let key: SecureEnclave.P256.KeyAgreement.PrivateKey
    let peer: P256.KeyAgreement.PublicKey
    let backup: Backup?
    if operation == "save" {
      guard let access = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil
      ) else { throw Failure.invalid }
      key = try .init(accessControl: access, authenticationContext: context)
      peer = P256.KeyAgreement.PrivateKey().publicKey
      backup = nil
    } else {
      let record = try JSONDecoder().decode(Backup.self, from: Data(contentsOf: file))
      key = try .init(dataRepresentation: record.enclaveKey, authenticationContext: context)
      peer = try .init(rawRepresentation: record.peer)
      backup = record
    }
    // The ephemeral peer has no stored private key. Each operation uses a fresh
    // LAContext and the enclave performs the biometric-gated key agreement.
    let wrapping = try key.sharedSecretFromKeyAgreement(with: peer).hkdfDerivedSymmetricKey(
      using: SHA256.self, salt: binding, sharedInfo: Data("MeetingSummary biometric recovery v1".utf8), outputByteCount: 32
    )
    if let record = backup {
      let clear = try AES.GCM.open(.init(combined: record.ciphertext), using: wrapping, authenticating: binding)
      return String(data: clear, encoding: .utf8)
    }
    guard let code = args["code"] as? String, !code.isEmpty,
          let box = try AES.GCM.seal(Data(code.utf8), using: wrapping, authenticating: binding).combined
    else { throw Failure.invalid }
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try directory.setResourceValues(values)
    let record = Backup(enclaveKey: key.dataRepresentation, peer: peer.rawRepresentation, ciphertext: box)
    try JSONEncoder().encode(record).write(to: file, options: .atomic)
    return nil
  }

  private enum Failure: Error { case invalid }
}

/// Apple verifies that the signed app is associated with the configured domain.
@available(macOS 15, iOS 18, *)
@MainActor
private final class VoicePasskey: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
  private static var active: VoicePasskey?
  private let anchor: ASPresentationAnchor
  private let result: FlutterResult

  init(_ anchor: ASPresentationAnchor, _ result: @escaping FlutterResult) {
    self.anchor = anchor
    self.result = result
  }

  static func begin(_ args: [String: Any], result: @escaping FlutterResult) {
    #if os(iOS)
    let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }?.keyWindow
    #else
    let window = NSApp.keyWindow
    #endif
    guard active == nil, let window, let rp = args["rp"] as? String, !rp.isEmpty,
          let challenge = (args["challenge"] as? FlutterStandardTypedData)?.data,
          let salt = (args["salt"] as? FlutterStandardTypedData)?.data
    else { result(nil); return }
    let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rp)
    let request: ASAuthorizationRequest
    if let id = (args["credential"] as? FlutterStandardTypedData)?.data {
      let assertion = provider.createCredentialAssertionRequest(challenge: challenge)
      assertion.allowedCredentials = [.init(credentialID: id)]
      assertion.userVerificationPreference = .required
      assertion.prf = .inputValues(.saltInput1(salt))
      request = assertion
    } else if let name = args["name"] as? String, let user = (args["user"] as? FlutterStandardTypedData)?.data {
      let registration = provider.createCredentialRegistrationRequest(challenge: challenge, name: name, userID: user)
      registration.userVerificationPreference = .required
      registration.prf = .inputValues(.saltInput1(salt))
      request = registration
    } else {
      result(nil)
      return
    }
    active = VoicePasskey(window, result)
    let controller = ASAuthorizationController(authorizationRequests: [request])
    controller.presentationContextProvider = active
    controller.delegate = active
    controller.performRequests()
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
    defer { Self.active = nil }
    let id: Data
    let secret: SymmetricKey?
    if let assertion = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion {
      id = assertion.credentialID
      secret = assertion.prf?.first
    } else if let registration = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration,
              registration.prf?.isSupported == true {
      id = registration.credentialID
      secret = registration.prf?.first
    } else {
      result(nil)
      return
    }
    var fields = ["id": FlutterStandardTypedData(bytes: id)]
    if let secret { fields["secret"] = FlutterStandardTypedData(bytes: secret.withUnsafeBytes { Data($0) }) }
    result(fields)
  }

  func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
    Self.active = nil
    result(FlutterError(code: "passkey_recovery", message: nil, details: nil))
  }
}
