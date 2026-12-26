import { tracksByAlbum } from './trackOrder'
import type {
  AlbumPage, AlbumRow, AlbumSort, ArtistPage, ArtistRow, ArtistSort, GenreRow, HomeItem, ListQuery, MediaRating,
  PinTarget, PinnedItem, PlaylistPage, ResolvedPin, SearchResults, StatsEntry, StatsKind, TrackRow, TrackSort,
} from '../contract'
import { groupPins, pinIdentity } from './pins'
import { mediaRating, ratingFilter } from './ratings'
import type { PlaylistData, SavedLists, Section } from './cache'
import { canEditPlaylist, playlistItemID } from './playlistEdits'
import { serverPath, validScope } from './plex'
import type { PlexItem } from './plex'
import type { LibraryPreferences } from './preferences'
import { releaseFormat } from './releases'
import { sourceServerKey } from './source'
import type { Rules } from './wasm'
import { hiddenIdentity, sharedPage } from './shared'
import type { SharedPlaylist, SharedResolution, SharedSong } from './shared'

export interface Media {
  item: PlexItem
  releaseFormat?: AlbumRow['releaseFormat']
  source: string
  serverID: string
  serverKey: string
}

interface AlbumGroup {
  id: string
  copies: string[]
  art: string
  genres: string[]
  tracks: string[]
  addedAt?: number
  year?: number
}

interface ArtistGroup {
  id: string
  name: string
  copies: string[]
  art: string
}

interface Projection {
  albums: AlbumGroup[]
  artists: ArtistGroup[]
  tracks: string[][]
  playbackCopies?: string[][]
  genres: { id: string; name: string; key: string }[]
  sharedPlaylists?: Record<string, SharedResolution[]>
  playlistTracks: string[]
  playlists: string[]
  hiddenAlbums: string[]
  hiddenArtists: string[]
  hiddenTracks: string[]
  favorites: string[]
  dislikes: string[]
  dislikeRating: number
  folded: Record<string, string>
  trackRating: number
  noRating: number
}

const scope = (source: string, id: string) => source + '||' + id
const mediaID = (media: Media) => scope(media.source, media.item.ratingKey!)
const number = (value?: number, fallback = 0) => Number.isFinite(value) ? Math.trunc(value!) : fallback
const numericOrder = (a?: number, b?: number) =>
  (Number.isFinite(a) ? a! : 0) - (Number.isFinite(b) ? b! : 0)
const artwork = (media: Media, path?: string) => serverPath(path) ? JSON.stringify([media.serverKey, path]) : undefined
const file = (item: PlexItem) => item.Media?.[0]?.Part?.[0]?.file
const genres = (item: PlexItem) => item.Genre?.map(genre => genre.tag) ?? []
const albumArtist = (item: PlexItem) => item.parentTitle
const trackArtist = (item: PlexItem) => item.originalTitle ?? item.grandparentTitle
const date = (value?: number) => Number.isFinite(value) ? value! - 978307200 : undefined

function swiftMedia({ item, source }: Media) {
  return {
    id: item.ratingKey, key: item.key, sourceCompositeKey: source, thumbPath: item.thumb,
    dateAdded: date(item.addedAt), rating: number(item.userRating), genres: genres(item),
  }
}

function swiftTrack(media: Media, title: string, albumName: string) {
  const { item } = media
  return {
    ...swiftMedia(media), title, albumName,
    artistName: trackArtist(item), albumArtistName: item.grandparentTitle, albumRatingKey: item.parentRatingKey,
    artistRatingKey: item.grandparentRatingKey, trackNumber: number(item.index), discNumber: number(item.parentIndex, 1),
    duration: number(item.duration) / 1000, playCount: number(item.viewCount),
  }
}

export const serverUnreachable = 'Connect to this track’s Plex server to play it.'

export class Catalog {
  private readonly rules: Rules
  readonly sourceKeys: string[]
  private readonly titles: Intl.Collator
  private readonly names: Intl.Collator
  private readonly albumPages = new Map<string, AlbumPage>()
  private readonly artistPages = new Map<string, ArtistPage>()
  private readonly pinRows = new Map<string, Omit<ResolvedPin, 'pins'>>()
  private readonly playlistMedia = new Map<string, Media>()
  private readonly playlistPages = new Map<string, PlaylistPage>()
  private readonly playlistRoutes = new Map<string, string>()

