import EnsembleDomain
import EnsembleRules

#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

private struct Request: Decodable {
    let locale: String
    let albums: [Album]?
    let tracks: [Track]?
    let hiddenMutations: Data?
}

private struct AlbumRow: Encodable {
    let id: String
    let title: String
    let artist: String?
    let copies: [String]

    init(_ album: DisplayAlbum) {
        id = album.id
        title = album.title
        artist = album.artistName
        copies = album.albums.map(\.sourceScopedID)
    }
}

private struct Response: Encodable {
    var albums: [AlbumRow]?
    var trackIDs: [String]?
    var mutationCount: Int?
    var error: String?
}

private func run(_ input: Data) throws -> (result: Response, mergeMs: Double?) {
    let decoder = JSONDecoder()
    let request = try decoder.decode(Request.self, from: input)
    return try EnsembleText.$localeIdentifier.withValue(request.locale) {
        if let data = request.hiddenMutations {
            let count = try decoder.decode([HiddenMediaMutation].self, from: data).count
            return (Response(mutationCount: count), nil)
        }
        let preferences = EnsembleMergingPreferences(mergeAlbums: true, mergeTracks: true)
        let start = ContinuousClock.now
        let albums = MergingProjection.albums(request.albums ?? [], preferences: preferences)
        let tracks = MergingProjection.tracks(request.tracks ?? [], preferences: preferences)
        let elapsed = start.duration(to: .now).components
        let ms = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        return (Response(albums: albums.map(AlbumRow.init), trackIDs: tracks.map(\.sourceScopedID)), ms)
    }
}

private func encode(_ response: Response) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(response)
}

#if os(WASI)
@_cdecl("probe_alloc")
func probeAllocate(_ count: Int) -> UnsafeMutableRawPointer? {
    malloc(count)
}

@_cdecl("probe_free")
func probeFree(_ pointer: UnsafeMutableRawPointer) {
    free(pointer)
}

@_cdecl("probe_run")
func probeRun(
    _ pointer: UnsafeRawPointer,
    _ count: Int,
    _ outputInfo: UnsafeMutableRawPointer
) -> UnsafeMutableRawPointer? {
    let result: Data
    do {
        let (response, mergeMs) = try run(Data(bytes: pointer, count: count))
        outputInfo.storeBytes(of: mergeMs ?? 0, toByteOffset: 8, as: Double.self)
        result = try encode(response)
    } catch {
        result = (try? JSONEncoder().encode(Response(error: String(describing: error)))) ?? Data()
    }

    outputInfo.storeBytes(of: result.count, as: Int.self)
    guard let output = malloc(result.count) else { return nil }
    result.copyBytes(to: output.assumingMemoryBound(to: UInt8.self), count: result.count)
    return output
}
#else
let input = FileHandle.standardInput.readDataToEndOfFile()
FileHandle.standardOutput.write(try encode(run(input).result))
#endif
