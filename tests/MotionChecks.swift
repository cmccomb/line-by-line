import AppKit

// From the repository root:
// xcrun swiftc -O PoemScene.swift tests/MotionChecks.swift -o /tmp/line-by-line-motion-checks
// /tmp/line-by-line-motion-checks
@main
enum MotionChecks {
    static let bounds = NSRect(x: 0, y: 0, width: 800, height: 450)

    static func frame(_ scene: PoemScene, _ index: Int, next: Int? = nil, progress: Double = 0,
                      arrival: Double? = nil, reveal: Double? = nil, alternate: Bool = false,
                      visibility: AnnotationOptions) -> Data {
        autoreleasepool {
            let width = Int(bounds.width)
            let height = Int(bounds.height)
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 4 * width, bitsPerPixel: 32)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
            NSColor.black.setFill()
            bounds.fill()
            scene.draw(in: bounds, text: .white, index: index, alternate: alternate, next: next,
                       nextAlternate: alternate, progress: progress, visibility: visibility,
                       arrivalProgress: arrival, revealing: reveal)
            NSGraphicsContext.restoreGraphicsState()
            return Data(bytes: image.bitmapData!, count: image.bytesPerRow * height)
        }
    }

    static func main() throws {
        struct Example: Decodable { let lines: [Line] }
        struct Line: Decodable { let text: String }
        let file = URL(fileURLWithPath: "example-poems.json")
        let examples = try JSONDecoder().decode([Example].self, from: Data(contentsOf: file))
        let scene = PoemScene(file: file)!
        let plain = AnnotationOptions(definitions: false, context: false, scansion: false, partsOfSpeech: false)
        let firstHaiku = examples[0].lines.count
        for visibility in [AnnotationOptions(), plain] {
            for alternate in [false, true] {
                // Include poem boundaries in both directions as well as adjacent English and Japanese lines.
                for (from, to) in [(0, 1), (firstHaiku - 1, firstHaiku), (firstHaiku, firstHaiku + 1),
                                   (scene.count - 1, 0)] {
                    let start = frame(scene, from, alternate: alternate, visibility: visibility)
                    let end = frame(scene, to, reveal: 0, alternate: alternate, visibility: visibility)
                    precondition(start == frame(scene, from, next: to, progress: 0,
                                                alternate: alternate, visibility: visibility), "Departure changed the held frame")
                    precondition(end == frame(scene, from, next: to, progress: 1,
                                              alternate: alternate, visibility: visibility), "Arrival jumped before the reading reveal")
                }
            }
        }
        precondition(frame(scene, firstHaiku, arrival: 1, visibility: plain)
                     == frame(scene, firstHaiku, reveal: 0, visibility: plain), "Opening ended on a different layout")

        // With the annotations hidden, only the moving verse can change these samples.
        var previous = frame(scene, 2, next: 3, progress: 0.08, visibility: plain)
        for tick in 2...9 {
            let sample = frame(scene, 2, next: 3, progress: Double(tick) / 10, visibility: plain)
            precondition(previous != sample, "Verse stalled at sample \(tick)")
            previous = sample
        }
        print("Poem and line endpoints, opening, annotation variants and continuous verse motion passed.")
    }
}