  private readonly artistIDs: Map<string, string>
  private readonly albumIDs: Map<string, string>
  private readonly genreKeys = new Map<string, string>()
  private readonly genresByAlbum = new Map<string, string[]>()
  private readonly exactTracks = new Map<string, TrackRow>()
  private readonly playableTrackIDs = new Map<string, string[]>()
  private readonly sharedRatingIDs = new Map<string, string>()
  private readonly favoriteTrackRows: TrackRow[]
  private readonly dislikedTrackRows: TrackRow[]
  private readonly albumCopies = new Map<string, string[]>()
  private readonly artistCopies = new Map<string, string[]>()
  private readonly media = new Map<string, Media>()
  private readonly exactRatings = new Map<string, MediaRating>()
  private readonly folded: Record<string, string>
  readonly hidden: SearchResults
  private hiddenIDs?: Set<string>
  readonly rating: Record<MediaRating, number>
  readonly genreRows: GenreRow[]
  readonly albumRows: AlbumRow[]
  readonly artistRows: ArtistRow[]
  readonly trackRows: TrackRow[]
  readonly playlistRows: PlaylistPage['playlist'][]

  constructor(
    sections: Iterable<Section>,
    playlists: Iterable<PlaylistData>,
    settings: LibraryPreferences,
    rules: Rules,
    locale: string,
    sourceKeys: string[],
    unreachable: ReadonlySet<string>,
    shared: SharedPlaylist[],
  ) {
    this.rules = rules
    this.sourceKeys = sourceKeys
    const unplayableReason = (copies: string[]) =>
      copies.every(copy => unreachable.has(this.media.get(copy)!.serverKey)) ? serverUnreachable : undefined
    this.titles = new Intl.Collator(locale, { numeric: true })
    this.names = new Intl.Collator(locale, { sensitivity: 'accent' })
    const artists: Media[] = [], albums: Media[] = [], tracks: Media[] = [], allGenres: Media[] = []
    const { playlistMedia } = this
    const playlistEntries = new Map<string, { id: string; track: string; itemID?: string }[]>()
    const extra = new Map<string, Media>()
    for (const section of sections) {
      const serverKey = sourceServerKey(section.key)!
      const media = (item: PlexItem): Media => ({ item, serverID: section.serverID, serverKey, source: section.key })
      for (const item of section.artists) artists.push(media(item))
      for (const item of section.albums) {
        const formats = section.releaseFormats
        const key = item.ratingKey!
        const format = formats && Object.hasOwn(formats, key) ? formats[key] : undefined
        albums.push({ ...media(item), releaseFormat: format ?? releaseFormat(item.Format?.[0]?.tag) })
      }
      for (const item of section.tracks) tracks.push(media(item))
      for (const item of section.genres) allGenres.push(media({ ...item, ratingKey: item.ratingKey ?? item.key }))
    }
    for (const media of [...artists, ...albums, ...tracks]) this.media.set(mediaID(media), media)
    const tracksByServer = new Map(tracks.map(track => [scope(track.serverKey, track.item.ratingKey!), track]))
    for (const data of playlists) {
      for (const { item, entries } of data.lists) {
        const id = scope(data.key, item.ratingKey!)
        playlistMedia.set(id, { item, serverID: data.serverID, serverKey: data.key, source: data.key })
        playlistEntries.set(id, entries.map((entry, index) => {
          const section = String(entry.librarySectionID ?? '')
          const media = tracksByServer.get(scope(data.key, entry.ratingKey!))
            ?? { item: entry, serverID: data.serverID, serverKey: data.key, source: validScope(section) ? data.key + ':' + section : data.key }
          const track = mediaID(media)
          if (!this.media.has(track)) {
            extra.set(track, media)
            this.media.set(track, media)
          }
          const itemID = playlistItemID(entry)
          return { id: scope(id, itemID ?? `row:${index}`), track, itemID }
        }))
      }
    }

    const named = [...albums, ...tracks, ...extra.values()]
    const titles = this.rules<string[]>({ names: { titles: [
      ...named.map((media, index) => ({ kind: index < albums.length ? 'album' : 'track', title: media.item.title, file: file(media.item) })),
      ...named.slice(albums.length).map(media => ({ kind: 'album', title: media.item.parentTitle, file: file(media.item) })),
    ] } })
    const names = new Map(named.map((media, index) => [mediaID(media), titles[index]]))
    const albumNames = new Map(named.slice(albums.length).map((media, index) => [mediaID(media), titles[named.length + index]]))
    const byTitle = (a: Media, b: Media) => this.compareTitles(names.get(mediaID(a))!, names.get(mediaID(b))!)
      || lexical(a.item.ratingKey!, b.item.ratingKey!)
    albums.sort((a, b) => this.names.compare(albumArtist(a.item) ?? '', albumArtist(b.item) ?? '')
      || number(b.item.year) - number(a.item.year)).sort(byTitle)
    tracks.sort(byTitle)
    artists.sort((a, b) => this.names.compare(a.item.title ?? '', b.item.title ?? '')
      || lexical(a.item.ratingKey!, b.item.ratingKey!))
    const trackInput = (media: Media) => swiftTrack(media, names.get(mediaID(media))!, albumNames.get(mediaID(media))!)
    const servers = new Set([...this.media.values()].map(media => media.serverKey))
    const projection = this.rules<Projection>({ project: {
      sourceKeys, settings, sharedPlaylists: shared, reachableServers: [...servers].filter(server => !unreachable.has(server)),
      albums: albums.map(media => ({
        ...swiftMedia(media), title: names.get(mediaID(media)), artistName: albumArtist(media.item),
        albumArtist: albumArtist(media.item), artistRatingKey: media.item.parentRatingKey,
        year: media.item.year, trackCount: number(media.item.leafCount),
      })),
      artists: artists.map(media => ({ ...swiftMedia(media), name: media.item.title ?? '' })),
      tracks: tracks.map(trackInput),
      genres: allGenres.map(media => ({ ...swiftMedia(media), title: media.item.title })),
      playlistTracks: [...extra.values()].map(trackInput),
      playlists: [...playlistMedia.values()].map(media => ({ ...swiftMedia(media), title: media.item.title ?? '' })),
    } })
    this.rating = { favorite: projection.trackRating, unrated: projection.noRating, disliked: projection.dislikeRating }
    this.folded = projection.folded
    for (const id of projection.dislikes ?? []) this.exactRatings.set(id, 'disliked')
    for (const id of projection.favorites) this.exactRatings.set(id, 'favorite')
    const artistIDs = this.artistIDs = new Map(projection.artists.flatMap(group => group.copies.map(copy => [copy, group.id])))
    const albumIDs = this.albumIDs = new Map(projection.albums.flatMap(group => group.copies.map(copy => [copy, group.id])))
    const artistID = (media: Media, key?: string) => key ? artistIDs.get(scope(media.source, key)) : undefined
    const albumRow = (id: string, media: Media, group?: AlbumGroup): AlbumRow => {
      const art = group ? this.media.get(group.art)! : media
      return {
        id, title: names.get(mediaID(media))!, artist: albumArtist(media.item),
        artistID: artistID(media, media.item.parentRatingKey), year: group?.year ?? media.item.year,
        genres: genres(media.item), artwork: artwork(art, art.item.thumb ?? art.item.art),
        trackCount: number(media.item.leafCount),
        ...this.albumRating(media),
        addedAt: group?.addedAt ?? media.item.addedAt,
        modifiedAt: media.item.updatedAt,
        releaseFormat: media.releaseFormat ?? group?.copies.map(copy => this.media.get(copy)?.releaseFormat).find(Boolean),
      }
    }
    const playableCopies = projection.playbackCopies ?? projection.tracks
    for (const group of playableCopies) {
      for (const id of group) this.playableTrackIDs.set(id, group)
    }
    for (const media of [...tracks, ...extra.values()]) {
      const id = mediaID(media)
      const { item } = media
      const copies = this.playableTrackIDs.get(id) ?? [id]
      this.exactTracks.set(id, {
        id, playlistServerKey: media.serverKey, title: names.get(id)!, genres: genres(item), artist: trackArtist(item), artistID: artistID(media, item.grandparentRatingKey),
        album: albumNames.get(id), albumID: item.parentRatingKey ? albumIDs.get(scope(media.source, item.parentRatingKey)) : undefined,
        artwork: artwork(media, item.thumb ?? item.parentThumb ?? item.grandparentThumb),
        discNumber: number(item.parentIndex, 1), trackNumber: number(item.index), durationSeconds: number(item.duration) / 1000,
        favorite: this.exactRatings.get(id) === 'favorite', rating: this.exactRatings.get(id) ?? 'unrated',
        userRating: item.userRating, playCount: number(item.viewCount), addedAt: item.addedAt,
        modifiedAt: item.updatedAt, lastPlayedAt: item.lastViewedAt, lastRatedAt: item.lastRatedAt,
        unplayableReason: unplayableReason(copies),
      })
    }
    const albumsByArtist = new Map<string, AlbumRow[]>()
    this.albumRows = projection.albums.map(group => {
      const album = albumRow(group.id, this.media.get(group.copies[0])!, group)
      album.pinTargets = group.copies.map(id => {
        const media = this.media.get(id)!
        return this.pinTarget(media, 'album', names.get(id) ?? album.title)
      })
      this.albumCopies.set(group.id, group.copies)
      const artistGroups = new Set(group.copies.map(copy => {
        const media = this.media.get(copy)!
        return artistID(media, media.item.parentRatingKey)
      }))
      for (const id of artistGroups) {
        if (!id) continue
        const rows = albumsByArtist.get(id) ?? []
        rows.push(album)
        albumsByArtist.set(id, rows)
      }
      this.genresByAlbum.set(group.id, group.genres)
      const rows = group.tracks.map(id => this.exactTracks.get(id)!)
      album.playlistServerKey = rows[0]?.playlistServerKey
      album.trackCount ||= rows.length
      album.durationSeconds = rows.reduce((seconds, track) => seconds + track.durationSeconds, 0)
      this.albumPages.set(group.id, { album, tracks: rows })
      return album
    }).sort((a, b) => this.compareTitles(a.title, b.title))
    this.trackRows = projection.tracks.map(copies => this.exactTracks.get(copies[0])!)
      .sort((a, b) => this.compareTitles(a.title, b.title))
    const rowsRated = (rating: MediaRating) => projection.tracks.flatMap(copies => {
      const id = copies.find(id => this.exactRatings.get(id) === rating)
      return id ? [this.exactTracks.get(id)!] : []
    }).sort((a, b) => this.compareTitles(a.title, b.title))
    this.favoriteTrackRows = rowsRated('favorite')
    this.dislikedTrackRows = rowsRated('disliked')
    const popularByArtist = new Map<string, TrackRow[]>()
    for (const track of this.trackRows) {
      if (!track.artistID || track.playCount <= 0) continue
      const rows = popularByArtist.get(track.artistID) ?? []
      rows.push(track)
      popularByArtist.set(track.artistID, rows)
    }
    const favoritesByArtist = new Map<string, TrackRow[]>()
    for (const track of this.favoriteTrackRows) {
      if (!track.artistID) continue
      const rows = favoritesByArtist.get(track.artistID) ?? []
      rows.push(track)
      favoritesByArtist.set(track.artistID, rows)
    }
    const artistRow = (id: string, media: Media, name: string): ArtistRow => ({
      id, name, artwork: artwork(media, media.item.thumb ?? media.item.art), albumCount: albumsByArtist.get(id)?.length ?? 0,
      addedAt: media.item.addedAt, modifiedAt: media.item.updatedAt,
    })
    this.artistRows = projection.artists.map(group => {
      const artist = artistRow(group.id, this.media.get(group.art)!, group.name)
      artist.pinTargets = group.copies.map(id => {
        const media = this.media.get(id)!
        return this.pinTarget(media, 'artist', media.item.title ?? artist.name)
      })
      this.artistCopies.set(group.id, group.copies)
      const albums = (albumsByArtist.get(group.id) ?? []).sort((a, b) => (b.year ?? 0) - (a.year ?? 0)
        || this.compareTitles(a.title, b.title))
      artist.playlistServerKey = albums.find(album => album.playlistServerKey)?.playlistServerKey
      this.artistPages.set(group.id, {
        artist, albums,
        favorites: favoritesByArtist.get(group.id) ?? [],
        popular: (popularByArtist.get(group.id) ?? []).sort((a, b) => b.playCount - a.playCount).slice(0, 10),
      })
      return artist
    }).sort((a, b) => this.compareTitles(a.name, b.name))
    const genreCounts = new Map<string, number>()
    for (const keys of this.genresByAlbum.values()) {
      for (const key of new Set(keys)) genreCounts.set(key, (genreCounts.get(key) ?? 0) + 1)
    }
    this.genreRows = projection.genres.map(({ id, name, key }) => {
      this.genreKeys.set(id, key)
      return { id, name, albumCount: genreCounts.get(key) ?? 0 }
    }).sort((a, b) => this.compareTitles(a.name, b.name))
    const visiblePlaylistTracks = new Set([...projection.playlistTracks, ...this.playableTrackIDs.keys()])
    const plexPage = (id: string): PlaylistPage => {
      const media = playlistMedia.get(id)!
      const allEntries = playlistEntries.get(id)!
      const canEdit = canEditPlaylist(media.item)
      const canEditEntries = canEdit && allEntries.every(entry => entry.itemID)
      const entries = allEntries.filter(entry => visiblePlaylistTracks.has(entry.track))
        .map(entry => ({
          entryID: entry.id, track: this.exactTracks.get(entry.track)!,
          plex: canEditEntries ? { playlistID: id, itemID: entry.itemID! } : undefined,
        }))
      const playlist: PlaylistPage['playlist'] = {
        id, title: media.item.title ?? '', kind: media.item.smart ? 'smart' : 'plex', canEdit,
        plexCopies: [{ id, serverKey: media.serverKey, canEdit }],
        pinTargets: [this.pinTarget(media, 'playlist', media.item.title ?? '')],
        addedAt: media.item.addedAt, modifiedAt: media.item.updatedAt, lastPlayedAt: media.item.lastViewedAt,
        trackCount: entries.length, durationSeconds: entries.reduce((sum, entry) => sum + entry.track.durationSeconds, 0),
        artwork: artwork(media, media.item.composite ?? media.item.thumb) ?? entries[0]?.track.artwork,
      }
      return { playlist, entries }
    }
    const plexPages = projection.playlists.map(plexPage)
    const hiddenPlaylists = (settings.hiddenMutations ?? []).flatMap(({ identity, isHidden }) => {
      if (!isHidden || identity.kind !== 'playlist') return []
      const id = scope(identity.sourceCompositeKey, identity.itemID)
      if (!playlistMedia.has(id)) return []
      const page = plexPage(id)
      page.playlist.hidden = true
      this.playlistPages.set(id, page)
      return [page.playlist]
    })
    const merging = settings.mergingPreferences
    const preferred = merging?.preferredSourceKeys.map(sourceServerKey) ?? []
    const rank = (page: PlaylistPage) => {
      const index = preferred.indexOf(page.playlist.plexCopies![0].serverKey)
      return index < 0 ? Infinity : index
    }
    const groups = Map.groupBy(plexPages, ({ playlist }) =>
      merging?.isEnabled === false || merging?.mergePlaylists === false
        ? playlist.id : playlistGroupKey(playlist))
    this.playlistRows = [...groups.values()].flatMap(pages => {
      const servers = new Set(pages.map(page => page.playlist.plexCopies![0].serverKey.split(':')[2]))
      return servers.size === pages.length ? [pages] : pages.map(page => [page])
    }).map(pages => {
      pages.sort((a, b) => rank(a) - rank(b) || this.compareTitles(a.playlist.id, b.playlist.id))
      const { playlist: primary, entries: firstEntries } = pages[0]
      const entries = pages.length === 1 ? firstEntries : interleavedEntries(pages)
      const playlist = pages.length === 1 ? primary : {
        ...primary, canEdit: pages.some(page => page.playlist.canEdit),
        trackCount: entries.length, durationSeconds: entries.reduce((sum, entry) => sum + entry.track.durationSeconds, 0),
        pinTargets: pages.flatMap(page => page.playlist.pinTargets ?? []),
        plexCopies: pages.flatMap(page => page.playlist.plexCopies ?? []),
      }
      this.playlistPages.set(playlist.id, { playlist, entries })
      for (const copy of pages) this.playlistRoutes.set(copy.playlist.id, playlist.id)
      return playlist
    })
    for (const list of shared) {
      const page = sharedPage(list, projection.sharedPlaylists?.[list.id] ?? [], (id, resolution) => {
        const row = resolution.chosen && this.exactTracks.get(resolution.chosen)
        if (!row) return
        const chosen = resolution.chosen!
        const copies = [chosen, ...resolution.copies.filter(copy => copy !== chosen)]
        this.playableTrackIDs.set(id, copies)
        this.sharedRatingIDs.set(id, chosen)
        const track = { ...row, id, unplayableReason: unplayableReason(copies) }
        this.exactTracks.set(id, track)
        return track
      })
      this.playlistPages.set(list.id, page)
      const identity = hiddenIdentity(list)
      page.playlist.hidden = !!identity && !!settings.hiddenMutations?.some(mutation => mutation.isHidden
        && mutation.identity.kind === 'playlist' && mutation.identity.itemID === identity.itemID
        && mutation.identity.sourceCompositeKey === identity.sourceCompositeKey)
      const rows = page.playlist.hidden ? hiddenPlaylists : this.playlistRows
      rows.push(page.playlist)
    }
    this.playlistRows.sort((a, b) => this.compareTitles(a.title, b.title))
    for (const row of [...this.albumRows, ...this.artistRows, ...this.playlistRows]) {
      for (const target of row.pinTargets ?? []) {
        this.pinRows.set(pinIdentity(target), {
          type: target.type, routeID: row.id, artwork: row.artwork, title: 'name' in row ? row.name : row.title,
        })
      }
    }
    this.hidden = {
      playlists: hiddenPlaylists.sort((a, b) => this.compareTitles(a.title, b.title)),
      albums: projection.hiddenAlbums.map(id => albumRow(id, this.media.get(id)!))
        .sort((a, b) => this.compareTitles(a.title, b.title)),
      artists: projection.hiddenArtists.map(id => artistRow(id, this.media.get(id)!, this.media.get(id)!.item.title ?? ''))
        .sort((a, b) => this.compareTitles(a.name, b.name)),
      tracks: projection.hiddenTracks.map(id => this.exactTracks.get(id)!)
        .sort((a, b) => this.compareTitles(a.title, b.title)),
    }
  }

