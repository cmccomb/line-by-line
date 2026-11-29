import AppKit

struct AnnotationOptions: Equatable {
    var definitions = true
    var context = true
    var scansion = true
    var partsOfSpeech = true

    var isDefault: Bool { self == AnnotationOptions() }
}

final class PoemScene {
    private struct Callout: Decodable {
        var word: String?
        var focus: String?
        var definition: String?
        var alternate_definition: String?
    }

    private struct Nucleus: Decodable {
        let center: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let span = try? container.decode([Int].self), span.count == 2, span[0] >= 0, span[1] > span[0] {
                center = (Double(span[0]) + Double(span[1])) / 2
            } else if let offset = try? container.decode(Int.self), offset >= 0 {
                center = Double(offset) + 0.5
            } else {
                center = nil
            }
        }
    }

    private struct WordGroup: Decodable {
        let count: Int
        let nuclei: [Nucleus]?
    }

    private struct Mark: Decodable {
        let start: Int
        let end: Int
        let sign: String
    }

    private struct AnalyzedWord: Decodable {
        let start: Int
        let end: Int
        let pos: String
        let marks: [Mark]
    }

    private struct Line: Decodable {
        let text: String
        let translation: String?
        let analysis: [AnalyzedWord]?
        let original: String?
        let romanization: String?
        let original_anchor: String?
        let group: Int?
        let morae_by_character: [Int]?
        let beats: [Int?]?
        let word_groups: [WordGroup]?
        let pos: [String]?
        let phrases: [String]?
        let word: String?
        let focus: String?
        let definition: String?
        let alternate_definition: String?
        let other_callout: Callout?
        let reading_note: String?
    }

    private struct Poem: Decodable {
        let title: String
        let author: String
        let mode: String
        let context: String?
        let context_name: String?
        let translation_note: String?
        let groups: [[String]]?
        let lines: [Line]
    }

    private struct Position {
        let poem: Int
        let line: Int
    }

    private struct Note {
        let label: String
        let text: String
        let anchor: String?
        let onOriginal: Bool
    }

    private struct Label {
        let contents: String
        let x: CGFloat
        var y: CGFloat
        let font: NSFont
        var opacity: CGFloat = 1
        let revealAt: TimeInterval
        let width: CGFloat

        init(contents: String, x: CGFloat, y: CGFloat, font: NSFont, opacity: CGFloat = 1,
             centered: Bool = false, revealAt: TimeInterval = 0) {
            self.contents = contents
            self.width = PoemScene.measure(contents, font)
            self.x = centered ? x - width / 2 : x
            self.y = y
            self.font = font
            self.opacity = opacity
            self.revealAt = revealAt
        }
    }

    private struct LineGeometry {
        let top: CGFloat
        let bottom: CGFloat
        let verseY: CGFloat
        let annotationFont: NSFont
        let marksHeight: CGFloat
        let tagFont: NSFont
        let posHeight: CGFloat
        let sourceFont: NSFont
        let sourceHeight: CGFloat
        let translationRows: [String]
        let callout: Note?
        let calloutRows: [String]
    }

    private struct ShadowBounds {
        var upper: CGFloat
        var lower: CGFloat
    }

    private struct Layout {
        let title: (heading: [Label], details: [Label])
        let verse: Label
        let lineNumber: Int
        let verseHeight: CGFloat
        let openingLift: CGFloat?
        let closingShift: CGFloat?
        let upperShadowY: CGFloat
        let lowerShadowY: CGFloat
        let ghostLineNumbers: [Int: Label]
        let visibleLines: ClosedRange<Int>

        func label(at line: Int) -> Label? {
            line == lineNumber ? verse : ghostLineNumbers[line]
        }

        func shadowY(for line: Int, above: Bool) -> CGFloat {
            let anchor = above ? upperShadowY : lowerShadowY
            return anchor + CGFloat(line - lineNumber) * verseHeight
        }
        let original: [Label]
        let translationLeader: [CGPoint]
        let marks: [Label]
        let tags: [Label]
        let note: [Label]
        let leader: [CGPoint]
        let anchorY: CGFloat
        let noteStartsAt: TimeInterval

        var revealDuration: TimeInterval {
            noteStartsAt + (note.isEmpty && original.isEmpty ? 0 : PoemScene.noteSlideEnd)
        }
    }

    private struct LayoutKey: Equatable {
        let index: Int
        let alternate: Bool
        let visibility: AnnotationOptions
    }

    static let handoffDuration: TimeInterval = 7.2
    private static let noteSlideEnd: TimeInterval = 0.94
    private static let languageLabelDuration: TimeInterval = 0.25
    private static let annotationPause: TimeInterval = 0.50
    private static let canvas = NSSize(width: 2400, height: 1350)
    private static let markInterval: TimeInterval = 0.38
    private static let wordInterval: TimeInterval = 0.36
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+(?:['’][\p{L}\p{M}\p{N}]+)*"#)
    private let poems: [Poem]
    private let positions: [Position]
    private let fontSizes: [CGFloat]
    private let liveBytes: Data?
    private let liveSpans: [Range<Int>]
    private var recentlyLoaded: [(index: Int, poem: Poem, size: CGFloat)] = []
    private var previous: (LayoutKey, Layout)?
    private var upcoming: (LayoutKey, Layout)?
    private var shadowCache: (poem: Int, visibility: AnnotationOptions, rows: [Int: ShadowBounds])?

    var count: Int { positions.count }

    init?(file: URL, additions: URL? = nil, indexed: URL? = nil,
          offsets: [[Int]] = [], lengths: [Int]? = nil) {
        guard let data = try? Data(contentsOf: file),
              var poems = try? JSONDecoder().decode([Poem].self, from: data) else { return nil }
        if let additions {
            guard let payload = try? Data(contentsOf: additions),
                  let extra = try? JSONDecoder().decode([Poem].self, from: payload) else { return nil }
            poems.append(contentsOf: extra)
        }
        let knownLengths = poems.map { $0.lines.count }
        let allLengths = lengths ?? knownLengths
        guard !allLengths.isEmpty, knownLengths.allSatisfy({ $0 > 0 }),
              knownLengths == Array(allLengths.prefix(poems.count)),
              allLengths.count == poems.count + offsets.count else { return nil }

        var spans: [Range<Int>] = []
        if let indexed {
            guard let bytes = try? Data(contentsOf: indexed, options: .mappedIfSafe) else { return nil }
            for offset in offsets {
                guard offset.count == 2, (0...bytes.count).contains(offset[0]),
                      offset[1] > 0, offset[1] <= bytes.count - offset[0] else { return nil }
                spans.append(offset[0]..<(offset[0] + offset[1]))
            }
            liveBytes = bytes
        } else {
            guard offsets.isEmpty else { return nil }
            liveBytes = nil
        }
        liveSpans = spans
        self.poems = poems
        positions = allLengths.enumerated().flatMap { poem, count in
            (0..<count).map { Position(poem: poem, line: $0) }
        }
        fontSizes = poems.map(Self.fontSize)
    }

    private static func fontSize(_ poem: Poem) -> CGFloat {
        let longest = poem.lines.reduce(1) { length, line in
            max(length, line.text.count, poem.mode == "morae" ? 0 : (line.original ?? line.romanization ?? "").count)
        }
        return min(137, 1980 / (CGFloat(longest) * 0.603))
    }

    private func poem(at index: Int) -> (Poem, CGFloat)? {
        if index < poems.count { return (poems[index], fontSizes[index]) }
        if let record = recentlyLoaded.first(where: { $0.index == index }) {
            return (record.poem, record.size)
        }
        guard let liveBytes,
              let poem = try? JSONDecoder().decode(Poem.self, from: liveBytes.subdata(in: liveSpans[index - poems.count]))
        else { return nil }
        let size = Self.fontSize(poem)
        if recentlyLoaded.count == 3 { recentlyLoaded.removeFirst() }
        recentlyLoaded.append((index, poem, size))
        return (poem, size)
    }

    private static func font(_ size: CGFloat, medium: Bool = false) -> NSFont {
        NSFont(name: medium ? "Menlo-Bold" : "Menlo-Regular", size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: medium ? .semibold : .regular)
    }

    private static func measure(_ contents: String, _ font: NSFont) -> CGFloat {
        (contents as NSString).size(withAttributes: [.font: font]).width
    }

    private static func wordRanges(_ text: String) -> [NSRange] {
        wordPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
    }

    private func note(for line: Line, in poem: Poem, alternate: Bool, visibility: AnnotationOptions) -> Note? {
        if visibility.definitions,
           let callout = alternate ? line.other_callout : nil,
           let text = callout.definition {
            let label = callout.word ?? callout.focus ?? ""
            let senses = [text, callout.alternate_definition].compactMap { $0 }
            return Note(label: label, text: senses.joined(separator: "  ·  "), anchor: callout.focus, onOriginal: false)
        }
        if visibility.definitions, let text = line.definition {
            let original = line.original_anchor != nil && (line.original != nil || line.romanization != nil)
            let senses = [text, line.alternate_definition].compactMap { $0 }
            return Note(label: line.word ?? line.focus ?? "", text: senses.joined(separator: "  ·  "),
                        anchor: original ? line.original_anchor : line.focus, onOriginal: original)
        }
        guard visibility.context else { return nil }
        if let text = line.reading_note, line.word != "Line length" {
            return Note(label: line.word ?? "", text: text, anchor: line.focus, onOriginal: false)
        }
        if let text = poem.context {
            return Note(label: poem.context_name ?? "", text: text, anchor: nil, onOriginal: false)
        }
        return nil
    }

    func hold(at index: Int, alternate: Bool, visibility: AnnotationOptions, baseline: TimeInterval, turn: TimeInterval) -> Double {
        let address = positions[index]
        guard let (poem, _) = poem(at: address.poem), poem.lines.indices.contains(address.line)
        else { return baseline - min(2.65, turn) }
        let line = poem.lines[address.line]
        let words = Double(line.analysis?.count ?? Self.wordRanges(line.text).count)
        let visible = note(for: line, in: poem, alternate: alternate, visibility: visibility)
        let noteWords = Double(Self.wordRanges(visible.map { $0.label + " " + $0.text } ?? "").count)
        let source = line.translation ?? line.original ?? line.romanization ?? ""
        let sourceLoad = source.isEmpty ? 0 : 5 + Double(source.count)
        let grammaticalLoad = visibility.partsOfSpeech ? 0.18 * words : 0
        let markCount = line.analysis?.reduce(0) { $0 + $1.marks.count } ?? line.beats?.count ?? 0
        let rhythmicLoad = visibility.scansion ? 0.15 * Double(markCount) : 0
        let load = words + 0.72 * noteWords + sourceLoad + grammaticalLoad + rhythmicLoad
        let factor = max(0.75, min(2.25, 0.70 + 0.022 * load))
        return ((baseline - min(2.65, turn)) * factor * 20).rounded() / 20
    }

    private static func wrap(_ contents: String, font: NSFont, width: CGFloat) -> [String] {
        var rows: [String] = []
        var current = ""
        for word in contents.split(whereSeparator: \.isWhitespace) {
            let candidate = current.isEmpty ? String(word) : current + " " + word
            if !current.isEmpty, measure(candidate, font) > width {
                rows.append(current)
                current = String(word)
            } else {
                current = candidate
            }
        }
        if !current.isEmpty { rows.append(current) }
        return rows
    }

    private func geometry(for poem: Poem, lineNumber: Int, fontSize: CGFloat, alternate: Bool,
                          visibility: AnnotationOptions) -> LineGeometry {
        let line = poem.lines[lineNumber]
        let annotationFont = Self.font(max(16, (line.translation != nil && poem.mode == "morae" ? 0.42 : 0.6) * fontSize))
        let tagFont = Self.font(max(10, min(25, fontSize * 0.32)))
        let verseHeight = fontSize * 1.21
        let posHeight = visibility.partsOfSpeech ? tagFont.pointSize + 23 : 0
        let marksHeight = visibility.scansion ? annotationFont.pointSize * 0.60 + 5 : 0
        let source = line.translation ?? line.original ?? line.romanization
        let translation = line.translation != nil
        let haiku = poem.mode == "morae" && line.original != nil
        let sourceFont = Self.font(haiku || translation ? 39 : fontSize)
        let translationRows = line.translation.map { Self.wrap($0, font: sourceFont, width: 2064) } ?? []
        let sourceHeight: CGFloat = source == nil ? 0 : translation ? CGFloat(translationRows.count) * 50 + 28
            : haiku ? 102 : verseHeight + 26
        let callout = note(for: line, in: poem, alternate: alternate, visibility: visibility)
        let calloutRows = callout.map { value in
            Self.wrap(value.label.isEmpty ? value.text : value.label + " · " + value.text, font: Self.font(28), width: 840)
        } ?? []
        let calloutHeight = calloutRows.isEmpty ? 0 : 30 + CGFloat(calloutRows.count) * 41
        let beforeVerse = sourceHeight + marksHeight + (callout?.onOriginal == true ? calloutHeight : 0)
        let afterVerse = posHeight + (callout?.onOriginal == true ? 0 : calloutHeight)
        let totalHeight = beforeVerse + verseHeight + afterVerse
        let back = min(2, lineNumber)
        let forward = min(2, poem.lines.count - lineNumber - 1)
        let edgeBias = CGFloat(back - forward) * 43
        let groupY = max(105, (Self.canvas.height - totalHeight) / 2 + edgeBias)
        return LineGeometry(top: groupY, bottom: groupY + totalHeight, verseY: groupY + beforeVerse,
                            annotationFont: annotationFont, marksHeight: marksHeight, tagFont: tagFont, posHeight: posHeight,
                            sourceFont: sourceFont, sourceHeight: sourceHeight, translationRows: translationRows,
                            callout: callout, calloutRows: calloutRows)
    }

    private func shadowBounds(for poem: Poem, at address: Position, fontSize: CGFloat,
                              visibility: AnnotationOptions) -> ShadowBounds {
        if shadowCache?.poem != address.poem || shadowCache?.visibility != visibility {
            shadowCache = (address.poem, visibility, [:])
        }
        let pitch = fontSize * 1.21
        let gap = max(48, fontSize * 0.76)
        func rawBounds(at line: Int) -> ShadowBounds {
            if let row = shadowCache?.rows[line] { return row }
            let primary = geometry(for: poem, lineNumber: line, fontSize: fontSize,
                                   alternate: false, visibility: visibility)
            var top = primary.top
            var bottom = primary.bottom
            if visibility.definitions, poem.lines[line].other_callout?.definition != nil {
                let alternate = geometry(for: poem, lineNumber: line, fontSize: fontSize,
                                         alternate: true, visibility: visibility)
                top = min(top, alternate.top)
                bottom = max(bottom, alternate.bottom)
            }
            let row = ShadowBounds(upper: max(0, top - gap),
                                   lower: min(Self.canvas.height, bottom + gap - pitch))
            shadowCache?.rows[line] = row
            return row
        }
        // Neighboring anchor positions can change by at most one row per line.
        // Once even an offscreen anchor cannot affect this row, stop measuring.
        var row = rawBounds(at: address.line)
        var step = 1
        while address.line >= step, CGFloat(step) * pitch < row.upper {
            row.upper = min(row.upper, rawBounds(at: address.line - step).upper + CGFloat(step) * pitch)
            step += 1
        }
        step = 1
        while address.line + step < poem.lines.count, Self.canvas.height - CGFloat(step) * pitch > row.lower {
            row.lower = max(row.lower, rawBounds(at: address.line + step).lower - CGFloat(step) * pitch)
            step += 1
        }
        return row
    }

    private func titleLabels(_ poem: Poem) -> (heading: [Label], details: [Label]) {
        let heading = Self.font(37, medium: true)
        let byline = Self.font(24)
        let credit = NSFontManager.shared.convert(Self.font(18), toHaveTrait: .italicFontMask)
        let right: CGFloat = 2296
        let rows = Self.wrap(poem.title, font: heading, width: 900)
        func align(_ text: String, at y: CGFloat, in font: NSFont) -> Label {
            Label(contents: text, x: right - Self.measure(text, font), y: y, font: font)
        }
        let names = rows.enumerated().map { align($0.element, at: 73 + CGFloat($0.offset) * 44, in: heading) }
        let authorY = 73 + CGFloat(rows.count) * 44 + 5
        var details = [align(poem.author, at: authorY, in: byline)]
        if let translator = poem.translation_note {
            details += Self.wrap(translator, font: credit, width: 520).enumerated().map {
                align($0.element, at: authorY + 32 + CGFloat($0.offset) * 24, in: credit)
            }
        }
        return (names, details)
    }

    private func layout(at index: Int, alternate: Bool, visibility: AnnotationOptions) -> Layout? {
        let address = positions[index]
        guard let (poem, fontSize) = poem(at: address.poem), poem.lines.indices.contains(address.line) else { return nil }
        let line = poem.lines[address.line]
        let type = Self.font(fontSize)
        let calloutFont = Self.font(28)
        let small = Self.font(23)
        let x: CGFloat = 168
        let width: CGFloat = 2064
        let verseHeight = fontSize * 1.21
        let metrics = geometry(for: poem, lineNumber: address.line, fontSize: fontSize,
                               alternate: alternate, visibility: visibility)
        let groupY = metrics.top
        let verseY = metrics.verseY
        let annotationFont = metrics.annotationFont
        let marksHeight = metrics.marksHeight
        let tagFont = metrics.tagFont
        let posHeight = metrics.posHeight
        let sourceFont = metrics.sourceFont
        let sourceHeight = metrics.sourceHeight
        let callout = metrics.callout
        let calloutRows = metrics.calloutRows
        let source = line.translation ?? line.original ?? line.romanization
        let translation = line.translation != nil
        let haiku = poem.mode == "morae" && line.original != nil
        let verse = Label(contents: line.text, x: x, y: verseY, font: type)

        var original: [Label] = []
        var originalWordEnd: CGFloat?
        var translationLeader: [CGPoint] = []
        if let source {
            if translation {
                original = metrics.translationRows.enumerated().map {
                    Label(contents: $0.element, x: x, y: groupY + CGFloat($0.offset) * 50, font: sourceFont)
                }
                translationLeader = [CGPoint(x: x - 14, y: groupY + 7),
                                     CGPoint(x: x - 14, y: groupY + sourceHeight - 19),
                                     CGPoint(x: x - 5, y: groupY + sourceHeight - 19)]
            } else if haiku, let group = line.group, let groups = poem.groups, groups.indices.contains(group),
               let counts = line.morae_by_character, counts.count == source.count,
               counts.allSatisfy({ $0 >= 0 }), counts.reduce(0, +) == groups[group].count {
                let gap: CGFloat = 114
                var sound = 0
                for (offset, character) in source.enumerated() {
                    let column = x + gap * CGFloat(offset)
                    original.append(Label(contents: String(character), x: column, y: groupY, font: sourceFont, centered: true))
                    let count = counts[offset]
                    let reading = groups[group][sound..<(sound + count)].joined(separator: " ")
                    sound += count
                    original.append(Label(contents: reading, x: column, y: groupY + 56, font: small, centered: true))
                    if callout?.anchor == String(character) {
                        originalWordEnd = column - x + max(Self.measure(String(character), sourceFont), Self.measure(reading, small)) / 2 + 8
                    }
                }
            } else {
                original.append(Label(contents: source, x: x, y: groupY, font: sourceFont))
                originalWordEnd = callout?.anchor.flatMap { anchor in
                    source.range(of: anchor).map { Self.measure(String(source[..<$0.upperBound]), sourceFont) }
                }
                if haiku, let group = line.group, let groups = poem.groups, groups.indices.contains(group) {
                    let reading = groups[group].joined(separator: "  ")
                    original.append(Label(contents: reading, x: x, y: groupY + 54, font: small))
                }
            }
        }

        let text = line.text as NSString
        let words = Self.wordRanges(line.text)
        var syllable = 0
        var marks: [Label] = []
        var tags: [Label] = []
        var wordStart: TimeInterval = 0.26
        func nextWord(after previousMarkCount: Int) {
            if visibility.partsOfSpeech || previousMarkCount > 0 {
                let laterMarks = max(0, previousMarkCount - 1)
                wordStart += Self.wordInterval + Double(laterMarks) * Self.markInterval
            }
        }
        if let analysis = line.analysis {
            func center(_ start: Int, _ end: Int) -> CGFloat {
                let length = text.length
                let left = start.clamped(to: 0...length)
                let right = end.clamped(to: left...length)
                return x + (Self.measure(text.substring(to: left), type) + Self.measure(text.substring(to: right), type)) / 2
            }
            for word in analysis {
                if visibility.partsOfSpeech {
                    tags.append(Label(contents: word.pos, x: center(word.start, word.end),
                                      y: verseY + verseHeight + 9, font: tagFont, centered: true, revealAt: wordStart))
                }
                var count = 0
                if visibility.scansion {
                    for mark in word.marks {
                        let signs = Array(mark.sign)
                        let pitch = Self.measure("·", annotationFont)
                        let midpoint = center(mark.start, mark.end)
                        for (index, sign) in signs.enumerated() {
                            let offset = (CGFloat(index) - CGFloat(signs.count - 1) / 2) * pitch
                            marks.append(Label(contents: String(sign), x: midpoint + offset,
                                               y: verseY - marksHeight, font: annotationFont, centered: true,
                                               revealAt: wordStart + Double(count) * Self.markInterval))
                            count += 1
                        }
                    }
                }
                nextWord(after: count)
            }
        } else {
            for (number, range) in words.enumerated() {
                let word = text.substring(with: range)
                let start = x + Self.measure(text.substring(to: range.location), type)
                let wordWidth = Self.measure(word, type)
                if visibility.partsOfSpeech, let parts = line.pos, parts.indices.contains(number) {
                    tags.append(Label(contents: parts[number], x: start + wordWidth / 2,
                                      y: verseY + verseHeight + 9, font: tagFont, centered: true, revealAt: wordStart))
                }
                var count = 0
                if visibility.scansion {
                    let group = line.word_groups.flatMap { $0.indices.contains(number) ? $0[number] : nil }
                    let beatSymbols: [String]
                    if line.phrases != nil {
                        beatSymbols = word.range(of: "[A-Z]{2}", options: .regularExpression) == nil ? [] : ["´"]
                    } else {
                        beatSymbols = (0..<(group?.count ?? 1)).map { offset in
                            guard let beats = line.beats, beats.indices.contains(syllable + offset),
                                  let beat = beats[syllable + offset] else { return "?" }
                            return beat == 0 ? "˘" : "´"
                        }
                    }
                    count = beatSymbols.count
                    let nuclei = group?.nuclei?.count == count ? group?.nuclei : nil
                    // Numerals and other compact spellings need extra room for spoken syllables.
                    let band = count > word.count
                        ? max(wordWidth, Self.measure(beatSymbols.joined(separator: " "), annotationFont)) : wordWidth
                    let hasPronouncedEnding = word.precomposedStringWithCanonicalMapping.lowercased().hasSuffix("èd")
                    for (offset, mark) in beatSymbols.enumerated() {
                        let clearance = hasPronouncedEnding && nuclei != nil && offset == count - 1 ? fontSize * 0.12 : 0
                        let center = nuclei?[offset].center
                        let portion = center.map { CGFloat($0 / Double(max(word.count, 1))).clamped(to: 0...1) }
                            ?? (CGFloat(offset) + 0.5) / CGFloat(count)
                        marks.append(Label(contents: mark, x: start + wordWidth / 2 + (portion - 0.5) * band,
                                           y: verseY - marksHeight - clearance, font: annotationFont, centered: true,
                                           revealAt: wordStart + Double(offset) * Self.markInterval))
                    }
                    syllable += count
                }
                nextWord(after: count)
            }
        }

        var notes: [Label] = []
        var leader: [CGPoint] = []
        if let callout {
            let noteY = (callout.onOriginal ? groupY + sourceHeight : verseY + verseHeight + posHeight) + 22
            let focalEnd = callout.onOriginal ? originalWordEnd : callout.anchor.flatMap { anchor in
                line.text.range(of: anchor).map { Self.measure(String(line.text[..<$0.upperBound]), type) }
            }
            let leaderX = (x + (focalEnd ?? 0) + 9).clamped(to: (x + 1)...(x + width - 4))
            let rightAligned = leaderX > x + width / 2
            for (row, contents) in calloutRows.enumerated() {
                let leading = rightAligned ? leaderX - 14 - Self.measure(contents, calloutFont) : leaderX + 14
                notes.append(Label(contents: contents, x: max(x, leading), y: noteY + CGFloat(row) * 41, font: calloutFont))
            }
            let leaderTop = callout.onOriginal ? groupY + fontSize * (haiku ? 0.22 : 0.58) : verseY + verseHeight - 3
            leader = [CGPoint(x: leaderX, y: leaderTop),
                      CGPoint(x: leaderX, y: noteY + CGFloat(calloutRows.count) * 41)]
        }

        let shadows = shadowBounds(for: poem, at: address, fontSize: fontSize, visibility: visibility)
        var surrounding: [Int: Label] = [:]
        for direction in [-1, 1] {
            let anchor = direction < 0 ? shadows.upper : shadows.lower
            var neighbor = address.line + direction
            while poem.lines.indices.contains(neighbor) {
                let y = anchor + CGFloat(neighbor - address.line) * verseHeight
                guard y >= 53, y + verseHeight <= Self.canvas.height - 53 else { break }
                let opacity = max(0.17, 0.48 * pow(0.72, Double(abs(address.line - neighbor) - 1)))
                surrounding[neighbor] = Label(contents: poem.lines[neighbor].text, x: x, y: y, font: type, opacity: opacity)
                neighbor += direction
            }
        }
        let openingLift: CGFloat?
        if address.line == 0 {
            openingLift = surrounding[1].map { max(0, $0.y - verseHeight - verseY) } ?? fontSize * 0.18
        } else {
            openingLift = nil
        }
        let closingShift: CGFloat?
        if address.line == poem.lines.count - 1 {
            closingShift = surrounding[address.line - 1].map { $0.y + verseHeight - verseY } ?? 0
        } else {
            closingShift = nil
        }
        let hasAnnotation = !notes.isEmpty || !original.isEmpty
        let labelStart = max(marks.last?.revealAt ?? 0, tags.last?.revealAt ?? 0)
        let noteDelay = hasAnnotation ? Self.languageLabelDuration + Self.annotationPause : 0.30
        let noteStartsAt = labelStart > 0 ? labelStart + noteDelay : (hasAnnotation ? 0.26 : 0)
        let first = min(address.line, surrounding.keys.min() ?? address.line)
        let last = max(address.line, surrounding.keys.max() ?? address.line)
        return Layout(title: titleLabels(poem),
                      verse: verse, lineNumber: address.line, verseHeight: verseHeight,
                      openingLift: openingLift, closingShift: closingShift,
                      upperShadowY: shadows.upper, lowerShadowY: shadows.lower, ghostLineNumbers: surrounding,
                      visibleLines: first...last,
                      original: original, translationLeader: translationLeader, marks: marks, tags: tags,
                      note: notes, leader: leader, anchorY: verseY, noteStartsAt: noteStartsAt)
    }

    private func scenes(current: LayoutKey, next: LayoutKey?) -> (Layout, Layout?)? {
        let first: Layout?
        if let old = previous, old.0 == current { first = old.1 }
        else if let old = upcoming, old.0 == current { first = old.1 }
        else { first = layout(at: current.index, alternate: current.alternate, visibility: current.visibility) }
        guard let first else { return nil }
        previous = (current, first)
        guard let next else { return (first, nil) }
        let second = upcoming.flatMap { $0.0 == next ? $0.1 : nil }
            ?? layout(at: next.index, alternate: next.alternate, visibility: next.visibility)
        upcoming = second.map { (next, $0) }
        return (first, second)
    }

    func revealDuration(at index: Int, alternate: Bool, visibility: AnnotationOptions) -> TimeInterval {
        let key = LayoutKey(index: index, alternate: alternate, visibility: visibility)
        return scenes(current: key, next: nil)?.0.revealDuration ?? 0
    }

    func prepareTurn(from index: Int, alternate: Bool, to next: Int, nextAlternate: Bool, visibility: AnnotationOptions) {
        let current = LayoutKey(index: index, alternate: alternate, visibility: visibility)
        let following = LayoutKey(index: next, alternate: nextAlternate, visibility: visibility)
        _ = scenes(current: current, next: following)
    }

    private static func smooth(_ progress: Double, _ start: Double, _ end: Double) -> Double {
        let value = ((progress - start) / (end - start)).clamped(to: 0...1)
        return value * value * (3 - 2 * value)
    }

    func draw(in bounds: NSRect, text: NSColor, background: NSColor = .black, index: Int, alternate: Bool,
              next: Int?, nextAlternate: Bool, progress: Double, visibility: AnnotationOptions,
              arrivalProgress: Double? = nil, revealing: TimeInterval? = nil) {
        let first = LayoutKey(index: index, alternate: alternate, visibility: visibility)
        let second = next.map { LayoutKey(index: $0, alternate: nextAlternate, visibility: visibility) }
        guard let (outgoing, incoming) = scenes(current: first, next: second) else { return }
        let scale = min(bounds.width / Self.canvas.width, bounds.height / Self.canvas.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let drawing = NSAffineTransform()
        drawing.translateX(by: bounds.midX - Self.canvas.width * scale / 2, yBy: bounds.midY - Self.canvas.height * scale / 2)
        drawing.scale(by: scale)
        drawing.concat()
        func drawLabel(_ label: Label, opacity: CGFloat = 1, verticalOffset: CGFloat = 0, horizontalOffset: CGFloat = 0) {
            let alpha = label.opacity * opacity
            guard alpha > 0 else { return }
            let x = label.x + horizontalOffset
            let y = Self.canvas.height - label.y - label.font.pointSize * 1.19 - verticalOffset
            (label.contents as NSString).draw(at: NSPoint(x: x, y: y),
                withAttributes: [.font: label.font, .foregroundColor: text.withAlphaComponent(alpha)])
        }

        func drawFromLeader(_ labels: [Label], edge: CGFloat, left: Bool, progress: CGFloat, offset: CGFloat) {
            guard progress > 0, !labels.isEmpty else { return }
            if progress == 1 {
                for label in labels { drawLabel(label, verticalOffset: offset) }
                return
            }
            let distance = labels.map { label in
                left ? edge - label.x : label.x + label.width - edge
            }.max() ?? 0
            let displacement = (1 - progress) * distance * (left ? 1 : -1)
            let mask = left ? NSRect(x: 0, y: 0, width: edge, height: Self.canvas.height)
                            : NSRect(x: edge, y: 0, width: Self.canvas.width - edge, height: Self.canvas.height)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: mask).addClip()
            for label in labels { drawLabel(label, verticalOffset: offset, horizontalOffset: displacement) }
            NSGraphicsContext.restoreGraphicsState()
        }

        func drawAnnotations(_ layer: Layout, rolling: CGFloat, growth: CGFloat, packing: CGFloat,
                             sourcePacking: CGFloat? = nil, offset: CGFloat = 0, reveal: TimeInterval? = nil) {
            func drawLanguageLabels(_ labels: [Label], above: Bool) {
                for label in labels {
                    let progress = reveal.map { Self.smooth($0, label.revealAt, label.revealAt + Self.languageLabelDuration) } ?? 1
                    guard progress > 0 else { continue }
                    let packedY = (layer.anchorY - label.y) * packing + offset
                    if progress == 1 {
                        drawLabel(label, opacity: 1 - packing, verticalOffset: packedY)
                        continue
                    }
                    let height = Self.canvas.height
                    let edge = height - label.y
                    let lip = label.font.pointSize
                    let typeSize = layer.verse.font.pointSize
                    let verseEdge = height - (layer.verse.y + typeSize * (above ? 0.10 : 1.10))
                    let boundary = above ? max(verseEdge, edge - 1.49 * lip) : min(verseEdge, edge + 0.35 * lip)
                    let mask = above ? NSRect(x: 0, y: boundary, width: Self.canvas.width, height: height - boundary)
                                    : NSRect(x: 0, y: 0, width: Self.canvas.width, height: boundary)
                    let shift = typeSize * (above ? 0.58 : -0.48) * (1 - progress)
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(rect: mask).addClip()
                    drawLabel(label, opacity: progress, verticalOffset: packedY + shift)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
            drawLanguageLabels(layer.marks, above: true)
            drawLanguageLabels(layer.tags, above: false)
            let after = reveal.map { $0 - layer.noteStartsAt }
            let stem = after.map { Self.smooth($0, 0, 0.36) } ?? growth
            if let pin = layer.translationLeader.first, let anchor = layer.translationLeader.last {
                let slides = after.map { Self.smooth($0, 0.24, 0.86) } ?? 1 - rolling
                drawFromLeader(layer.original, edge: pin.x, left: false, progress: slides, offset: offset)
                let translationStem = after.map { Self.smooth($0, 0, 0.28) } ?? growth
                if translationStem > 0 {
                    let path = NSBezierPath()
                    path.lineWidth = 1
                    path.move(to: CGPoint(x: pin.x, y: Self.canvas.height - pin.y - offset))
                    for point in layer.translationLeader.dropFirst() {
                        path.line(to: CGPoint(x: point.x, y: Self.canvas.height - point.y - offset))
                    }
                    NSGraphicsContext.saveGraphicsState()
                    if after == nil, translationStem < 1 {
                        let edge = anchor.y - (anchor.y - pin.y) * translationStem
                        NSBezierPath(rect: NSRect(x: 0, y: 0, width: Self.canvas.width,
                                                 height: Self.canvas.height - edge - offset)).addClip()
                    }
                    text.withAlphaComponent(after == nil ? 1 : translationStem).setStroke()
                    path.stroke()
                    NSGraphicsContext.restoreGraphicsState()
                }
            } else {
                let sourceFold = after.map { 1 - Self.smooth($0, 0, 0.46) } ?? sourcePacking ?? packing
                for source in layer.original {
                    drawLabel(source, opacity: 1 - sourceFold, verticalOffset: (layer.anchorY - source.y) * sourceFold * 0.8 + offset)
                }
            }
            let slides = after.map { Self.smooth($0, 0.30, Self.noteSlideEnd) } ?? 1 - rolling
            if let pin = layer.leader.first, let first = layer.note.first {
                drawFromLeader(layer.note, edge: pin.x, left: first.x < pin.x, progress: slides, offset: offset)
            }
            if stem > 0, layer.leader.count == 2 {
                let a = layer.leader[0]
                let b = layer.leader[1]
                let path = NSBezierPath()
                path.lineWidth = 1
                path.move(to: CGPoint(x: a.x, y: Self.canvas.height - a.y - offset))
                path.line(to: CGPoint(x: b.x, y: Self.canvas.height - a.y - offset - (b.y - a.y) * stem))
                text.setStroke()
                path.stroke()
            }
        }

        func drawTitle(_ layer: Layout, slide: CGFloat = 0, reveal: CGFloat = 1) {
            guard slide < 1 else { return }
            let title = layer.title
            let anchor = (title.heading.last?.y ?? 73) + 35
            let details = title.details.enumerated().map { index, detail in
                let fraction = Self.smooth(reveal, min(0.4, 0.15 * Double(index)), 1)
                return (detail, fraction, (anchor - detail.y) * (1 - fraction))
            }
            let textLeft = (title.heading + title.details).map(\.x).min() ?? Self.canvas.width
            let headingLeft = title.heading.map(\.x).min() ?? Self.canvas.width
            let offset = slide * (Self.canvas.width - headingLeft + 8)
            let left = textLeft + offset - 16
            let bottom = details.reduce(anchor) { edge, item in
                let (label, fraction, shift) = item
                return fraction > 0 ? max(edge, label.y + shift + label.font.pointSize) : edge
            } + 12
            let height = Self.canvas.height
            let width = Self.canvas.width
            if left < width {
                let solid = NSRect(x: left, y: height - bottom, width: width - left, height: bottom)
                background.setFill()
                solid.fill()
                if let shade = NSGradient(starting: background.withAlphaComponent(0), ending: background) {
                    shade.draw(in: NSRect(x: left - 44, y: solid.minY, width: 44, height: solid.height), angle: 0)
                    shade.draw(in: NSRect(x: left, y: solid.minY - 36, width: solid.width, height: 36), angle: 90)
                }
            }
            for (detail, reveal, shift) in details {
                drawLabel(detail, opacity: reveal, verticalOffset: shift, horizontalOffset: offset)
            }
            for heading in title.heading { drawLabel(heading, horizontalOffset: offset) }
        }

        let canvasTravel = Self.canvas.height + 24
        func rollSpan(for travel: CGFloat) -> Double { 0.64 * travel / canvasTravel }

        func drawStack(_ layer: Layout, packed: CGFloat, offset: CGFloat, lift: CGFloat) {
            for ghost in layer.ghostLineNumbers.values {
                drawLabel(ghost, verticalOffset: offset)
            }
            drawLabel(layer.verse, opacity: 1 - 0.54 * packed, verticalOffset: offset + lift * packed)
        }

        func drawArrival(_ layer: Layout, progress: Double) {
            let lift = layer.openingLift ?? layer.verse.font.pointSize * 0.18
            let top = min(layer.verse.y + lift, layer.ghostLineNumbers.values.map(\.y).min() ?? .infinity)
            let travel = canvasTravel - top
            let start = 0.16
            let landing = min(0.84, start + rollSpan(for: travel))
            let offset = travel * (1 - Self.smooth(progress, start, landing))
            let packed = 1 - Self.smooth(progress, landing, 0.97)
            drawStack(layer, packed: packed, offset: offset, lift: lift)
            drawTitle(layer, slide: 1 - Self.smooth(progress, 0, 0.27),
                      reveal: Self.smooth(progress, 0.12, 0.40))
        }

        NSBezierPath(rect: NSRect(origin: .zero, size: Self.canvas)).addClip()
        if let arrivalProgress {
            drawArrival(outgoing, progress: arrivalProgress)
            return
        }
        if let incoming, let next, index != next,
           positions[index].poem != positions[next].poem || positions[next].line != positions[index].line + 1 {
            if progress >= 0.5 {
                drawArrival(incoming, progress: (progress - 0.5) * 2)
                return
            }
            let phase = progress * 2
            let lift = min(0, outgoing.closingShift ?? 0)
            let bottom = max(outgoing.verse.y + lift, outgoing.ghostLineNumbers.values.map(\.y).max() ?? 0)
            let travel = bottom + outgoing.verseHeight + 24
            let landing = 0.85
            let start = max(0.12, landing - rollSpan(for: travel))
            let offset = -travel * Self.smooth(phase, start, landing)
            let joinStart = start * (outgoing.closingShift == nil ? 0.68 : 0.72)
            let packed = Self.smooth(phase, joinStart, start)
            let foldEnd = outgoing.closingShift == nil ? start : joinStart
            drawAnnotations(outgoing, rolling: Self.smooth(phase, 0, foldEnd * 0.40),
                            growth: 1 - Self.smooth(phase, foldEnd * 0.40, foldEnd * 0.62),
                            packing: Self.smooth(phase, foldEnd * 0.62, foldEnd * 0.89),
                            sourcePacking: Self.smooth(phase, foldEnd * 0.81, foldEnd), offset: offset + lift * packed)
            drawStack(outgoing, packed: packed, offset: offset, lift: lift)
            drawTitle(outgoing, slide: Self.smooth(phase, 0.65, 1), reveal: 1 - Self.smooth(phase, 0.54, 0.80))
            return
        }

        if let incoming, let next, index != next {
            let glide = Self.smooth(progress, 0.03, 0.97)
            let firstLine = min(outgoing.visibleLines.lowerBound, incoming.visibleLines.lowerBound)
            let lastLine = max(outgoing.visibleLines.upperBound, incoming.visibleLines.upperBound)
            var verseOffset: CGFloat = 0
            for line in firstLine...lastLine {
                let source = outgoing.label(at: line)
                let target = incoming.label(at: line)
                guard var label = source ?? target else { continue }
                let above = line <= outgoing.lineNumber
                let start = source?.y ?? outgoing.shadowY(for: line, above: above)
                let end = target?.y ?? incoming.shadowY(for: line, above: above)
                label.y = start + (end - start) * glide
                let opacity = source?.opacity ?? 0
                label.opacity = opacity + ((target?.opacity ?? 0) - opacity) * glide
                if line == outgoing.lineNumber { verseOffset = label.y - outgoing.verse.y }
                drawLabel(label)
            }
            if progress < 0.24 {
                drawAnnotations(outgoing, rolling: Self.smooth(progress, 0, 0.20),
                                growth: 1 - Self.smooth(progress, 0.08, 0.24),
                                packing: Self.smooth(progress, 0, 0.24), offset: verseOffset)
            }
        } else {
            for ghost in outgoing.ghostLineNumbers.values { drawLabel(ghost) }
            drawLabel(outgoing.verse)
            drawAnnotations(outgoing, rolling: 0, growth: 1, packing: 0, reveal: revealing)
        }
        drawTitle(outgoing)
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(range.upperBound, max(range.lowerBound, self)) }
}
