#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif
import NaturalLanguage
import Translation

/// Speech and translation can be selected independently for a recording.
@available(iOS 26.0, macOS 26.0, *)
@MainActor
final class SystemLive {
  private let channel: FlutterMethodChannel
  private var speech: SystemTranscriber?
  private var startup: Task<Void, Never>?
  private var translator: TranslationSession?

  init(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
    let messenger = registrar.messenger()
    #else
    let messenger = registrar.messenger
    #endif
    channel = FlutterMethodChannel(name: "meeting_summary/system_live", binaryMessenger: messenger)
    channel.setMethodCallHandler(handle)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "capabilities":
      #if targetEnvironment(simulator)
      // TranslationSession needs a physical device with installed language models.
      result(["transcription": SystemTranscriber.isAvailable, "translation": false])
      #else
      result(["transcription": SystemTranscriber.isAvailable, "translation": true])
      #endif
    case "start":
      cancel()
      let session = SystemTranscriber()
      speech = session
      let language = args?["language"] as? String
      let vocabulary = args?["vocabulary"] as? [String] ?? []
      startup = Task { [self, session] in
        do {
          try await session.start(language: language, vocabulary: vocabulary) { [weak self, weak session] text, start, end, final in
            guard let self, let session, speech === session else { return }
            channel.invokeMethod("result", arguments: [
              "text": text, "startMs": start, "endMs": end, "final": final,
            ])
          } onError: { [weak self, weak session] error in
            guard let self, let session, speech === session else { return }
            channel.invokeMethod("error", arguments: error.localizedDescription)
          }
          result(nil)
        } catch SystemTranscriber.Failure.unsupportedLanguage {
          result(FlutterError(code: "language", message: nil, details: nil))
        } catch {
          result(Self.failure(error))
        }
      }
    case "audio":
      guard let speech, let bytes = call.arguments as? FlutterStandardTypedData else {
        result(FlutterError(code: "inactive", message: nil, details: nil))
        return
      }
      do {
        try speech.append(bytes.data)
        result(nil)
      } catch {
        result(Self.failure(error))
      }
    case "finish":
      Task { [speech] in
        do {
          try await speech?.finish()
          result(nil)
        } catch {
          result(Self.failure(error))
        }
        if self.speech === speech { self.speech = nil }
      }
    case "cancel":
      cancel()
      result(nil)
    case "translate":
      guard let text = args?["text"] as? String, let target = args?["target"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      Task {
        do {
          result(try await translate(text, from: args?["source"] as? String, to: target))
        } catch TranslationError.notInstalled {
          result(FlutterError(code: "download", message: nil, details: nil))
        } catch TranslationError.unsupportedLanguagePairing, TranslationError.unsupportedSourceLanguage,
                TranslationError.unsupportedTargetLanguage {
          result(FlutterError(code: "language", message: nil, details: nil))
        } catch {
          result(Self.failure(error))
        }
      }
    case "endTranslation":
      translator?.cancel()
      translator = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func failure(_ error: Error) -> FlutterError {
    FlutterError(code: "failed", message: error.localizedDescription, details: nil)
  }

  private func cancel() {
    startup?.cancel()
    startup = nil
    speech?.cancel()
    speech = nil
  }

  private func translate(_ text: String, from code: String?, to targetCode: String) async throws -> String {
    guard let identifier = code ?? NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue else {
      throw TranslationError.unableToIdentifyLanguage
    }
    // Speech presets use regional Mandarin and Cantonese codes; Translation takes written Chinese.
    let source = Locale.Language(identifier: identifier.hasPrefix("yue") ? "zh-Hant" :
      identifier.replacingOccurrences(of: "cmn", with: "zh"))
    let target = Locale.Language(identifier: targetCode)
    if source.languageCode == target.languageCode && source.script == target.script { return text }

    let session: TranslationSession
    if let cached = translator, cached.sourceLanguage == source, cached.targetLanguage == target {
      session = cached
    } else {
      session = TranslationSession(installedSource: source, target: target)
      translator = session
    }
    return try await session.translate(text).targetText
  }
}