  hidesListening(kind: StatsKind, { source, track }: NonNullable<StatsEntry['copy']>) {
    const song = this.media.get(scope(source, track))?.item
    if (!song) return false
    this.hiddenIDs ??= new Set([...this.hidden.tracks, ...this.hidden.albums, ...this.hidden.artists].map(row => row.id))
    const { hiddenIDs } = this
    const hides = (key?: string) => !!key && hiddenIDs.has(scope(source, key))
    if (kind === 'artists') return hides(song.grandparentRatingKey)
    const album = song.parentRatingKey && this.media.get(scope(source, song.parentRatingKey))?.item
    if (kind === 'albums') return hides(song.parentRatingKey) || !!album && hides(album.parentRatingKey)
    return hides(track) || hides(song.parentRatingKey) || hides(song.grandparentRatingKey)
  }

  private compareTitles(a: string, b: string) {
    return this.titles.compare(a.replace(/^(the|a|an) /i, ''), b.replace(/^(the|a|an) /i, ''))
  }

  private albumRating(media: Media) {
    const id = mediaID(media)
    const rating = this.exactRatings.get(id) ?? 'unrated'
    return { favorite: rating === 'favorite', rating, ratingID: id, userRating: media.item.userRating }
  }

  albums(query: ListQuery<AlbumSort>) {
    const genre = query.genre ? this.genreKeys.get(query.genre) ?? this.rules<string>({ fold: query.genre }) : undefined
    const rated = ratingFilter(query)
    const rows = this.albumRows.flatMap(album => {
      if ((genre && !this.genresByAlbum.get(album.id)?.includes(genre)) || (query.hideSingles && album.trackCount <= 1)) return []
      if (!rated || mediaRating(album) === rated) return [album]
      const copy = this.albumCopies.get(album.id)?.find(id => this.exactRatings.get(id) === rated)
      return copy ? [{ ...album, ...this.albumRating(this.media.get(copy)!) }] : []
    })
    const numeric = { year: 'year', added: 'addedAt', modified: 'modifiedAt', rating: 'userRating', duration: 'durationSeconds' } as const
    const sort = query.sort
    if (sort === 'artist') rows.sort((a, b) => this.compareTitles(a.artist ?? '', b.artist ?? ''))
    if (sort !== 'title' && sort !== 'artist') rows.sort((a, b) => numericOrder(a[numeric[sort]], b[numeric[sort]]))
    return query.descending ? rows.reverse() : rows
  }

