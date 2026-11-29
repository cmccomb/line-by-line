import Foundation

@main
enum RotationChecks {
    static func main() throws {
        let eastern = TimeZone(identifier: "America/New_York")!
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        let utc = TimeZone(secondsFromGMT: 0)!
        let iso = ISO8601DateFormatter()
        func share(_ theme: String, _ date: String, zone: TimeZone = eastern) -> Double {
            RotationCalendar.signals(at: iso.date(from: date)!, zone: zone)
                .filter { $0.theme == theme }.reduce(0) { $0 + $1.share }
        }
        let fixtures = [
            ("new-year", "2026-12-31T17:00:00Z"),
            ("valentines", "2027-02-14T17:00:00Z"),
            ("memorial", "2027-05-31T16:00:00Z"),
            ("independence", "2027-07-04T16:00:00Z"),
            ("halloween", "2027-10-31T23:00:00Z"),
            ("thanksgiving", "2026-11-26T17:00:00Z"),
            ("christmas", "2026-12-25T17:00:00Z"),
            ("easter", "2027-03-28T16:00:00Z"),
            ("good-friday", "2027-03-26T16:00:00Z"),
            ("rosh-hashanah", "2026-09-12T16:00:00Z"),
            ("yom-kippur", "2026-09-21T16:00:00Z"),
            ("sukkot", "2026-09-26T16:00:00Z"),
            ("hanukkah", "2026-12-05T17:00:00Z"),
            ("passover", "2027-04-22T16:00:00Z"),
            ("ramadan", "2027-02-15T17:00:00Z"),
            ("eid-fitr", "2027-03-10T17:00:00Z"),
            ("eid-adha", "2027-05-17T16:00:00Z"),
            ("shivaratri", "2027-03-06T17:00:00Z"),
            ("holi", "2027-03-22T16:00:00Z"),
            ("janmashtami", "2027-08-25T16:00:00Z"),
            ("navaratri", "2027-10-03T16:00:00Z"),
            ("dussehra", "2027-10-09T16:00:00Z"),
            ("diwali", "2027-10-28T16:00:00Z"),
            ("magha-puja", "2027-02-21T17:00:00Z"),
            ("vesak", "2027-05-20T16:00:00Z"),
            ("asalha-puja", "2027-07-19T16:00:00Z"),
            ("bodhi-day", "2026-12-08T17:00:00Z"),
            ("spring-equinox", "2027-03-20T16:00:00Z"),
            ("summer-solstice", "2027-06-21T16:00:00Z"),
            ("autumn-equinox", "2026-09-22T16:00:00Z"),
            ("winter-solstice", "2026-12-21T17:00:00Z"),
            ("morning", "2027-06-02T11:30:00Z"),
            ("midday", "2027-06-02T16:30:00Z"),
            ("evening", "2027-06-02T22:30:00Z"),
            ("night", "2027-06-02T04:00:00Z"),
            ("spring", "2027-03-12T17:00:00Z"),
            ("summer", "2027-06-02T16:00:00Z"),
            ("autumn", "2027-10-01T16:00:00Z"),
            ("winter", "2027-01-10T17:00:00Z"),
        ]
        for (theme, date) in fixtures {
            precondition(share(theme, date) > 0, "No \(theme) signal on \(date)")
        }
        precondition(share("halloween", "2027-10-31T23:00:00Z") > share("halloween", "2027-10-25T23:00:00Z"))
        precondition(share("halloween", "2027-10-14T23:00:00Z") == 0)
        precondition(share("hanukkah", "2026-12-04T22:00:00Z") == 0)
        precondition(share("hanukkah", "2026-12-04T23:15:00Z") > 0)
        precondition(share("autumn-equinox", "2026-09-22T18:00:00Z") > share("autumn-equinox", "2026-09-23T18:00:00Z"))
        precondition(share("autumn-equinox", "2026-09-22T18:00:00Z", zone: utc) < share("autumn-equinox", "2026-09-23T18:00:00Z", zone: utc))
        precondition(share("winter-solstice", "2027-12-21T20:00:00Z", zone: pacific) > share("winter-solstice", "2027-12-22T20:00:00Z", zone: pacific))

        let fixture = (0..<40).map { n in
            PoemIdentity(id: "\(n)", title: "Title \(n)", author: "Author \(n / 2)",
                         authorID: "\(n / 2)", defaultRotation: true,
                         themes: n < 5 ? ["match": n == 0 ? 0.25 : 1] : nil)
        }
        let eligible = Array(fixture.indices)
        let signals = [RotationSignal(theme: "match", share: 0.25)]
        let boosted = PoemRotation.weights(catalog: fixture, eligible: eligible, history: RecentPoems(), signals: signals)
        precondition(abs(boosted.prefix(5).reduce(0, +) / boosted.reduce(0, +) - 0.25) < 0.000_000_1)
        precondition(boosted[0] > 1 && boosted[0] < boosted[1] && boosted[5] == 1)
        let recent = PoemRotation.weights(catalog: fixture, eligible: [4, 5, 6], history: RecentPoems(["4"]), signals: [])
        precondition(recent[0] < recent[1] && recent[1] < recent[2])
        precondition(PoemRotation.draw(eligible: [3, 7], weights: [1, 3], fraction: 0) == 3)
        precondition(PoemRotation.draw(eligible: [3, 7], weights: [1, 3], fraction: 0.5) == 7)
        precondition(PoemRotation.draw(eligible: [7], weights: [1], fraction: 0.99) == 7)
        precondition(PoemRotation.draw(eligible: [], weights: [], fraction: 0) == nil)
        print("Checked \(fixtures.count) observed signals, local date boundaries, recency, filters and weighted draw.")

        guard let file = CommandLine.arguments.dropFirst().first else { return }
        struct Catalog: Decodable { let poems: [PoemIdentity] }
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: URL(fileURLWithPath: file))).poems
        let candidates = catalog.indices.filter { catalog[$0].defaultRotation != false }
        for (theme, date) in fixtures {
            let date = iso.date(from: date)!
            let weights = PoemRotation.weights(catalog: catalog, eligible: candidates, history: RecentPoems(),
                                               signals: RotationCalendar.signals(at: date, zone: eastern))
            let matched = candidates.indices.filter { (catalog[candidates[$0]].themes?[theme] ?? 0) > 0 }
            precondition(matched.count >= 2, "\(theme) is under-covered")
            let percent = matched.reduce(0.0) { $0 + weights[$1] } / weights.reduce(0, +) * 100
            print(String(format: "%@\t%d\t%.2f%%", theme, matched.count, percent))
        }
    }
}
