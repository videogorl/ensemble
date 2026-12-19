import Foundation

extension PlexAPIClient {
    /// One page of the server's play history for a library section, oldest first.
    /// - Parameters:
    ///   - accountID: Restricts the rows to one server account; nil leaves it to the token.
    ///   - viewedAtOnOrAfter: Only plays at or after this time.
    /// A container that disagrees with itself about size, offset or total throws, so a
    /// caller never treats a partial answer as complete.
    public func getPlayHistoryPage(
        sectionKey: String,
        accountID: Int?,
        viewedAtOnOrAfter: Date?,
        offset: Int,
        limit: Int
    ) async throws -> PlexHistoryPage {
        var query = [
            "sort": "viewedAt:asc",
            "librarySectionID": sectionKey,
            "X-Plex-Container-Start": String(offset),
            "X-Plex-Container-Size": String(limit)
        ]
        if let accountID { query["accountID"] = String(accountID) }
        // Plex reads `viewedAt>=<seconds>`; the client appends the `=`.
        if let viewedAtOnOrAfter { query["viewedAt>"] = String(Int(viewedAtOnOrAfter.timeIntervalSince1970)) }

        let data = try await serverRequest(path: "/status/sessions/history/all", query: query)
        let container = try JSONDecoder().decode(PlexMediaContainer<PlexHistoryItem>.self, from: data).mediaContainer
        let items = container.items
        guard container.size == items.count,
              let totalSize = container.totalSize,
              container.offset == nil || container.offset == offset,
              offset + items.count <= totalSize else {
            throw PlexAPIError.invalidResponse
        }
        return PlexHistoryPage(items: items, offset: offset, totalSize: totalSize)
    }

    /// The devices the server knows, to name the `deviceID` of history rows. A shared user's token
    /// may be refused; callers treat that as "no device names".
    public func getDevices() async throws -> [PlexServerDevice] {
        struct Devices: Decodable {
            struct Container: Decodable {
                let device: [PlexServerDevice]?
                enum CodingKeys: String, CodingKey { case device = "Device" }
            }
            let mediaContainer: Container
            enum CodingKeys: String, CodingKey { case mediaContainer = "MediaContainer" }
        }
        let data = try await serverRequest(path: "/devices")
        return try JSONDecoder().decode(Devices.self, from: data).mediaContainer.device ?? []
    }
}