  artists(query?: ListQuery<ArtistSort>) {
    if (!query) return this.artistRows
    const rated = ratingFilter(query)
    const artistIDs = new Set<string>()
    if (rated) {
      for (const [id, rating] of this.exactRatings) {
        const media = this.media.get(id)
        if (rating !== rated || !media || !this.albumIDs.has(id) || !media.item.parentRatingKey) continue
        const artist = this.artistIDs.get(scope(media.source, media.item.parentRatingKey))
        if (artist) artistIDs.add(artist)
      }
    }
    const rows = this.artistRows.filter(row => !rated || artistIDs.has(row.id))
    const date = query.sort === 'added' ? 'addedAt' : 'modifiedAt'
    if (query.sort !== 'title') rows.sort((a, b) => number(a[date]) - number(b[date]))
    return query.descending ? rows.reverse() : rows
  }

  tracks(query: ListQuery<TrackSort>) {
    const genre = query.genre ? this.genreKeys.get(query.genre) ?? this.rules<string>({ fold: query.genre }) : undefined
    const rated = ratingFilter(query)
    const source = rated === 'favorite' ? this.favoriteTrackRows : rated === 'disliked' ? this.dislikedTrackRows : this.trackRows
    const rows = source.filter(track => !genre || (track.albumID && this.genresByAlbum.get(track.albumID)?.includes(genre)))
    const sort = query.sort
    const numeric = { plays: 'playCount', added: 'addedAt', modified: 'modifiedAt', played: 'lastPlayedAt',
      rating: 'userRating', duration: 'durationSeconds' } as const
    if (sort === 'album') return rows.sort((a, b) => tracksByAlbum(a, b, (left, right) => this.compareTitles(left, right), query.descending))
    if (sort === 'favorited') {
      const direction = query.descending ? -1 : 1
      const date = (row: TrackRow) => row.lastRatedAt ?? row.addedAt ?? direction * Infinity
      return rows.sort((a, b) => date(a) === date(b) ? 0 : direction * (date(a) - date(b)))
    }
    if (sort === 'artist') rows.sort((a, b) => this.compareTitles(a.artist ?? '', b.artist ?? ''))
    else if (sort !== 'title') rows.sort((a, b) => numericOrder(a[numeric[sort]], b[numeric[sort]]))
    return query.descending ? rows.reverse() : rows
  }

