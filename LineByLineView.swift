import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ScreenSaver
import os

@objc(LineByLineScreenSaverView)
public final class LineByLineScreenSaverView: ScreenSaverView {
    private var frameURLs: [URL] = []
    private var cachedLineCount = 0
    private var variantKinds: [Int] = []
    private var layoutVariantTurns = false
    private var continuousLineTurns = false
    private var poemRanges: [Range<Int>] = []
    private var poemForFrame: [Int] = []
    private var poemCatalog: [PoemIdentity] = []
    private var eligiblePoems: [Int] = []
    private var shuffleEnabled = false
    private var history = RecentPoems()
    private let historyKey = "RecentPoemIDs"
    private var contextualShuffle: Bool {
        options.shuffle && options.contextualRotation && !poemCatalog.isEmpty
    }
    private var cachedHolds: [TimeInterval] = []
    private var baseline: TimeInterval = 0
    // The reading budget predates the shorter live glide and is shared with figure.js.
    private var baselineTurn: TimeInterval { transitionSeconds > 0 ? min(3.2, baseline * 0.45) : 0 }
    private var slot: Int = 0
    private var holdSeconds: TimeInterval = 0
    private var revealSeconds: TimeInterval = 0
    private var preparedTurn = false
    private var poemScene: PoemScene?
    private var sceneFrame: SceneFrame?
    private var transitionSeconds: TimeInterval = 0
    private var transitionFrames = 0
    private var poemTransition: PoemTransitionAssets?
    private var order: [Int] = []
    private var nextOrder: [Int] = []
    private var choices: [Bool] = []
    private var currentImage: NSImage?
    private var currentURL: URL?
    private var startedAt: TimeInterval?
    private var opening: Opening?
    private var hasStarted = false
    private var manifestURL: URL?
    private var manifestStamp: ManifestStamp?
    private var nextReloadCheck: TimeInterval = 0
    private let preferences = ScreenSaverDefaults(
        forModuleWithName: Bundle(for: LineByLineScreenSaverView.self).bundleIdentifier ?? "com.linebyline.poetry.saver"
    )
    private var options = ScreenSaverOptions(nil)
    private var settingsSheet: SettingsSheet?
    private lazy var colorContext = CIContext(options: [.cacheIntermediates: false])
    private let logger = Logger(subsystem: "com.linebyline.poetry.saver", category: "playback")

