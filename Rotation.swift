import Foundation

struct PoemIdentity: Decodable, Equatable {
    let id: String
    let title: String
    let author: String
    let authorID: String
    let defaultRotation: Bool?
    let themes: [String: Double]?
}

struct RotationSignal {
    let theme: String
    let share: Double
}

struct RecentPoems {
    private(set) var ids: [String] = []

    init(_ ids: [String] = []) { self.ids = Array(ids.prefix(12)) }

    mutating func record(_ id: String) {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
        ids = Array(ids.prefix(12))
    }
}

enum PoemRotation {
    static func weights(catalog: [PoemIdentity], eligible: [Int], history: RecentPoems,
                        signals: [RotationSignal]) -> [Double] {
        let authorsByID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0.authorID) })
        let recentAuthors = Set(history.ids.prefix(3).compactMap { authorsByID[$0] })
        let ranks = Dictionary(zip(history.ids, history.ids.indices), uniquingKeysWith: { first, _ in first })
        var weights = eligible.map { index -> Double in
            let poem = catalog[index]
            let novelty = ranks[poem.id].map { 0.05 + 0.065 * Double($0) } ?? 1
            return novelty * (recentAuthors.contains(poem.authorID) ? 0.60 : 1)
        }

        for signal in signals {
            let scores = eligible.map { index in
                min(1, max(0, catalog[index].themes?[signal.theme] ?? 0))
            }
            let matches = scores.indices.filter { scores[$0] > 0 }
            guard !matches.isEmpty else { continue }
            let distinctAuthors = Set(matches.map { catalog[eligible[$0]].authorID }).count
            // A small pool can get a lift without turning one title into a frequent repeat.
            let capacity = min(0.48, 0.045 * Double(matches.count) + 0.025 * Double(distinctAuthors))
            let target = min(signal.share, capacity)
            let matchingWeight = matches.reduce(0.0) { $0 + weights[$1] }
            let liftableWeight = matches.reduce(0.0) { $0 + weights[$1] * scores[$1] }
            let needed = target * weights.reduce(0, +) - matchingWeight
            guard needed > 0, liftableWeight > 0 else { continue }
            let boost = needed / ((1 - target) * liftableWeight)
            for index in matches { weights[index] *= 1 + boost * scores[index] }
        }
        return weights
    }

    static func draw(eligible: [Int], weights: [Double], fraction: Double) -> Int? {
        var remaining = fraction * weights.reduce(0, +)
        for (index, weight) in zip(eligible, weights) {
            remaining -= weight
            if remaining < 0 { return index }
        }
        return eligible.last
    }
}

enum RotationCalendar {
    // U.S. civic holidays, Western Easter, and region-specific dates for movable festivals.
    static func signals(at date: Date, zone: TimeZone = .current) -> [RotationSignal] {
        var civil = Calendar(identifier: .gregorian)
        civil.timeZone = zone
        let parts = civil.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = parts.year!
        let start = civil.startOfDay(for: date)
        let hour = Double(parts.hour!) + Double(parts.minute!) / 60
        var signals: [RotationSignal] = []
        func add(_ theme: String, _ share: Double) {
            if share > 0 { signals.append(RotationSignal(theme: theme, share: share)) }
        }
        func civilDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
            civil.date(from: DateComponents(year: year, month: month, day: day))!
        }
        func distance(from reference: Date) -> Int {
            civil.dateComponents([.day], from: start, to: reference).day!
        }
        func window(_ theme: String, distance d: Int, before: Int, after: Int, peak: Double) {
            guard d <= before, d >= -after else { return }
            let edge = d >= 0 ? before : after
            add(theme, peak * (1 - 0.75 * Double(abs(d)) / Double(edge + 1)))
        }
        func fixed(_ theme: String, _ month: Int, _ day: Int, before: Int, after: Int, peak: Double = 0.40) {
            let offsets = (year - 1...year + 1).map { distance(from: civilDate($0, month, day)) }
            let nearest = offsets.min { abs($0) < abs($1) }!
            window(theme, distance: nearest, before: before, after: after, peak: peak)
        }
        func weekday(_ weekday: Int, in month: Int, ordinal: Int) -> Date {
            let day = ordinal < 0 ? civil.range(of: .day, in: .month, for: civilDate(year, month, 1))!.count : 1
            let anchor = civilDate(year, month, day)
            let actual = civil.component(.weekday, from: anchor)
            let delta = ordinal < 0 ? -((actual - weekday + 7) % 7)
                : (weekday - actual + 7) % 7 + (ordinal - 1) * 7
            return civilDate(year, month, day + delta)
        }

