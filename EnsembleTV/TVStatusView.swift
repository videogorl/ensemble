import EnsembleCore
import EnsembleUI
import SwiftUI
import TVServices

/// Minimal first screen: proves the shared stack runs on tvOS. Real UI replaces it in the browse steps.
struct TVStatusView: View {
    let container: DependencyContainer

    @State private var status = TVStatus()
    @State private var isSigningIn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Ensemble")
                .font(.largeTitle.bold())
            row("Version", status.version)
            row("Data directory", status.dataDirectory)
            row("Plex account", status.plexSignedIn ? "Signed in" : "Not signed in")
            row("Library", status.libraryCounts)
            row("Profile storage", status.profileHint)
            if status.plexSignedIn {
                Button("Sign Out of Plex") { signOut() }
                    .accessibilityIdentifier("tv.status.signOut")
            } else {
                Button("Sign In to Plex") { isSigningIn = true }
                    .accessibilityIdentifier("tv.status.signIn")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(80)
        .task { status = await TVStatus.load(from: container) }
        .fullScreenCover(isPresented: $isSigningIn) {
            AddPlexAccountView(embedded: true, dependencies: container) {
                isSigningIn = false
                Task { status = await TVStatus.load(from: container) }
            }
            .environment(container)
            .background(Color.black.ignoresSafeArea())
        }
    }

    private func signOut() {
        for account in container.accountManager.plexAccounts {
            container.accountManager.removePlexAccount(id: account.id)
        }
        Task { status = await TVStatus.load(from: container) }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title3).lineLimit(2).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tv.status.\(title)")
    }
}

struct TVStatus {
    var version = "–"
    var dataDirectory = "–"
    var plexSignedIn = false
    var libraryCounts = "–"
    var profileHint = "–"

    @MainActor
    static func load(from container: DependencyContainer) async -> TVStatus {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"

        await container.accountManager.loadAccountsAsync()
        let repository = container.libraryRepository
        let tracks = (try? await repository.countTracks(sourceCompositeKeys: nil)) ?? 0
        let albums = (try? await repository.countAlbums(sourceCompositeKeys: nil)) ?? 0
        let artists = (try? await repository.countArtists(sourceCompositeKeys: nil)) ?? 0

        let storeURL = CoreDataStack.shared.persistentContainer.persistentStoreDescriptions.first?.url
        let status = TVStatus(
            version: "\(short) (\(build))",
            dataDirectory: storeURL?.deletingLastPathComponent().path ?? "Unavailable",
            plexSignedIn: !container.accountManager.plexAccounts.isEmpty,
            libraryCounts: "\(tracks) tracks, \(albums) albums, \(artists) artists",
            profileHint: TVUserManager().shouldStorePreferencesForCurrentUser
                ? "Per-profile data is on" : "Per-profile data is off"
        )
        TVRoot.logger.info("Status screen: store directory \(status.dataDirectory, privacy: .public), plex signed in \(status.plexSignedIn), \(status.libraryCounts, privacy: .public)")
        return status
    }
}
