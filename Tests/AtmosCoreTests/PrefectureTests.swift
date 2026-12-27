import Foundation
import Testing

@testable import AtmosCore

struct PrefectureTests {
    @Test func 全都道府県の地点と日の入りと切替時刻が設計書に一致する() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let document = try String(
            contentsOf: root.appending(path: "docs/design/auto-video-background/prefectures.md"), encoding: .utf8)
        let places = try table("地点の対照表", in: document, columns: 7)
        let sunsets = try table("月ごとの日の入り", in: document, columns: 13)
        let evenings = try table("夕方の切替時刻", in: document, columns: 13)

        try #require(Prefecture.all.count == 47)
        for (index, prefecture) in Prefecture.all.enumerated() {
            let place = places[index]
            let sunset = sunsets[index]
            let evening = evenings[index]
            let number = index + 1
            #expect(place[0] == String(number))
            #expect(prefecture.code == String(format: "%02d", number))
            #expect(prefecture.name == place[1])
            #expect(prefecture.city == place[2])
            #expect(prefecture.latitude == (number == 13 ? "35.7" : place[3]))
            #expect(prefecture.longitude == (number == 13 ? "139.8" : place[4]))
            #expect(prefecture.jmaAreaCode == place[5])
            #expect(prefecture.name == sunset[0])
            #expect(prefecture.name == evening[0])
            let sunsetMinutes = try sunset.dropFirst().map(minutes)
            #expect(prefecture.sunsetMinutes == sunsetMinutes, "\(prefecture.name)")

            for month in 1...12 {
                let at = date("12:00:00", month: String(format: "%02d", month))
                let times = SwitchTime.automatic(at: at, in: prefecture)
                let expectedEvening = try minutes(evening[month])
                let location = "\(prefecture.name) \(month) 月"
                #expect(times.day == 5 * 60 + 55, "\(location)")
                #expect(times.evening == expectedEvening, "\(location)")
                #expect(times.night == expectedEvening + 90, "\(location)")
            }
        }
    }

    @Test(arguments: [
        ("01", "2026-02-01", "16:25:00", "17:55:00"),
        ("12", "2027-01-01", "15:55:00", "17:25:00"),
    ])
    func 月末と年末の翌日はその月の切替時刻を使う(month: String, tomorrow: String, evening: String, night: String) throws {
        let aomori = try #require(Prefecture.all.first { $0.code == "02" })
        let at = date("23:55:00", day: "31", month: month)
        let boundaries = SwitchTime.boundaries(after: at) { SwitchTime.automatic(at: $0, in: aomori) }
        let formatter = ISO8601DateFormatter()
        let expected = try ["05:55:00", evening, night].map { time in
            try #require(formatter.date(from: "\(tomorrow)T\(time)+09:00"))
        }
        #expect(boundaries == expected)
    }

    @Test func 天気の取得先に都道府県の座標と地域コードを使う() throws {
        let hokkaido = try #require(Prefecture.all.first)
        #expect(WeatherClient.openMeteoURL(for: .tokyo).absoluteString
            == "https://api.open-meteo.com/v1/forecast?latitude=35.7&longitude=139.8&current=weather_code")
        #expect(WeatherClient.jmaURL(for: .tokyo).absoluteString
            == "https://www.jma.go.jp/bosai/jmatile/data/wdist/VPFD/130010.json")
        #expect(WeatherClient.openMeteoURL(for: hokkaido).absoluteString
            == "https://api.open-meteo.com/v1/forecast?latitude=43.0667&longitude=141.35&current=weather_code")
        #expect(WeatherClient.jmaURL(for: hokkaido).absoluteString
            == "https://www.jma.go.jp/bosai/jmatile/data/wdist/VPFD/016010.json")
    }

    private func table(_ heading: String, in document: String, columns: Int) throws -> [[String]] {
        let section = try #require(document.components(separatedBy: "\n## ").first { $0.hasPrefix(heading + "\n") })
        let rows = section.split(separator: "\n").filter { $0.hasPrefix("|") }.dropFirst(2).map { row in
            row.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        try #require(rows.count == 47, "\(heading)")
        try #require(rows.allSatisfy { $0.count == columns }, "\(heading)")
        return rows
    }

    private func minutes(_ time: String) throws -> Int {
        let parts = time.split(separator: ":")
        try #require(parts.count == 2)
        let hour = try #require(Int(parts[0]))
        let minute = try #require(Int(parts[1]))
        return hour * 60 + minute
    }
}
