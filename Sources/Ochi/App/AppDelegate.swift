import AppKit
import CaptureStudio
import OchiWire
import Observation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let preferences = Preferences.shared

    private var model: AppModel!
    private var store: ClipStore?
    private var service: ClipboardService?
    private var drains: [String: RefinementDrain] = [:]
    private var blobs: BlobStore?
    private var controller: NotchWindowController?
    private var settings: SettingsWindowController?
    private var statusItem: NSStatusItem?
    private var shortcutStatusItem: NSMenuItem?
    private var shortcutStatusSeparator: NSMenuItem?
    private var pauseMenuItem: NSMenuItem?
    private var inputOverlayMenuItems: [InputOverlayMode: NSMenuItem] = [:]
    private var nclip: NClipServer?
    private var studio: CaptureStudio?
    private var inputOverlay: InputOverlayController?
    private var captureHotkeys: [UInt32: GlobalHotkey] = [:]
    private var captureStatus = (recording: false, detail: "")
    private var pendingShrinks: [URL]? = []
    private var sigtermSource: DispatchSourceSignal?
    private var speechWakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installTerminateHandler()

        // Installed before any view exists, so an early dump signal cannot race the handler install.
        PerfProbe.shared.installSignalHandler()

        PerfProbe.shared.begin("launch.toFirstShelf")
        PerfProbe.shared.begin("launch.didFinishLaunching")

        studio = makeStudio()
        inputOverlay = InputOverlayController()
        installStatusItem()

        model = makeModel()
        installTranscription()

        let controller = NotchWindowController(model: model, preferences: preferences)
        controller.recordingControlsFrames = { [weak studio] in studio?.recordingControlsFrames ?? [:] }
        // A drawing overlay is closed before a recording is asked about: its panel takes the key the tap lets through.
        controller.passesEscape = { [weak studio] in
            guard let studio else { return false }
            return studio.holdsEscape || studio.isDrawing
        }
        controller.onDrawGesture = { [weak studio] in
            guard let studio, studio.drawGestureEnabled else { return }
            studio.toggleDraw()
        }
        controller.onVideoRecordGesture = { [weak studio] in
            guard let studio, studio.videoRecordGestureEnabled else { return }
            studio.toggleVideoRecord()
        }
        controller.onHotkeysWake = { [weak studio] forceReregister in
            studio?.recoverHotkeys(forceReregister: forceReregister)
        }
        controller.start()
        self.controller = controller

        let settings = SettingsWindowController(
            preferences: preferences,
            rebindChord: { [weak controller] chord, binding in
                controller?.rebind(chord, binding) ?? false
            },
            storageUsage: { await StorageUsage.current() },
            wipeStorage: { [weak model] in await model?.wipeAllData() },
            vaultCount: { [weak model] in await model?.vaultItemCount() ?? nil },
            eraseVault: { [weak model] in await model?.eraseVault() },
            meaning: model.meaning,
            studio: studio
        )
        model.openSettings = { [weak settings] in settings?.showSettings() }
        model.editVideoClip = { [weak studio] url in studio?.editVideo(url) }
        model.fitVideoClip = { [weak studio] url in studio?.fit(url) }
        model.saveFileAs = { [weak studio] url in studio?.saveAs(url) }
        model.shareURL = { [weak studio] url, view in studio?.share(url, from: view) }
        model.pinImageURL = { [weak studio] url in studio?.pin(url) }
        self.settings = settings

        LoginItem.reconcile(into: preferences)
        applyPreferences()
        observePreferences()

        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        studio?.start()
        if let pending = pendingShrinks, !pending.isEmpty { studio?.shrink(urls: pending) }
        pendingShrinks = nil

        settings.showWelcomeIfNeeded()
        if DebugOptions.openSettings { settings.showSettings() }
        PerfProbe.shared.end("launch.didFinishLaunching")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        studio?.canQuit() == false ? .terminateCancel : .terminateNow
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        shrink(urls)
    }

    private func shrink(_ urls: [URL]) {
        if pendingShrinks != nil {
            pendingShrinks?.append(contentsOf: urls)
        } else {
            studio?.shrink(urls: urls)
        }
    }

    @objc(shrinkFiles:userData:error:)
    func shrinkFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        guard !urls.isEmpty else {
            error.pointee = "No files selected"
            return
        }
        guard studio != nil || pendingShrinks != nil else {
            error.pointee = "Screen capture is unavailable"
            return
        }
        shrink(urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let speechWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(speechWakeObserver)
            self.speechWakeObserver = nil
        }
        sigtermSource?.cancel()
        sigtermSource = nil
        preferences.flushPending()
        inputOverlay?.stop()
        studio?.shutdown()
        controller?.stop()
        model?.endExternalEdit()
        if let service { Task { await service.stop() } }
        // Removed synchronously: the process exits before a Task hop to the server actor would run.
        if let nclip {
            Task { await nclip.stop() }
            if preferences.cliEnabled { Darwin.unlink(WirePaths.socketURL().path) }
        }
        SpeechWorkerClient.shared.terminateSynchronously()
    }

    private func installTerminateHandler() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            NSApp.terminate(nil)
        }
        source.resume()
        sigtermSource = source
    }

    private func installTranscription() {
        let prefs = preferences
        let session = TranscribeSession {
            if ProcessInfo.processInfo.environment["OCHI_SPEECH_ENGINE"]?.lowercased() == "apple",
               #available(macOS 26.0, *)
            {
                return AppleSpeechTranscriptionProvider()
            }
            switch prefs.speechModel {
            case .englishUnified:
                return UnifiedParakeetProvider()
            case .multilingualV3:
                return ParakeetTranscriptionProvider()
            }
        }
        session.inputDeviceUID = preferences.transcribeInputDeviceUID
        session.onTranscript = { [weak model] text, target in
            model?.insertTranscript(text, into: target)
        }
        session.onCopy = { [weak model] text in model?.copyTranscript(text) }
        model.transcribe = session
        scheduleSpeechPrewarm(after: .seconds(2))
        speechWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleSpeechPrewarm(after: .seconds(2)) }
        }
    }

    private func scheduleSpeechPrewarm(after delay: Duration) {
        guard preferences.hasUsedDictation else { return }
        guard ProcessInfo.processInfo.environment["OCHI_SPEECH_ENGINE"]?.lowercased() != "apple" else { return }
        let choice = preferences.speechModel
        Task(priority: .utility) {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            if SpeechWorkerClient.shared.isWorkerAvailable {
                let workerModel: SpeechWorkerModel = (choice == .englishUnified)
                    ? .englishUnified
                    : .multilingualV3
                await SpeechWorkerClient.shared.prewarm(model: workerModel)
                return
            }
            switch choice {
            case .englishUnified:
                await UnifiedSpeechEngine.shared.prewarm()
            case .multilingualV3:
                await SpeechModels.shared.prewarm()
            }
        }
    }

    // MARK: Preferences

    private func applyPreferences() {
        applyCapturePreferences()
        applyRefinerPreferences()
        applyTranscriptionPreferences()
        applyRetentionPreferences()
        applyCLIPreference()
        applyMeaningSearchPreference()
        applyInputOverlayPreferences()
    }

    private func applyCapturePreferences() {
        let paused = preferences.isCapturePaused
        let ignored = Preferences.captureExclusions(preferences.ignoredApps)
        let code = preferences.code
        pauseMenuItem?.state = paused ? .on : .off
        updateStatusIcon(paused: paused)
        guard let service else { return }
        Task {
            await service.setPaused(paused)
            await service.setIgnoredBundleIDs(ignored)
            await service.setCodeSettings(code)
        }
    }

    private func applyTranscriptionPreferences() {
        model.transcribe?.inputDeviceUID = preferences.transcribeInputDeviceUID
    }

    private func applyRefinerPreferences() {
        guard !drains.isEmpty else { return }
        let refiners = ClipTypes.refiners(blobs: blobs, code: preferences.code)
        let enabled = Dictionary(
            uniqueKeysWithValues: refiners.map { ($0.key, preferences.isEnabled($0.enabledPreference)) }
        )
        let updates = refiners.indices.compactMap { index -> (RefinementDrain, RefinerUpdate)? in
            let refiner = refiners[index]
            guard let drain = drains[refiner.key] else { return nil }
            return (drain, RefinerUpdate(
                refiner: refiner,
                isEnabled: enabled[refiner.key] ?? false,
                blockedBy: ClipTypes.blockers(before: index, in: refiners) { enabled[$0] ?? false }
            ))
        }
        Task {
            for (drain, update) in updates {
                await drain.update(
                    refiner: update.refiner,
                    isEnabled: update.isEnabled,
                    blockedBy: update.blockedBy
                )
            }
        }
    }

    private struct RefinerUpdate: Sendable {
        let refiner: any ClipRefiner
        let isEnabled: Bool
        let blockedBy: [String]
    }

    private func applyRetentionPreferences() {
        guard let store else { return }
        let imageBudget = Retention.bytes(gigabytes: preferences.imageStorageGB)
        let vaultExpiry = preferences.vaultExpiryHours
        Task {
            do {
                if try await !store.setImageBudget(imageBudget).isEmpty {
                    await self.model?.refresh()
                    self.model?.collectBlobGarbage()
                }
            } catch {
                NSLog("AppDelegate: could not apply the image budget — \(error)")
            }
            do {
                let swept = try await store.setVaultExpiryHours(vaultExpiry)
                if !swept.isEmpty { await self.model?.refresh() }
            } catch {
                NSLog("AppDelegate: could not apply the vault expiry — \(error)")
            }
        }
    }

    private func applyCLIPreference() {
        guard let nclip else { return }
        let enabled = preferences.cliEnabled
        Task {
            if enabled { _ = await nclip.start() } else { await nclip.stop() }
        }
    }

    private func applyMeaningSearchPreference() {
        model.meaning?.setEnabled(preferences.meaningSearchEnabled)
    }

    private func applyInputOverlayPreferences() {
        let settings = preferences.inputOverlay
        inputOverlay?.update(settings: settings)
        for (mode, item) in inputOverlayMenuItems {
            item.state = mode == settings.mode ? .on : .off
        }
    }

    private func observePreferences() {
        observe({ [preferences] in
            _ = preferences.isCapturePaused
            _ = preferences.ignoredApps
            _ = preferences.code
        }, apply: { $0.applyCapturePreferences() })
        observe({ [preferences] in
            _ = preferences.linkPreviewsEnabled
            _ = preferences.mapPreviewsEnabled
            _ = preferences.imageTextEnabled
            _ = preferences.code
        }, apply: { $0.applyRefinerPreferences() })
        observe({ [preferences] in
            _ = preferences.transcribeInputDeviceUID
        }, apply: { $0.applyTranscriptionPreferences() })
        observe({ [preferences] in
            _ = preferences.imageStorageGB
            _ = preferences.vaultExpiryHours
        }, apply: { $0.applyRetentionPreferences() })
        observe({ [preferences] in
            _ = preferences.cliEnabled
        }, apply: { $0.applyCLIPreference() })
        observe({ [preferences] in
            _ = preferences.meaningSearchEnabled
        }, apply: { $0.applyMeaningSearchPreference() })
        observe({ [preferences] in
            _ = preferences.inputOverlay
        }, apply: { $0.applyInputOverlayPreferences() })
    }

    private func observe(
        _ reads: @escaping @MainActor () -> Void,
        apply: @escaping @MainActor (AppDelegate) -> Void
    ) {
        withObservationTracking {
            reads()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                apply(self)
                self.observe(reads, apply: apply)
            }
        }
    }

    // MARK: Model

    private func makeModel() -> AppModel {
        guard let store = (try? ClipStore.live()) ?? (try? ClipStore.inMemory()) else {
            NSLog("AppDelegate: no usable store — running without history")
            return AppModel(
                initialFilter: DebugOptions.initialFilter,
                startExpanded: DebugOptions.startExpanded
            )
        }
        self.store = store

        let blobs = try? BlobStore(root: try ClipStore.supportDirectory())
        if blobs == nil { NSLog("AppDelegate: no blob store — image clips disabled") }
        self.blobs = blobs

        let annotationStore = try? AnnotationStore(root: try ClipStore.supportDirectory())
        if annotationStore == nil {
            NSLog("AppDelegate: no annotation store — image annotation cannot be saved")
        }

        let model = AppModel(
            store: store,
            blobs: blobs,
            annotationStore: annotationStore,
            initialFilter: DebugOptions.initialFilter,
            startExpanded: DebugOptions.startExpanded
        )
        model.compressions.blobs = blobs
        model.annotations.blobs = blobs
        model.annotations.annotations = annotationStore
        model.annotations.thumbnails = model.thumbnails
        model.thumbnails?.annotatedSource = { [weak annotations = model.annotations] name in
            await annotations?.flattened(blobFilename: name)
        }
        let paste = PasteService(
            store: store,
            blobs: blobs,
            markOwnWriteSync: { [weak self] changeCount in
                self?.service?.markOwnWriteSync(changeCount: changeCount)
            },
            markOwnWrite: { [weak self] changeCount in
                await self?.service?.markOwnWrite(changeCount: changeCount)
            }
        )
        model.attach(paste: paste)

        model.meaning = (try? ClipStore.supportDirectory()).map(MeaningSearch.init(root:))

        let refiners = ClipTypes.refiners(blobs: blobs, code: preferences.code)
        let drains = refiners.map { refiner in
            RefinementDrain(refiner: refiner, store: store) { [weak model] in
                await model?.refresh()
            }
        }
        self.drains = Dictionary(uniqueKeysWithValues: zip(refiners.map(\.key), drains))
        model.kickRefiners = { for drain in drains { await drain.kick() } }

        let nclip = NClipServer { [weak model] request in
            await Self.answer(request, model: model)
        }
        self.nclip = nclip

        let service = ClipboardService(store: store, blobs: blobs) { [weak model] in
            await model?.refresh()
            for drain in drains { await drain.kick() }
            guard await nclip.watcherCount > 0 else { return }
            let newest = await MainActor.run { () -> WireClip? in
                guard let clip = model?.newestClip else {
                    return nil
                }
                return NClipCommands.wireClip(clip, index: 1)
            }
            if let newest { await nclip.broadcast(newest) }
        }
        self.service = service
        Task {
            if DebugOptions.seedFixture {
                do {
                    try await FixtureStore.seed(
                        into: store,
                        blobs: blobs,
                        root: try ClipStore.supportDirectory(),
                        copies: DebugOptions.fixtureCopies
                    )
                } catch {
                    NSLog("AppDelegate: could not seed fixture store — \(error)")
                }
            }

            // begin/end pairs, not `PerfProbe.measure`: `measure` takes a synchronous closure and cannot time an await.
            PerfProbe.shared.begin("launch.sweepExpiredSecrets")
            do {
                let swept = try await store.sweepExpiredSecrets()
                if !swept.isEmpty { NSLog("AppDelegate: dropped \(swept.count) expired secret(s)") }
            } catch {
                NSLog("AppDelegate: could not sweep expired secrets — \(error)")
            }
            PerfProbe.shared.end("launch.sweepExpiredSecrets")

            PerfProbe.shared.begin("launch.firstLoad")
            await model.refresh()
            PerfProbe.shared.end("launch.firstLoad")
            // After the first load, so pruning done during that load is accounted for.
            model.collectBlobGarbage()
            for drain in drains { await drain.kick() }
            await service.start()
        }
        return model
    }

    private static func answer(_ request: WireRequest, model: AppModel?) async -> WireResponse {
        await PerfProbe.shared.measureAsync("ipc.request") {
            guard let model else {
                return .error(WireError(code: .refused, message: "the shelf is not available"))
            }
            var hits: [SearchIndex.Hit] = []
            if case .search(let query, _, _) = request { hits = await model.meaning?.hits(for: query) ?? [] }
            let allowMutations = Preferences.shared.cliWriteEnabled
            return await NClipCommands.answerAsync(
                request,
                model: model,
                hits: hits,
                allowMutations: allowMutations
            )
        }
    }

    private func drain(for key: String) -> RefinementDrain? {
        drains[key]
    }

    // MARK: Capture studio

    private func makeStudio() -> CaptureStudio? {
        guard let support = try? ClipStore.supportDirectory() else {
            NSLog("AppDelegate: no support directory — screen capture disabled")
            return nil
        }
        return CaptureStudio(
            storage: support.appending(path: StorageUsage.captureFolder, directoryHint: .isDirectory),
            hotkeys: CaptureStudio.Hotkeys(
                register: { [weak self] id, keyCode, modifiers, action in
                    guard let self else { return false }
                    let hotkey = self.captureHotkeys[id] ?? GlobalHotkey(id: id)
                    self.captureHotkeys[id] = hotkey
                    return hotkey.register(keyCode: keyCode, modifiers: modifiers, exclusive: true, action: action)
                },
                release: { [weak self] id in self?.captureHotkeys[id]?.unregister() },
                conflict: { [weak self] keyCode, modifiers in
                    self?.chordConflict(keyCode: keyCode, modifiers: modifiers)
                }
            ),
            openSettings: { [weak self] in self?.settings?.showSettings(tab: .general) },
            anchor: { [weak self] in self?.statusItem?.button },
            onRecordingFinishing: { [weak self] id, thumb in
                self?.model?.beginPendingRecording(id: id, thumbnailPNG: thumb)
            },
            onRecordingFailed: { [weak self] id in
                self?.model?.cancelPendingRecording(id: id)
            },
            onCapture: { [weak self] url, pendingID, thumb in
                Task { await self?.model?.addCapture(url, pendingID: pendingID, thumbnailPNG: thumb) }
            },
            onStatus: { [weak self] recording, detail in
                guard let self else { return }
                self.captureStatus = (recording, detail)
                self.inputOverlay?.setRecording(self.studio?.isRecordingLive == true)
                self.controller?.recordingControlsChanged()
                self.updateStatusIcon(paused: self.preferences.isCapturePaused)
            }
        )
    }

    private func chordConflict(keyCode: UInt32, modifiers: UInt32) -> String? {
        if let chord = Chord.allCases.first(where: {
            let binding = preferences[keyPath: $0.keyPath]
            return binding.keyCode == keyCode && binding.modifiers == modifiers
        }) {
            return "already \(chord.claim)"
        }
        let binding = HotkeyBinding(keyCode: keyCode, modifiers: modifiers, label: nil)
        return SystemHotkeys.name(matching: binding).map { "is already used by \($0)" }
    }

    // MARK: Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        let menu = NSMenu()
        menu.delegate = self

        let shortcutStatus = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        shortcutStatus.isEnabled = false
        shortcutStatus.isHidden = true
        menu.addItem(shortcutStatus)
        shortcutStatusItem = shortcutStatus

        let statusSeparator = NSMenuItem.separator()
        statusSeparator.isHidden = true
        menu.addItem(statusSeparator)
        shortcutStatusSeparator = statusSeparator

        menu.addItem(
            withTitle: "Toggle Panel",
            action: #selector(togglePanel),
            keyEquivalent: ""
        ).target = self

        let pause = menu.addItem(
            withTitle: "Pause Capturing",
            action: #selector(togglePause),
            keyEquivalent: ""
        )
        pause.target = self
        pauseMenuItem = pause

        if let studio {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Screen Capture", action: nil, keyEquivalent: "").submenu = studio.makeMenu()
        }

        let overlayMenu = NSMenu(title: "Input Overlay")
        inputOverlayMenuItems.removeAll()
        for mode in InputOverlayMode.allCases {
            let item = overlayMenu.addItem(
                withTitle: mode.menuLabel,
                action: #selector(selectInputOverlayMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == preferences.inputOverlay.mode ? .on : .off
            inputOverlayMenuItems[mode] = item
        }
        menu.addItem(withTitle: "Input Overlay", action: nil, keyEquivalent: "").submenu = overlayMenu

        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quick Tour…",
            action: #selector(openWelcome),
            keyEquivalent: ""
        ).target = self
        menu.addItem(
            withTitle: "Settings…",
            action: #selector(openSettings),
            keyEquivalent: ","
        ).target = self
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit Ochi",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        item.menu = menu
        statusItem = item
        pauseMenuItem?.state = preferences.isCapturePaused ? .on : .off
        updateStatusIcon(paused: preferences.isCapturePaused)
    }

    private func updateStatusIcon(paused: Bool) {
        let state = StatusBarIcon.state(recording: captureStatus.recording, paused: paused)
        statusItem?.button?.image = StatusBarIcon.image(for: state)
        statusItem?.button?.appearsDisabled = state == .paused
        statusItem?.button?.title = captureStatus.detail.isEmpty ? "" : " " + captureStatus.detail
        statusItem?.length = captureStatus.detail.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let warning: String?
        if Permissions.isSecureInputEnabled {
            warning = "Shortcuts paused — Secure Input active in another app"
        } else if !Permissions.isTrustedForPasting {
            warning = "Double-tap gestures paused — grant Accessibility in Settings"
        } else {
            warning = nil
        }
        shortcutStatusItem?.title = warning ?? ""
        shortcutStatusItem?.isHidden = warning == nil
        shortcutStatusSeparator?.isHidden = warning == nil
    }

    @objc private func togglePanel() {
        controller?.toggle()
    }

    @objc private func togglePause() {
        preferences.isCapturePaused.toggle()
    }

    @objc private func selectInputOverlayMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = InputOverlayMode(rawValue: raw) else { return }
        preferences.inputOverlay.mode = mode
    }

    @objc private func openWelcome() {
        settings?.showWelcome()
    }

    @objc private func openSettings() {
        settings?.showSettings()
    }
}