    public override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        let bundle = Bundle(for: LineByLineScreenSaverView.self)
        let manifest = bundle.bundleURL.appendingPathComponent("Contents/Resources/frames.json")
        options = ScreenSaverOptions(preferences)
        history = RecentPoems(preferences?.stringArray(forKey: historyKey) ?? [])
        manifestStamp = ManifestStamp(manifest)
        guard let data = try? Data(contentsOf: manifest), configure(data, manifest: manifest) else { return nil }
        manifestURL = manifest
        updateEligiblePoems()
        beginPlayback()
        guard currentImage != nil || sceneFrame != nil else { return nil }
        animationTimeInterval = 1.0 / 60.0
    }

    private func configure(_ data: Data, manifest: URL) -> Bool {
        guard let playback = try? JSONDecoder().decode(PlaybackSettings.self, from: data),
              playback.count > 0, playback.seconds.isFinite, playback.seconds > 0,
              (playback.assetFormatVersion ?? 1) == 1 else { return false }
        let resources = manifest.deletingLastPathComponent()
        let directory = resources.appendingPathComponent("Frames")
        let cached = playback.cachedLineCount ?? playback.count
        guard (0...playback.count).contains(cached) else { return false }
        let urls = (0..<cached).map { directory.appendingPathComponent(String(format: "frame-%02d.png", $0)) }
        guard urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return false }
        var duration = 0.0
        var samples = 0
        if playback.count > 1, let seconds = playback.transitionSeconds,
           let frames = playback.transitionFrames, seconds > 0, seconds < playback.seconds, frames > 0 {
            duration = seconds
            samples = frames
        }
        let dwells = playback.dwellSeconds ?? []
        let adaptive = dwells.count == playback.count && dwells.allSatisfy { $0.isFinite && $0 > 0 }
        let holds = adaptive ? Array(dwells.prefix(cached))
            : Array(repeating: playback.seconds - duration, count: cached)

        var ranges: [Range<Int>] = []
        var offset = 0
        for length in playback.poemLengths ?? [playback.count] {
            guard length > 0, length <= playback.count - offset else { return false }
            ranges.append(offset..<(offset + length))
            offset += length
        }
        guard offset == playback.count else { return false }
        let catalog = playback.poems ?? []
        if playback.poems != nil {
            guard catalog.count == ranges.count, Set(catalog.map(\.id)).count == catalog.count else { return false }
        }
        let kinds = playback.definitionVariants ?? Array(repeating: 0, count: playback.count)
        guard kinds.count == playback.count && kinds.allSatisfy({ (0...2).contains($0) }) else { return false }
        for (index, kind) in kinds.prefix(cached).enumerated() where kind > 0 {
            let alt = directory.appendingPathComponent(String(format: "frame-%02d-alt.png", index))
            guard FileManager.default.fileExists(atPath: alt.path) else { return false }
        }

        let sceneFile = resources.appendingPathComponent("Poems.json")
        let offsets = playback.sceneOffsets
        let indexed = offsets.map { _ in resources.appendingPathComponent("Live Poems.jsonl") }
        let additions = offsets == nil && cached > 0 && cached < playback.count
            ? resources.appendingPathComponent("Additional Poems.json") : nil
        let scene = PoemScene(file: sceneFile, additions: additions, indexed: indexed,
                              offsets: offsets ?? [], lengths: ranges.map(\.count))
        guard (!playback.liveAnnotations && cached == playback.count) || scene?.count == playback.count else { return false }
        poemScene = scene?.count == playback.count ? scene : nil
        baseline = playback.seconds
        cachedHolds = holds

        cachedLineCount = cached
        frameURLs = urls
        transitionSeconds = duration
        transitionFrames = samples
        poemTransition = playback.poemTransition.flatMap { $0.isValid ? $0 : nil }
        shuffleEnabled = playback.poemLengths != nil
        poemRanges = ranges
        if catalog != poemCatalog && settingsSheet?.panel.isVisible != true { settingsSheet = nil }
        poemCatalog = catalog
        poemForFrame = ranges.enumerated().flatMap { index, range in
            Array(repeating: index, count: range.count)
        }
        variantKinds = kinds
        layoutVariantTurns = playback.layoutVariantTurns ?? false
        continuousLineTurns = playback.continuousLineTurns ?? false
        return true
    }

    private func updateEligiblePoems() {
        let selected = poemCatalog.indices.filter { options.includes(poemCatalog[$0]) }
        if !selected.isEmpty {
            eligiblePoems = selected
            return
        }
        let defaults = poemCatalog.indices.filter { poemCatalog[$0].defaultRotation != false }
        eligiblePoems = defaults.isEmpty ? Array(poemRanges.indices) : defaults
    }

    // Return true when new assets or a rotation change have already chosen a first line.
    @discardableResult
    private func reloadIfChanged(at now: TimeInterval) -> Bool {
        guard now >= nextReloadCheck, let manifestURL else { return false }
        nextReloadCheck = now + 1
        let stamp = ManifestStamp(manifestURL)
        var assetsChanged = false
        if let stamp, stamp != manifestStamp, let data = try? Data(contentsOf: manifestURL),
           configure(data, manifest: manifestURL) {
            manifestStamp = stamp
            assetsChanged = true
            logger.notice("Reloaded Line by Line assets with \(self.variantKinds.count, privacy: .public) lines.")
        }
        let old = options
        options = ScreenSaverOptions(preferences)
        guard assetsChanged || old != options else { return false }
        currentURL = nil
        needsDisplay = true
        if assetsChanged || old.shuffle != options.shuffle || old.contextualRotation != options.contextualRotation ||
            old.authors != options.authors || old.poems != options.poems {
            updateEligiblePoems()
            beginPlayback()
            if startedAt != nil {
                if opening != nil { opening = makeOpening(at: now) }
                rememberCurrentPoem()
                startedAt = now
            }
            return true
        }

        // Keep the reader on the same line and in the same phase when changing its presentation.
        if old.pace != options.pace || old.annotations != options.annotations {
            let oldHold = holdSeconds
            let oldReveal = revealSeconds
            updateHold()
            if let start = startedAt, opening == nil {
                let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                let before = reduced ? 0 : oldReveal
                let after = reduced ? 0 : revealSeconds
                let elapsed = max(0, now - start)
                let adjusted: Double
                if elapsed < before { adjusted = after * elapsed / before }
                else if elapsed < before + oldHold { adjusted = after + holdSeconds * (elapsed - before) / oldHold }
                else { adjusted = after + holdSeconds + (elapsed - before - oldHold) }
                startedAt = now - adjusted
            }
        }
        return false
    }

    public required init?(coder: NSCoder) {
        nil
    }

    public override var hasConfigureSheet: Bool { true }

    public override var configureSheet: NSWindow? {
        if let sheet = settingsSheet {
            if !sheet.panel.isVisible { sheet.reloadSettings() }
            return sheet.panel
        }
        let sheet = SettingsSheet(catalog: poemCatalog, defaults: preferences, allowsAnnotations: poemScene != nil)
        settingsSheet = sheet
        return sheet.panel
    }

    public override var isOpaque: Bool { true }

    public override class func performGammaFade() -> Bool { true }

    private var animatesOpening: Bool {
        !isPreview && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func shuffledOrder(avoiding previousPoem: Int? = nil) -> [Int] {
        var poems = options.shuffle ? eligiblePoems.shuffled() : eligiblePoems
        if options.shuffle && poems.count > 1 && poems.first == previousPoem {
            poems.swapAt(0, Int.random(in: 1..<poems.count))
        }
        return poems.flatMap { Array(poemRanges[$0]) }
    }

    private func setOrder(_ frames: [Int]) {
        order = frames
        slot = 0
        nextOrder = contextualShuffle ? [] : shuffledOrder(avoiding: order.last.map { poemForFrame[$0] })
        updateHold()
    }

    private func contextualOrder(avoiding previous: Int? = nil) -> [Int] {
        let candidates = eligiblePoems.count > 1 ? eligiblePoems.filter { $0 != previous } : eligiblePoems
        let weights = PoemRotation.weights(catalog: poemCatalog, eligible: candidates, history: history,
                                          signals: RotationCalendar.signals(at: Date()))
        guard let index = PoemRotation.draw(eligible: candidates, weights: weights,
                                          fraction: Double.random(in: 0..<1)) else { return shuffledOrder() }
        return Array(poemRanges[index])
    }

    private func rememberCurrentPoem() {
        guard contextualShuffle, let frame = order.first else { return }
        history.record(poemCatalog[poemForFrame[frame]].id)
        if !isPreview {
            preferences?.set(history.ids, forKey: historyKey)
            preferences?.synchronize()
        }
    }

    private func updateHold() {
        preparedTurn = false
        let index = order[slot]
        let seconds: TimeInterval
        if (index >= cachedLineCount || choices[index] || !options.annotations.isDefault), let poemScene {
            seconds = poemScene.hold(at: index, alternate: choices[index], visibility: options.annotations,
                                     baseline: baseline, turn: baselineTurn)
        } else {
            seconds = cachedHolds[index]
        }
        holdSeconds = seconds * options.pace.holdScale
        revealSeconds = poemScene?.revealDuration(at: index, alternate: choices[index], visibility: options.annotations) ?? 0
    }

    private func advance() {
        let departing = order[slot]
        if variantKinds[departing] > 0 { choices[departing].toggle() }
        if slot + 1 < order.count {
            slot += 1
            updateHold()
        } else {
            setOrder(nextOrder)
            rememberCurrentPoem()
        }
    }

    private func beginPlayback() {
        choices = variantKinds.map { $0 > 0 && Bool.random() }
        setOrder(contextualShuffle ? contextualOrder() : shuffledOrder())
        if let first = order.first {
            if poemScene != nil {
                showScene(index: first, alternate: choices[first])
            } else if !show(stillURL(first, alternate: choices[first])) {
                show(frameURLs[first])
            }
        }
    }

    public override func startAnimation() {
        super.startAnimation()
        let now = ProcessInfo.processInfo.systemUptime
        nextReloadCheck = 0
        let storedHistory = RecentPoems(preferences?.stringArray(forKey: historyKey) ?? [])
        let historyChanged = !isPreview && storedHistory.ids != history.ids
        if !isPreview { history = storedHistory }
        let restarted = reloadIfChanged(at: now)
        if !restarted && (hasStarted || (contextualShuffle && historyChanged)) { beginPlayback() }
        rememberCurrentPoem()
        hasStarted = true
        opening = makeOpening(at: now)
        startedAt = now
        animateOneFrame()
        needsDisplay = true
    }

    public override func stopAnimation() {
        startedAt = nil
        opening = nil
        super.stopAnimation()
    }

    private func stillURL(_ index: Int, alternate: Bool) -> URL {
        let primary = frameURLs[index]
        guard alternate else { return primary }
        return primary.deletingLastPathComponent().appendingPathComponent(String(format: "frame-%02d-alt.png", index))
    }

    private func crossesPoem(from index: Int, to next: Int) -> Bool {
        index != next && shuffleEnabled && (poemForFrame[index] != poemForFrame[next] || next != index + 1)
    }

    private func turnDuration(from index: Int, to next: Int) -> TimeInterval {
        guard index != next else { return 0 }
        guard crossesPoem(from: index, to: next) else {
            return poemScene == nil ? transitionSeconds : baselineTurn * (1.8 / 3.2)
        }
        if poemScene != nil { return PoemScene.handoffDuration }
        return poemTransition?.seconds ?? transitionSeconds
    }

    private func showPoemTransition(_ assets: PoemTransitionAssets, progress: Double,
                                    from index: Int, to next: Int, alternate: Bool, nextAlternate: Bool) -> Bool {
        let entering = progress >= assets.arrivalStart
        let count = entering ? assets.entryFrames : assets.exitFrames
        let fraction = entering ? (progress - assets.arrivalStart) / (1 - assets.arrivalStart)
            : min(1, progress / assets.departureEnd)
        let sample = min(count - 1, Int(fraction * Double(count)))
        return show(poemFrame(entering ? "entry" : "exit", index: entering ? next : index,
                              sample: sample, alternate: entering ? nextAlternate : alternate))
    }

    private func poemFrame(_ role: String, index: Int, sample: Int, alternate: Bool) -> URL {
        let suffix = alternate ? "-alt" : ""
        let name = String(format: "poem-%@-%02d-%02d", role, index, sample)
        return frameURLs[index].deletingLastPathComponent().appendingPathComponent(name + suffix + ".png")
    }

    private func makeOpening(at now: TimeInterval) -> Opening? {
        guard animatesOpening, let first = order.first else { return nil }
        var frames: [URL] = []
        if poemScene == nil, let poemTransition {
            let urls = (0..<poemTransition.entryFrames).map {
                poemFrame("entry", index: first, sample: $0, alternate: choices[first])
            }
            if urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) { frames = urls }
        }
        let duration = poemScene == nil
            ? poemTransition.map { $0.seconds * (1 - $0.arrivalStart) } ?? 3.92
            : PoemScene.handoffDuration / 2
        return Opening(start: now, duration: duration, frames: frames)
    }

    private func advanceOpening(at now: TimeInterval) -> Bool {
        guard var intro = opening else { return false }
        let elapsed = max(0, now - intro.start)
        if elapsed >= intro.duration || !animatesOpening {
            opening = nil
            // Begin the full first-line hold once the entrance has settled.
            startedAt = now
            needsDisplay = true
            return false
        }
        intro.progress = elapsed / intro.duration
        if !intro.frames.isEmpty {
            let sample = min(intro.frames.count - 1, Int(intro.progress * Double(intro.frames.count)))
            if !show(intro.frames[sample]), let first = order.first {
                intro.frames = []
                if !show(stillURL(first, alternate: choices[first])) { show(frameURLs[first]) }
            }
        }
        opening = intro
        needsDisplay = true
        return true
    }

    private func scheduleFrames(moving: Bool) {
        let interval = moving ? 1.0 / 60.0 : 0.25
        if animationTimeInterval != interval { animationTimeInterval = interval }
    }

    public override func animateOneFrame() {
        guard startedAt != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        reloadIfChanged(at: now)
        if advanceOpening(at: now) {
            scheduleFrames(moving: true)
            return
        }
        guard let startedAt else { return }
        var elapsed = max(0, now - startedAt)
        var index = order[slot]
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var reveal = reduceMotion ? 0 : revealSeconds
        if slot + 1 == order.count, nextOrder.isEmpty, elapsed >= reveal {
            nextOrder = contextualOrder(avoiding: poemForFrame[index])
        }
        func followingIndex() -> Int {
            slot + 1 < order.count ? order[slot + 1] : nextOrder.first ?? order[slot]
        }
        var next = followingIndex()
        var turn = reduceMotion ? 0 : turnDuration(from: index, to: next)
        if elapsed >= reveal + holdSeconds + turn {
            let late = elapsed - reveal - holdSeconds - turn
            let previous = index
            advance()
            index = order[slot]
            if index == previous { revealSeconds = 0 }
            next = followingIndex()
            turn = reduceMotion ? 0 : turnDuration(from: index, to: next)
            reveal = reduceMotion ? 0 : revealSeconds
            // Resume with a full hold after a suspended screen saver.
            elapsed = min(late, min(0.05, holdSeconds / 2))
            self.startedAt = now - elapsed
        }
        let currentChoice = choices[index]
        let nextChoice = choices[next]
        let timeInTurn = elapsed - reveal - holdSeconds
        let inTurn = turn > 0 && timeInTurn >= 0
        // Return to motion cadence before the next deadline, even on a long reading hold.
        scheduleFrames(moving: elapsed < reveal || timeInTurn >= -0.26)
        let progress = inTurn ? timeInTurn / turn : 0
        if let poemScene {
            if !preparedTurn && elapsed >= reveal && timeInTurn < 0 && index != next {
                preparedTurn = true
                poemScene.prepareTurn(from: index, alternate: currentChoice, to: next,
                                      nextAlternate: nextChoice, visibility: options.annotations)
            }
            showScene(index: index, alternate: currentChoice, next: inTurn ? next : nil,
                      nextAlternate: nextChoice, progress: progress, revealing: elapsed < reveal ? elapsed : nil)
            return
        }
        if inTurn {
            if crossesPoem(from: index, to: next) {
                if let poemTransition,
                   showPoemTransition(poemTransition, progress: progress, from: index, to: next,
                                      alternate: currentChoice, nextAlternate: nextChoice) { return }
            } else if showLineTransition(progress: progress, from: index, to: next,
                                         alternate: currentChoice, nextAlternate: nextChoice) {
                return
            }
        }
        let still = stillURL(index, alternate: currentChoice)
        if !show(still) { show(frameURLs[index]) }
    }

    private func showLineTransition(progress: Double, from index: Int, to next: Int,
                                    alternate: Bool, nextAlternate: Bool) -> Bool {
        let outgoing = alternate ? variantKinds[index] : 0
        let incoming = nextAlternate ? variantKinds[next] : 0
        let shiftsLayout = outgoing == 2 || incoming == 2
        guard !shiftsLayout || layoutVariantTurns else { return false }
        let sample = Int(progress * Double(transitionFrames + 1)) - 1
        if sample < 0 {
            // The first cached sample follows the outgoing hold. Keep the still
            // on screen until that sample so alternate layouts do not switch renderers.
            return show(stillURL(index, alternate: alternate)) || show(frameURLs[index])
        }
        guard sample < transitionFrames else { return false }
        let phase = Double(sample + 1) / Double(transitionFrames + 1)
        let usesOutgoing: Bool
        let usesIncoming: Bool
        if continuousLineTurns {
            // All moving rows interpolate between both endpoint layouts.
            usesOutgoing = outgoing == 2 || (outgoing == 1 && phase < 0.24)
            usesIncoming = incoming == 2
        } else {
            usesOutgoing = outgoing > 0 && phase < (outgoing == 2 ? 0.66 : 0.24)
            usesIncoming = incoming > 0 && (incoming == 2 ? phase >= 0.38 : phase > 0.79)
        }
        let suffix: String
        if usesOutgoing && usesIncoming { suffix = "-alt-both" }
        else if usesOutgoing { suffix = "-alt-out" }
        else if usesIncoming { suffix = "-alt-in" }
        else { suffix = "" }

        let folder = frameURLs[index].deletingLastPathComponent()
        let name = String(format: "turn-%02d-%02d", index, sample)
        if show(folder.appendingPathComponent(name + suffix + ".png")) { return true }
        return !suffix.isEmpty && !shiftsLayout && show(folder.appendingPathComponent(name + ".png"))
    }

    private func showScene(index: Int, alternate: Bool, next: Int? = nil, nextAlternate: Bool = false,
                           progress: Double = 0, revealing: TimeInterval? = nil) {
        let frame = SceneFrame(index: index, alternate: alternate, next: next, nextAlternate: nextAlternate,
                               progress: progress, revealing: revealing)
        if sceneFrame != frame {
            sceneFrame = frame
            needsDisplay = true
        }
    }

    @discardableResult
    private func show(_ url: URL) -> Bool {
        if url != currentURL {
            guard let image = NSImage(contentsOf: url) else { return false }
            currentImage = colorized(image)
            currentURL = url
            needsDisplay = true
        }
        if sceneFrame != nil {
            sceneFrame = nil
            needsDisplay = true
        }
        return true
    }

    private func colorized(_ image: NSImage) -> NSImage {
        let palette = options.palette
        guard palette != .whiteOnBlack, let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return image }
        let filter = CIFilter.falseColor()
        filter.inputImage = CIImage(cgImage: pixels)
        filter.color0 = palette.background
        filter.color1 = palette.text
        guard let output = filter.outputImage, let mapped = colorContext.createCGImage(output, from: output.extent)
        else { return image }
        return NSImage(cgImage: mapped, size: image.size)
    }

    public override func draw(_ dirtyRect: NSRect) {
        if (startedAt == nil && animatesOpening) || opening?.progress == 0 {
            NSColor.black.setFill()
            dirtyRect.fill()
            return
        }
        let background = options.palette.background
        let color = NSColor(srgbRed: background.red, green: background.green, blue: background.blue, alpha: 1)
        let paletteFraction = opening?.paletteFraction ?? 1
        let backdrop = paletteFraction < 1 ? NSColor.black.blended(withFraction: paletteFraction, of: color) ?? color : color
        backdrop.setFill()
        dirtyRect.fill()
        if let sceneFrame, let poemScene {
            poemScene.draw(in: bounds, text: NSColor(ciColor: options.palette.text), background: backdrop,
                           index: sceneFrame.index, alternate: sceneFrame.alternate, next: sceneFrame.next,
                           nextAlternate: sceneFrame.nextAlternate, progress: sceneFrame.progress,
                           visibility: options.annotations, arrivalProgress: opening?.progress, revealing: sceneFrame.revealing)
            return
        }
        guard let image = currentImage else { return }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let fittedSize = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let offset = opening.map { $0.frames.isEmpty ? bounds.height * $0.remainingTravel : 0 } ?? 0
        let frame = NSRect(x: bounds.midX - fittedSize.width / 2, y: bounds.midY - fittedSize.height / 2 - offset,
                           width: fittedSize.width, height: fittedSize.height)
        if paletteFraction < 1 {
            NSColor.black.setFill()
            dirtyRect.intersection(frame).fill()
        }
        image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: paletteFraction)
    }
}

