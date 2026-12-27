import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let registry = engineBridge.pluginRegistry
    GeneratedPluginRegistrant.register(with: registry)
    if let registrar = registry.registrar(forPlugin: "ModelStorage") {
      FlutterMethodChannel(name: "meeting_summary/model_storage", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, result in
          guard call.method == "freeBytes", let path = call.arguments as? String else {
            result(FlutterMethodNotImplemented)
            return
          }
          let info = try? FileManager.default.attributesOfFileSystem(forPath: path)
          result(info?[.systemFreeSize])
        }
    }
    if let registrar = registry.registrar(forPlugin: "AudioDecoder") {
      AudioDecoder.register(with: registrar)
    }
    if let registrar = registry.registrar(forPlugin: "VoiceRecovery") {
      VoiceRecovery.register(with: registrar)
    }
    if let registrar = registry.registrar(forPlugin: "RecordingActivity") {
      RecordingActivityBridge.register(with: registrar.messenger())
    }
    if #available(iOS 26.0, *), let registrar = registry.registrar(forPlugin: "SystemLive") {
      _ = SystemLive(with: registrar)
    }
  }
}