  lists(): SavedLists {
    return {
      albums: this.albumRows, artists: this.artistRows, genres: this.genreRows,
      playlists: this.playlistRows.filter(list => list.kind !== 'shared'),
      tracks: this.trackRows.map(track => track.unplayableReason ? { ...track, unplayableReason: undefined } : track),
    }
  }

  homeItem(kind: HomeItem['kind'], id: string): HomeItem | undefined {
    switch (kind) {
      case 'album': {
        const row = this.album(this.albumIDs.get(id) ?? '')?.album
        if (row) return { kind, row }
        break
      }
      case 'artist': {
        const row = this.artist(this.artistIDs.get(id) ?? '')?.artist
        if (row) return { kind, row }
        break
      }
      case 'track': {
        const row = this.canPlay(id) && this.track(id)
        if (row) return { kind, row }
        break
      }
      case 'playlist': {
        const row = this.playlist(id)?.playlist
        if (row && !row.hidden) return { kind, row }
      }
    }
  }

  private pinTarget(media: Media, type: PinTarget['type'], title: string): PinTarget {
    return { type, title, id: media.item.ratingKey!, sourceCompositeKey: media.source }
  }

  resolvePins(pins: PinnedItem[]) {
    return groupPins(pins, pin => {
      const row = this.pinRows.get(pinIdentity(pin))
      return row?.type === pin.type ? row : undefined
    }).map(pin => {
      if (pin.pins.length !== 1 || pin.type === 'playlist') return pin
      const routeID = pin.pins[0]
      const media = this.media.get(routeID)
      return media ? { ...pin, routeID, artwork: artwork(media, media.item.thumb ?? media.item.art) } : pin
    })
  }