// The installer atomically replaces the bundle. An inode change detects replacements
// even when the archive retained the previous manifest's modification date and size.
private struct ManifestStamp: Equatable {
    let inode: UInt64
    let modified: Date
    let size: UInt64

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber else { return nil }
        self.inode = inode.uint64Value
        self.modified = modified
        self.size = size.uint64Value
    }
}

private struct Opening {
    let start: TimeInterval
    let duration: TimeInterval
    var frames: [URL]
    var progress: Double = 0

    var paletteFraction: CGFloat { Self.ease(min(1, progress / 0.06)) }
    var remainingTravel: CGFloat { 1 - Self.ease(progress) }

    private static func ease(_ time: Double) -> Double { time * time * (3 - 2 * time) }
}

private struct SceneFrame: Equatable {
    let index: Int
    let alternate: Bool
    let next: Int?
    let nextAlternate: Bool
    let progress: Double
    let revealing: TimeInterval?
}

private enum ReadingPace: Int {
    case brisk, standard, relaxed

    var holdScale: Double {
        switch self {
        case .brisk: 0.75
        case .standard: 1
        case .relaxed: 1.5
        }
    }
}

private struct PlaybackSettings: Decodable {
    let count: Int
    let cachedLineCount: Int?
    let sceneOffsets: [[Int]]?
    let seconds: TimeInterval
    let dwellSeconds: [TimeInterval]?
    let transitionSeconds: TimeInterval?
    let transitionFrames: Int?
    let poemTransition: PoemTransitionAssets?
    let poemLengths: [Int]?
    let definitionVariants: [Int]?
    let layoutVariantTurns: Bool?
    let continuousLineTurns: Bool?
    let assetFormatVersion: Int?
    let poems: [PoemIdentity]?
    let annotationFormat: Int?

