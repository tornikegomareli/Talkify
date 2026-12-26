import AppKit

/// Injectable speech, insertion, permission, HUD, and usage boundaries for
/// Direct Dictation, following the TextInsertionService.Dependencies
/// template: a struct of closures with a live default, so the controller's
/// begin guards, outcome routing, and cancellation races can run against
/// fakes instead of a live microphone, Accessibility, and pasteboard.
extension DirectDictationController {
  struct Dependencies {
    // Speech recognition. Languages and warming are Apple Speech's own; the
    // session itself runs through a Recognizer, fed by the microphone: the
    // chosen Catalog Model once it is warm, Apple Speech otherwise.
    let setDownloadHandler: @Sendable (
      @escaping @Sendable (SpeechRecognitionService.ModelDownload) -> Void
    ) async -> Void
    let resolveLocale: @Sendable (String?) async throws -> Locale
    let supportedLocale: @Sendable (String) async -> Locale?
    let retainOnly: @Sendable ([Locale]) async -> Void
    /// The Vocabulary, handed to the Recognizer as its hints before anything
    /// warms.
    let setVocabulary: @Sendable ([String]) async -> Void
    let prewarm: @Sendable (Locale) async throws -> Void
    /// Loads and warms the chosen Catalog Model, or releases it when Apple
    /// Speech is chosen. Never throws: a failure is the next session's
    /// fallback, and Apple Speech is already warm.
    let prepareRecognizer: @Sendable () async -> Void
    let startRecognition: @Sendable (
      Locale,
      _ updateHandler: @escaping @Sendable (SpeechRecognitionService.Update) -> Void,
      _ failureHandler: @escaping @Sendable (String) -> Void,
      _ levelHandler: @escaping @Sendable (Float) -> Void
    ) async throws -> Void
    let finishRecognition: @Sendable () async throws -> String
    let cancelRecognition: @Sendable () async -> Void
    let shutDownRecognition: @Sendable () async -> Void

    /// Translation, whole. A collaborator rather than a seam: it has its own
    /// seam one layer down, and Settings talks to it directly.
    let translation: TranslationCoordinator

    // Text insertion.
    let captureFocusedTarget: @MainActor () -> TextInsertionService.Target?
    let insertText: @MainActor (
      String, TextInsertionService.Target?, InsertionDestination,
      TextInsertionService.InsertionMethod
    ) async -> TextInsertionService.InsertionOutcome

    // Permissions and the dialogs that explain them.
    let requestMicrophoneAccess: @Sendable () async -> Bool
    let requestSpeechAccess: @Sendable () async -> Bool
    let requestAccessibilityAccess: @MainActor () -> Void
    let hasAccessibilityAccess: @MainActor () -> Bool
    let isPermissionAlertPresenting: @MainActor () -> Bool
    let showAccessibilitySetupAlert: @MainActor () -> Void
    let showRelaunchAlert: @MainActor () -> Void

    // The HUD surface dictation drives.
    let showListening: @MainActor (
      _ displayID: CGDirectDisplayID?,
      _ isLatched: Bool,
      _ settings: DictationSessionSettings,
      _ languageTag: String?
    ) -> Void
    let showLatched: @MainActor () -> Void
    let showLiveText: @MainActor (_ committed: String, _ volatile: String) -> Void
    let showFinalizing: @MainActor () -> Void
    /// The visible shaping phase: the HUD stays up saying which prompt is
    /// rewriting the finished words instead of dismissing into silence.
    let showShaping: @MainActor (_ promptName: String) -> Void
    /// The recording-time caption naming the session's current shaping pick;
    /// nil clears it.
    let showShapingChoice: @MainActor (_ label: String?) -> Void
    let showMessage: @MainActor (String, CGDirectDisplayID?) -> Void
    let showModelDownload: @MainActor (String?) -> Void
    let showAudioLevel: @MainActor (Float) -> Void
    let hideHUD: @MainActor () -> Void
    let playPasteSound: @MainActor () -> Void

    /// Arms and disarms the tap's bare-arrow capture. The live tap lives
    /// inside the controller, which drives it directly beside this call;
    /// the closure is the seam that lets tests see the toggling.
    let setShapingCycleCaptureEnabled: @MainActor (Bool) -> Void