        let dayparts = [("morning", 7.5, 5.0), ("midday", 12.5, 3.5), ("evening", 18.5, 4.5), ("night", 0.0, 7.0)]
        let daypartScores = dayparts.map { theme, center, width in
            let delta = abs(hour - center)
            return (theme, max(0, 1 - min(delta, 24 - delta) / width))
        }
        for (theme, score) in daypartScores.sorted(by: { $0.1 < $1.1 }) { add(theme, 0.24 * score) }
        let seasons = ["winter", "spring", "summer", "autumn"]
        let season = (parts.month! % 12) / 3
        add(seasons[season], 0.13)

        let daypartAndSeasonCount = signals.count
        fixed("new-year", 1, 1, before: 3, after: 2)
        fixed("valentines", 2, 14, before: 2, after: 1)
        window("memorial", distance: distance(from: weekday(2, in: 5, ordinal: -1)), before: 2, after: 0, peak: 0.30)
        fixed("independence", 7, 4, before: 2, after: 1)
        fixed("halloween", 10, 31, before: 9, after: 1, peak: 0.46)
        window("thanksgiving", distance: distance(from: weekday(5, in: 11, ordinal: 4)), before: 4, after: 1, peak: 0.40)
        fixed("christmas", 12, 25, before: 12, after: 2)
        let (easterMonth, easterDay) = westernEaster(year)
        let easter = distance(from: civilDate(year, easterMonth, easterDay))
        window("easter", distance: easter, before: 6, after: 2, peak: 0.40)
        window("good-friday", distance: easter - 2, before: 1, after: 0, peak: 0.37)

        // A local-evening ramp makes the first draw possible on the eve of an observance.
        func religious(_ theme: String, calendar identifier: Calendar.Identifier,
                       month: Int, day: Int, days: Int, peak: Double) {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = zone
            let before = identifier == .islamicUmmAlQura ? 1 : 0
            for offset in -before...(days + before) {
                let anchor = civil.date(byAdding: .day, value: -offset, to: start)!
                let religiousDate = calendar.dateComponents([.month, .day], from: anchor)
                guard religiousDate.month == month, religiousDate.day == day else { continue }
                if offset < 0 {
                    if hour >= 18 { add(theme, peak * 0.65) }
                } else if offset < days {
                    add(theme, offset == 0 ? peak : peak * 0.76)
                } else if before > 0, offset == days {
                    add(theme, peak * 0.48)
                }
                break
            }
            if before == 0, hour >= 18 {
                let tomorrow = civil.date(byAdding: .day, value: 1, to: start)!
                let next = calendar.dateComponents([.month, .day], from: tomorrow)
                if next.month == month && next.day == day { add(theme, peak * 0.65) }
            }
        }
        religious("rosh-hashanah", calendar: .hebrew, month: 1, day: 1, days: 2, peak: 0.38)
        religious("yom-kippur", calendar: .hebrew, month: 1, day: 10, days: 1, peak: 0.38)
        religious("sukkot", calendar: .hebrew, month: 1, day: 15, days: 7, peak: 0.36)
        religious("hanukkah", calendar: .hebrew, month: 3, day: 25, days: 8, peak: 0.37)
        religious("passover", calendar: .hebrew, month: 8, day: 15, days: 8, peak: 0.39)
        // Ramadan ends when Shawwal starts, including in a 29-day Ramadan.
        var islamic = Calendar(identifier: .islamicUmmAlQura)
        islamic.timeZone = zone
        if islamic.component(.month, from: date) == 9 { add("ramadan", 0.24) }
        religious("eid-fitr", calendar: .islamicUmmAlQura, month: 10, day: 1, days: 3, peak: 0.43)
        religious("eid-adha", calendar: .islamicUmmAlQura, month: 12, day: 10, days: 4, peak: 0.43)