    var liveAnnotations: Bool { annotationFormat == 1 }
}

private struct PoemTransitionAssets: Decodable {
    let seconds: TimeInterval
    let departureEnd: Double
    let arrivalStart: Double
    let exitFrames: Int
    let entryFrames: Int

    var isValid: Bool {
        seconds.isFinite && seconds > 0 && seconds <= 12 &&
            departureEnd > 0 && departureEnd <= arrivalStart && arrivalStart < 1 &&
            exitFrames > 0 && entryFrames > 0
    }
}

private enum Palette: String, CaseIterable {
    case whiteOnBlack, blackOnIvory, amberOnCharcoal, iceOnNavy

    var name: String {
        switch self {
        case .whiteOnBlack: "White on Black"
        case .blackOnIvory: "Black on Ivory"
        case .amberOnCharcoal: "Amber on Charcoal"
        case .iceOnNavy: "Ice Blue on Navy"
        }
    }

    var text: CIColor {
        switch self {
        case .whiteOnBlack: CIColor(red: 1, green: 1, blue: 1)
        case .blackOnIvory: CIColor(red: 0.06, green: 0.05, blue: 0.03)
        case .amberOnCharcoal: CIColor(red: 1, green: 0.84, blue: 0.54)
        case .iceOnNavy: CIColor(red: 0.78, green: 0.93, blue: 1)
        }
    }

