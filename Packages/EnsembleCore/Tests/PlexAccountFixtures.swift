@testable import EnsembleCore

@MainActor
func makeTwoPlexAccountManager() -> AccountManager {
    let manager = AccountManager(keychain: TestKeychain())
    manager.addPlexAccount(
        PlexAccountConfig(
            id: "subscriber",
            email: "felicity@nysics.com",
            authToken: "subscriber-token",
            servers: [
                PlexServerConfig(
                    id: "server",
                    name: "Subscriber Server",
                    url: "http://127.0.0.1:32400",
                    token: "server-token",
                    libraries: [
                        PlexLibraryConfig(id: "3", key: "3", title: "Music", isEnabled: true, allowSync: true)
                    ]
                )
            ]
        ))
    manager.addPlexAccount(
        PlexAccountConfig(
            id: "free",
            email: "felicity+test@nysics.com",
            authToken: "free-token",
            servers: [
                PlexServerConfig(
                    id: "server",
                    name: "Free Server",
                    url: "http://127.0.0.1:32400",
                    token: "server-token",
                    libraries: [
                        PlexLibraryConfig(id: "3", key: "3", title: "Music", isEnabled: true, allowSync: true),
                        PlexLibraryConfig(id: "1", key: "1", title: "Music+Test", isEnabled: true, allowSync: true),
                    ]
                )
            ]
        ))
    return manager
}