  album(id: string): AlbumPage | undefined {
    const direct = this.albumPages.get(id)
    if (direct) return direct
    const linked = this.pinRows.get(id)
    const group = linked?.type === 'album' && this.albumPages.get(linked.routeID)
    const media = this.media.get(id)
    const target = group && group.album.pinTargets?.find(target => pinIdentity(target) === id)
    if (!group || !media || !target) return
    const tracks = new Map<string, TrackRow>()
    for (const track of group.tracks) {
      for (const copy of this.copies(track.id, 'play')) {
        if (copy.source !== media.source || copy.item.parentRatingKey !== media.item.ratingKey) continue
        const row = this.exactTracks.get(mediaID(copy))
        if (row) tracks.set(row.id, { ...row, albumID: id })
      }
    }
    return {
      album: {
        ...group.album, id, playlistServerKey: media.serverKey, title: target.title, artist: albumArtist(media.item),
        artwork: artwork(media, media.item.thumb ?? media.item.art), year: media.item.year, genres: genres(media.item),
        addedAt: media.item.addedAt, trackCount: number(media.item.leafCount), pinTargets: [target],
        modifiedAt: media.item.updatedAt, releaseFormat: media.releaseFormat, ...this.albumRating(media),
      },
      tracks: [...tracks.values()],
    }
  }