    // Usage aggregation.
    let recordSession: @MainActor (
      _ wordCount: Int, _ speakingDuration: TimeInterval
    ) async -> Void

    // Transcription history, written only while its setting is on.
    let recordHistory: @Sendable (
      _ text: String,
      _ translation: DictationHistoryStore.Translation?,
      _ source: String?,
      _ folder: URL
    ) async -> Void

    // The beta prompt shaping pass; passthrough on any failure.
    let shapeText: @Sendable (
      _ text: String, _ prompt: ShapingPrompt
    ) async -> String

    /// Builds the production boundaries around the live services the
    /// controller previously constructed itself.
    @MainActor
    static func live(
      hudController: DictationHUDController,
      usageTracker: UsageTracker,
      textInsertionService: TextInsertionService,
      recognizerStore: RecognizerStore
    ) -> Self {
      let speechService = SpeechRecognitionService()
      let recognizers = DictationRecognizers(
        appleSpeech: speechService,
        store: recognizerStore,
        load: DictationRecognizers.loadCatalogModel
      )
      let historyStore = DictationHistoryStore()

      return Self(
        setDownloadHandler: { await speechService.setDownloadHandler($0) },
        resolveLocale: { try await speechService.resolveLocale(identifier: $0) },
        supportedLocale: { await speechService.supportedLocale(identifier: $0) },
        retainOnly: { await speechService.retainOnly(locales: $0) },
        // In the order they were added, the newest last: until something ranks
        // them, recency is the best guess at what is likeliest.
        setVocabulary: { await recognizers.setHints($0) },
        prewarm: { try await speechService.prewarm(locale: $0) },
        prepareRecognizer: { await recognizers.prepare() },
        startRecognition: { locale, updateHandler, failureHandler, levelHandler in
          try await recognizers.start(
            locale: locale,
            updateHandler: updateHandler,
            failureHandler: failureHandler,
            levelHandler: levelHandler
          )
        },
        finishRecognition: { try await recognizers.finish() },
        cancelRecognition: { await recognizers.cancel() },
        shutDownRecognition: {
          await recognizers.cancel()
          await speechService.shutDown()
        },
        translation: TranslationCoordinator(
          service: TranslationService(client: .live)
        ),
        captureFocusedTarget: { textInsertionService.captureFocusedTarget() },
        insertText: {
          await textInsertionService.insert($0, into: $1, destination: $2, method: $3)
        },
        requestMicrophoneAccess: { await PermissionService.requestMicrophoneAccess() },
        requestSpeechAccess: { await PermissionService.requestSpeechAccess() },
        requestAccessibilityAccess: { PermissionService.requestAccessibilityAccess() },
        hasAccessibilityAccess: { PermissionService.hasAccessibilityAccess },
        isPermissionAlertPresenting: { PermissionAlert.isPresenting },
        showAccessibilitySetupAlert: { PermissionAlert.requestAccessibilitySetup() },
        showRelaunchAlert: { PermissionAlert.requestRelaunch() },
        showListening: { displayID, isLatched, settings, languageTag in
          hudController.showListening(
            on: displayID,
            isLatched: isLatched,
            settings: settings,
            languageTag: languageTag
          )
        },
        showLatched: { hudController.showLatched() },
        showLiveText: { hudController.showLiveText($0, volatile: $1) },
        showFinalizing: { hudController.showFinalizing() },
        showShaping: { hudController.showShaping(with: $0) },
        showShapingChoice: { hudController.showShapingChoice($0) },
        showMessage: { hudController.showMessage($0, on: $1) },
        showModelDownload: { hudController.showModelDownload($0) },
        showAudioLevel: { hudController.showAudioLevel($0) },
        hideHUD: { hudController.hide() },
        playPasteSound: { hudController.playPasteSound() },
        // The controller toggles its own tap; nothing else has to.
        setShapingCycleCaptureEnabled: { _ in },
        recordSession: {
          await usageTracker.recordSession(wordCount: $0, speakingDuration: $1)
        },
        recordHistory: { text, translation, source, folder in
          // A history write must never cost the session its insertion; a
          // full disk or revoked folder loses the entry, not the words.
          try? await historyStore.record(
            text,
            translation: translation,
            from: source,
            in: folder
          )
        },
        shapeText: { text, prompt in
          await PromptShapingService(client: .live).shape(text, with: prompt)
        }
      )
    }
  }
}
