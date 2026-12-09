import EnsembleCloud
import XCTest

@testable import EnsembleCore

final class PlaylistSectionTests: XCTestCase {
    func testSectionsFollowGroupingAndKeepSortedOrder() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15)))
        func daysAgo(_ days: Int) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }

        let shared = try XCTUnwrap(
            Playlist(
                cloudPlaylist: JSONDecoder().decode(
                    CloudPlaylistSummary.self,
                    from: Data(
                        #"{"zoneName":"\#(CloudPlaylistRecord.zoneName(for: UUID()))","title":"Road Trip","itemCount":2,"isNewerSchema":false}"#
                            .utf8)
                )))
        let rows: [DisplayPlaylist] = [
            .single(
                Playlist(
                    id: "p1", key: "/p1", title: "Plex Recent", dateAdded: daysAgo(0),
                    dateModified: daysAgo(3), sourceCompositeKey: "plex:a:s:l")),
            .single(shared),
            .single(
                Playlist(
                    id: "am", key: "/am", title: "Apple", dateAdded: daysAgo(20),
                    lastPlayed: daysAgo(1), sourceCompositeKey: "appleMusic:a:d:l")),
            .single(
                Playlist(
                    id: "smart", key: "/smart", title: "Smart", isSmart: true, dateAdded: daysAgo(60),
                    sourceCompositeKey: "plex:a:s:l")),
            .merged(
                title: "Mix", isSmart: false,
                playlists: [
                    Playlist(
                        id: "m1", key: "/m1", title: "Mix", dateAdded: daysAgo(400), sourceCompositeKey: "plex:a:s:l"),
                    Playlist(id: "m2", key: "/m2", title: "Mix", sourceCompositeKey: "appleMusic:a:d:l"),
                ]),
            .single(
                Playlist(
                    id: "p2", key: "/p2", title: "Plex Old", dateAdded: daysAgo(5),
                    sourceCompositeKey: "plex:a:s:l")),
        ]

        let cases: [(PlaylistGrouping, [String], [[String]])] = [
            (.none, [""], [["Plex Recent", "Road Trip", "Apple", "Smart", "Mix", "Plex Old"]]),
            (
                .type, ["Shared Playlists", "Smart Playlists", "Playlists", "Apple Music"],
                [["Road Trip"], ["Smart"], ["Plex Recent", "Mix", "Plex Old"], ["Apple"]]
            ),
            (
                .dateAdded, ["Today", "Past 7 Days", "Past 30 Days", "October 2026", "November 2025", "No Date"],
                [["Plex Recent"], ["Plex Old"], ["Apple"], ["Smart"], ["Mix"], ["Road Trip"]]
            ),
            (
                .dateModified, ["Past 7 Days", "No Date"],
                [["Plex Recent"], ["Road Trip", "Apple", "Smart", "Mix", "Plex Old"]]
            ),
            (
                .lastPlayed, ["Past 7 Days", "No Date"],
                [["Apple"], ["Plex Recent", "Road Trip", "Smart", "Mix", "Plex Old"]]
            ),
        ]
        for (grouping, titles, members) in cases {
            let sections = DisplayPlaylist.sections(rows, by: grouping, now: now, calendar: calendar)
            XCTAssertEqual(sections.map { $0.title ?? "" }, titles, "\(grouping)")
            XCTAssertEqual(sections.map { $0.rows.map(\.title) }, members, "\(grouping)")
            XCTAssertEqual(Set(sections.map(\.id)).count, sections.count, "\(grouping)")
        }
        XCTAssertEqual(DisplayPlaylist.sections([], by: .type, now: now, calendar: calendar), [])
    }
}