    var background: CIColor {
        switch self {
        case .whiteOnBlack: CIColor(red: 0, green: 0, blue: 0)
        case .blackOnIvory: CIColor(red: 0.97, green: 0.95, blue: 0.87)
        case .amberOnCharcoal: CIColor(red: 0.09, green: 0.08, blue: 0.07)
        case .iceOnNavy: CIColor(red: 0.04, green: 0.07, blue: 0.12)
        }
    }
}

private struct ScreenSaverOptions: Equatable {
    var pace: ReadingPace
    var palette: Palette
    var shuffle: Bool
    var contextualRotation: Bool
    var authors: Set<String>
    var poems: Set<String>
    var annotations = AnnotationOptions()

    init(_ defaults: UserDefaults?) {
        pace = (defaults?.object(forKey: "ReadingPace") as? Int).flatMap(ReadingPace.init(rawValue:)) ?? .standard
        palette = defaults?.string(forKey: "Palette").flatMap(Palette.init(rawValue:)) ?? .whiteOnBlack
        shuffle = defaults?.object(forKey: "ShufflePoems") as? Bool ?? true
        contextualRotation = defaults?.object(forKey: "ContextualRotation") as? Bool ?? true
        authors = Set(defaults?.stringArray(forKey: "SelectedAuthors") ?? [])
        poems = Set(defaults?.stringArray(forKey: "SelectedPoems") ?? [])
        annotations.definitions = defaults?.object(forKey: "ShowDefinitions") as? Bool ?? true
        annotations.context = defaults?.object(forKey: "ShowContextNotes") as? Bool ?? true
        annotations.scansion = defaults?.object(forKey: "ShowScansion") as? Bool ?? true
        annotations.partsOfSpeech = defaults?.object(forKey: "ShowPartsOfSpeech") as? Bool ?? true
    }