  artist(id: string): ArtistPage | undefined {
    const direct = this.artistPages.get(id)
    if (direct) return direct
    const linked = this.pinRows.get(id)
    const group = linked?.type === 'artist' && this.artistPages.get(linked.routeID)
    const media = this.media.get(id)
    const target = group && group.artist.pinTargets?.find(target => pinIdentity(target) === id)
    if (!group || !media || !target) return
    const pages = group.albums.flatMap(album => (album.pinTargets ?? []).flatMap(candidate => {
      const key = pinIdentity(candidate)
      if (candidate.sourceCompositeKey !== media.source
        || this.media.get(key)?.item.parentRatingKey !== media.item.ratingKey) return []
      const page = this.album(key)
      return page ? [page] : []
    }))
    return {
      artist: {
        ...group.artist, id, playlistServerKey: media.serverKey, name: target.title, artwork: artwork(media, media.item.thumb ?? media.item.art),
        albumCount: pages.length, pinTargets: [target],
      },
      albums: pages.map(page => page.album),
      favorites: pages.flatMap(page => page.tracks).filter(track => track.favorite),
      popular: pages.flatMap(page => page.tracks).filter(track => track.playCount > 0)
        .sort((a, b) => b.playCount - a.playCount).slice(0, 10),
    }
  }
  playlist(id: string) { return this.playlistPages.get(this.playlistRoutes.get(id) ?? id) }
  track(id: string) { return this.exactTracks.get(id) }
  stationTrack(source: string, ratingKey: string) {
    const id = scope(source, ratingKey)
    if (!this.canPlay(id)) return
    return this.track(id)
  }
  canPlay(id: string) { return this.playableTrackIDs.has(id) }
  ratingCopy(id: string) {
    const exactID = this.sharedRatingIDs.get(id) ?? (this.media.has(id) ? id : this.albumCopies.get(id)?.[0] ?? id)
    const media = this.media.get(exactID)
    if (media) return { id: exactID, media }
  }