        if let events = solarEvents[year] {
            var utc = civil
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let themes = ["spring-equinox", "summer-solstice", "autumn-equinox", "winter-solstice"]
            for (index, event) in events.enumerated() {
                let instant = utc.date(from: DateComponents(year: year, month: 3 * (index + 1),
                    day: event / 10000, hour: event / 100 % 100, minute: event % 100))!
                window(themes[index], distance: distance(from: civil.startOfDay(for: instant)),
                       before: 2, after: 1, peak: 0.36)
            }
        }
        fixed("bodhi-day", 12, 8, before: 1, after: 1, peak: 0.35)
        for (theme, dates) in festivalDates {
            if let code = dates[year] {
                window(theme, distance: distance(from: civilDate(year, code / 100, code % 100)),
                       before: theme == "diwali" ? 4 : 2, after: theme == "navaratri" ? 8 : 1, peak: 0.40)
            }
        }
        // Apply the strongest holiday last, while retaining all overlapping signals.
        return Array(signals.prefix(daypartAndSeasonCount)) +
            signals.dropFirst(daypartAndSeasonCount).sorted {
                ($0.share, $0.theme) < ($1.share, $1.theme)
            }
    }

    private static func westernEaster(_ year: Int) -> (Int, Int) {
        let a = year % 19
        let b = year / 100
        let c = year % 100
        let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30
        let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let value = h + l - 7 * m + 114
        return (value / 31, value % 31 + 1)
    }

    // JPL DE421 via Skyfield. Each row gives March, June, September and December as DDHHmm UTC.
    private static let solarEvents: [Int: [Int]] = [
        2025: [200901, 210242, 221819, 211503],
        2026: [201446, 210825, 230005, 212050],
        2027: [202025, 211411, 230602, 220242],
        2028: [200217, 202002, 221145, 210820],
        2029: [200802, 210148, 221739, 211414],
        2030: [201352, 210731, 222327, 212010],
        2031: [201941, 211317, 230515, 220156],
        2032: [200122, 201909, 221111, 210756],
        2033: [200723, 210101, 221652, 211346],
        2034: [201318, 210644, 222240, 211934],
        2035: [201903, 211233, 230439, 220131],
        2036: [200103, 201832, 221023, 210713],
        2037: [200650, 210022, 221613, 211308],
        2038: [201241, 210609, 222202, 211902],
        2039: [201832, 211157, 230350, 220041],
        2040: [200012, 201746, 220945, 210633],
        2041: [200607, 202336, 221527, 211218],
        2042: [201153, 210516, 222112, 211804],
        2043: [201728, 211058, 230307, 220001],
        2044: [192321, 201651, 220848, 210544],
        2045: [200508, 202234, 221433, 211135],
        2046: [201058, 210415, 222022, 211729],
        2047: [201653, 211004, 230208, 212307],
        2048: [192234, 201554, 220801, 210502],
        2049: [200429, 202147, 221343, 211052],
    ]

    // Buddhist dates follow USC Religious & Spiritual Life's published observance calendar.
    // Hindu dates use the New York panchang, with a window that includes both Janmashtami dates.
    private static let festivalDates: [String: [Int: Int]] = [
        "magha-puja": [2027: 221, 2028: 210, 2029: 227],
        "vesak": [2027: 520, 2028: 508, 2029: 527],
        "asalha-puja": [2027: 719, 2028: 706, 2029: 711],
        "shivaratri": [2026: 215, 2027: 306, 2028: 222, 2029: 211, 2030: 302],
        "holi": [2026: 303, 2027: 322, 2028: 311, 2029: 228, 2030: 319],
        "janmashtami": [2026: 903, 2027: 824, 2028: 812, 2029: 831, 2030: 820],
        "navaratri": [2026: 1011, 2027: 930, 2028: 919, 2029: 1008, 2030: 927],
        "dussehra": [2026: 1020, 2027: 1009, 2028: 927, 2029: 1016, 2030: 1005],
        "diwali": [2026: 1108, 2027: 1028, 2028: 1017, 2029: 1105, 2030: 1025],
    ]
}