    var usesFullLibrary: Bool { authors.isEmpty && poems.isEmpty }

    func includes(_ poem: PoemIdentity) -> Bool {
        (usesFullLibrary && poem.defaultRotation != false) || authors.contains(poem.authorID) || poems.contains(poem.id)
    }

    func save(to defaults: UserDefaults?) {
        defaults?.set(pace.rawValue, forKey: "ReadingPace")
        defaults?.set(palette.rawValue, forKey: "Palette")
        defaults?.set(shuffle, forKey: "ShufflePoems")
        defaults?.set(contextualRotation, forKey: "ContextualRotation")
        defaults?.set(authors.sorted(), forKey: "SelectedAuthors")
        defaults?.set(poems.sorted(), forKey: "SelectedPoems")
        defaults?.set(annotations.definitions, forKey: "ShowDefinitions")
        defaults?.set(annotations.context, forKey: "ShowContextNotes")
        defaults?.set(annotations.scansion, forKey: "ShowScansion")
        defaults?.set(annotations.partsOfSpeech, forKey: "ShowPartsOfSpeech")
        defaults?.synchronize()
    }
}


private final class SettingsSheet: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    private final class Choice: NSObject {
        let id: String
        let title: String
        let children: [Choice]

        init(id: String, title: String, children: [Choice] = []) {
            self.id = id
            self.title = title
            self.children = children
        }