  copies(id: string, mode: 'play' | 'artist' | 'album' | 'playlist') {
    if (mode === 'playlist') return this.playlist(id)?.playlist.plexCopies?.flatMap(copy =>
      this.playlistMedia.get(copy.id) ?? []) ?? []
    const ids = { play: this.playableTrackIDs, artist: this.artistCopies, album: this.albumCopies }
    return (ids[mode].get(id) ?? [id]).flatMap(copy => {
      const media = this.media.get(copy)
      return media ? [media] : []
    })
  }

  sharedSong(id: string): SharedSong | undefined {
    const track = this.exactTracks.get(id)
    const media = this.copies(id, 'play')[0]
    if (!track || !media || !this.canPlay(id)) return
    return {
      title: track.title, artist: track.artist ?? media.item.grandparentTitle, album: track.album,
      trackNumber: number(media.item.index) || undefined,
      discNumber: number(media.item.parentIndex, 1) || undefined,
      durationMs: number(media.item.duration) || undefined,
      plexServerID: media.serverID, plexRatingKey: media.item.ratingKey,
    }
  }

  search(text: string, plexServerKeys?: string[]): SearchResults {
    const query = this.rules<string>({ fold: text })
    const matches = <T extends { id: string }>(rows: T[]) =>
      query ? rows.filter(row => this.folded[row.id]?.includes(query)) : []
    if (plexServerKeys) {
      const servers = new Set(plexServerKeys)
      const tracks = matches([...this.exactTracks.values()]).filter(track =>
        this.canPlay(track.id) && servers.has(this.media.get(track.id)?.serverKey ?? ''))
      return { artists: [], albums: [], tracks, playlists: [] }
    }
    return {
      artists: matches(this.artistRows), albums: matches(this.albumRows),
      tracks: matches(this.trackRows), playlists: matches(this.playlistRows),
    }
  }
}

function lexical(a: string, b: string) {
  return Number(a > b) - Number(a < b)
}

function playlistGroupKey(playlist: PlaylistPage['playlist']) {
  const title = playlist.title.normalize('NFKD').replace(/\p{M}/gu, '').trim().replace(/\s+/g, ' ').toLocaleLowerCase()
  return JSON.stringify([playlist.kind, title])
}

function interleavedEntries(pages: PlaylistPage[]) {
  const entries: PlaylistPage['entries'] = []
  let active = pages
  for (let index = 0; active.length; index++) {
    active = active.filter(page => {
      const entry = page.entries[index]
      if (entry) entries.push(entry)
      return index + 1 < page.entries.length
    })
  }
  return entries
}