        var poemIDs: Set<String> {
            children.isEmpty ? [id] : Set(children.map(\.id))
        }
    }

    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 570),
                        styleMask: [.titled], backing: .buffered, defer: false)
    private let defaults: UserDefaults?
    private let groups: [Choice]
    private var visibleGroups: [Choice] = []
    private let search = NSSearchField()
    private let catalog: [PoemIdentity]
    private let allowsAnnotations: Bool
    private let outline = NSOutlineView()
    private let pace = NSPopUpButton()
    private let palette = NSPopUpButton()
    private let rotation = NSPopUpButton()
    private let definitions = NSButton(checkboxWithTitle: "Show Definitions", target: nil, action: nil)
    private let context = NSButton(checkboxWithTitle: "Show Context Notes", target: nil, action: nil)
    private let scansion = NSButton(checkboxWithTitle: "Show Scansion", target: nil, action: nil)
    private let partsOfSpeech = NSButton(checkboxWithTitle: "Show Parts of Speech", target: nil, action: nil)
    private let library = NSButton(checkboxWithTitle: "Use default rotation", target: nil, action: nil)
    private let clear = NSButton(title: "Clear Selection", target: nil, action: nil)
    private let sample = NSTextField(labelWithString: "Sample text")
    private let done = NSButton(title: "Done", target: nil, action: nil)
    private var selected = Set<String>()

    init(catalog: [PoemIdentity], defaults: UserDefaults?, allowsAnnotations: Bool) {
        self.catalog = catalog
        self.defaults = defaults
        self.allowsAnnotations = allowsAnnotations
        groups = Dictionary(grouping: catalog, by: \.authorID).values
            .compactMap { poems in
                guard let first = poems.first else { return nil }
                let children = poems.map { Choice(id: $0.id, title: $0.title) }
                return Choice(id: first.authorID, title: first.author, children: children)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        super.init()
        visibleGroups = groups
        makePanel()
        reloadSettings()
    }

    func reloadSettings() {
        let stored = ScreenSaverOptions(defaults)
        selected = Set(catalog.filter(stored.includes).map(\.id))
        library.state = stored.usesFullLibrary || selected.isEmpty ? .on : .off
        if library.state == .on { selectDefaultRotation() }
        pace.selectItem(at: stored.pace.rawValue)
        palette.selectItem(withTitle: stored.palette.name)
        rotation.selectItem(at: stored.shuffle ? (stored.contextualRotation ? 0 : 1) : 2)
        definitions.state = stored.annotations.definitions ? .on : .off
        context.state = stored.annotations.context ? .on : .off
        scansion.state = stored.annotations.scansion ? .on : .off
        partsOfSpeech.state = stored.annotations.partsOfSpeech ? .on : .off
        updateSample()
        updateSelection()
    }

    private func makePanel() {
        panel.title = "Line by Line"
        panel.isReleasedWhenClosed = false
        pace.addItems(withTitles: ["Brisk", "Standard", "Relaxed"])
        palette.addItems(withTitles: Palette.allCases.map(\.name))
        palette.target = self
        palette.action = #selector(updateSample)
        rotation.addItems(withTitles: ["Time and Season", "Shuffle", "Library Order"])
        library.target = self
        library.action = #selector(toggleFullLibrary)
        clear.target = self
        clear.action = #selector(clearSelection)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Poems"))
        column.minWidth = 180
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.headerView = nil
        outline.indentationPerLevel = 16
        outline.rowHeight = 23
        outline.allowsMultipleSelection = false
        outline.selectionHighlightStyle = .none
        outline.dataSource = self
        outline.delegate = self
        outline.setAccessibilityLabel("Authors and poems")
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(close))
        cancel.keyEquivalent = "\u{1b}"
        done.target = self
        done.action = #selector(save)
        done.keyEquivalent = "\r"
        sample.isBezeled = true
        sample.isBordered = true
        sample.drawsBackground = true
        sample.alignment = .center
        sample.setContentHuggingPriority(.required, for: .horizontal)

        let options = NSGridView(views: [
            [NSTextField(labelWithString: "Reading Pace"), pace, NSView()],
            [NSTextField(labelWithString: "Colors"), palette, sample],
            [NSTextField(labelWithString: "Rotation Order"), rotation, NSView()],
        ])
        search.placeholderString = "Find a poem or author"
        search.delegate = self
        search.setAccessibilityLabel("Find a poem or author")
        let heading = NSTextField(labelWithString: "Authors and Poems")
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let annotations = NSGridView(views: [[definitions, context], [scansion, partsOfSpeech]])
        annotations.columnSpacing = 18
        annotations.isHidden = !allowsAnnotations
        let selectors = NSStackView(views: [library, clear])
        selectors.spacing = 12
        let actions = NSStackView(views: [cancel, done])
        actions.spacing = 8
        let content = NSStackView(views: [options, annotations, heading, search, selectors, scroll, actions])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.setCustomSpacing(20, after: options)
        content.setCustomSpacing(14, after: scroll)
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let surface = panel.contentView else { return }
        surface.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: surface.topAnchor, constant: 20),
            content.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -20),
            content.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -18),
            scroll.widthAnchor.constraint(equalTo: content.widthAnchor),
            search.widthAnchor.constraint(equalTo: content.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 190),
            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sample.widthAnchor.constraint(equalToConstant: 96),
        ])
    }

    func controlTextDidChange(_ notification: Notification) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        visibleGroups = query.isEmpty ? groups : groups.compactMap { group in
            if group.title.localizedStandardContains(query) { return group }
            let children = group.children.filter { $0.title.localizedStandardContains(query) }
            return children.isEmpty ? nil : Choice(id: group.id, title: group.title, children: children)
        }
        outline.reloadData()
        if !query.isEmpty { outline.expandItem(nil, expandChildren: true) }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Choice)?.children.count ?? visibleGroups.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? Choice)?.children ?? visibleGroups)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Choice)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { false }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let choice = item as? Choice else { return nil }
        let box = NSButton(checkboxWithTitle: choice.title, target: self, action: #selector(toggleChoice(_:)))
        let count = choice.poemIDs.intersection(selected).count
        box.allowsMixedState = !choice.children.isEmpty
        box.state = count == 0 ? .off : count == choice.poemIDs.count ? .on : .mixed
        box.lineBreakMode = .byTruncatingTail
        box.toolTip = choice.title
        return box
    }

    @objc private func updateSample() {
        let choice = Palette.allCases[max(0, palette.indexOfSelectedItem)]
        sample.textColor = NSColor(ciColor: choice.text)
        sample.backgroundColor = NSColor(ciColor: choice.background)
    }

    private func selectDefaultRotation() {
        selected = Set(catalog.filter { $0.defaultRotation != false }.map(\.id))
    }

    @objc private func toggleFullLibrary() {
        if library.state == .on { selectDefaultRotation() }
        updateSelection()
    }

    @objc private func clearSelection() {
        selected.removeAll()
        library.state = .off
        updateSelection()
    }

    @objc private func toggleChoice(_ sender: NSButton) {
        let row = outline.row(for: sender)
        guard row >= 0, let choice = outline.item(atRow: row) as? Choice else { return }
        let poems = choice.poemIDs
        if poems.isSubset(of: selected) { selected.subtract(poems) }
        else { selected.formUnion(poems) }
        library.state = .off
        updateSelection()
    }

    private func updateSelection() {
        if outline.numberOfRows > 0 {
            outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows),
                               columnIndexes: IndexSet(integer: 0))
        }
        done.isEnabled = library.state == .on || !selected.isEmpty
        clear.isEnabled = !selected.isEmpty
    }

    @objc private func save() {
        var stored = ScreenSaverOptions(defaults)
        stored.pace = ReadingPace(rawValue: pace.indexOfSelectedItem) ?? .standard
        stored.palette = Palette.allCases[max(0, palette.indexOfSelectedItem)]
        stored.shuffle = rotation.indexOfSelectedItem != 2
        stored.contextualRotation = rotation.indexOfSelectedItem == 0
        stored.annotations.definitions = definitions.state == .on
        stored.annotations.context = context.state == .on
        stored.annotations.scansion = scansion.state == .on
        stored.annotations.partsOfSpeech = partsOfSpeech.state == .on
        let wholeAuthors = groups.filter { $0.poemIDs.isSubset(of: selected) }
        let wholeAuthorPoems = Set(wholeAuthors.flatMap { $0.poemIDs })
        stored.authors = library.state == .on ? [] : Set(wholeAuthors.map(\.id))
        stored.poems = library.state == .on ? [] : selected.subtracting(wholeAuthorPoems)
        stored.save(to: defaults)
        close()
    }

    @objc private func close() {
        if let parent = panel.sheetParent { parent.endSheet(panel) }
        else { panel.close() }
    }
}
