import type {
  AlbumDetails, AlbumRow, AlbumSort, ArtistDetails, ArtistSort, CopyInfo, HomeShelf, HideableKind, Library, LibraryState,
  ListQuery, MediaRating, PinnedItem, PlaylistCreate, PlaylistRow, PlexAccountRow, PlexPlaylistEdit, PlexSignIn,
  HomeItem, Listen, ListeningHistory, SharedPlaylistEdit, SourceRow, StatsKind, StatsPeriod, TrackRow, TrackSort,
} from '../contract'
import { StatsTotals, statsKinds } from '../library/stats'
import { statsInsights } from '../library/statsInsights'
import { tracksByAlbum } from '../library/trackOrder'
import { groupPins, pinIdentity } from '../library/pins'
import { mediaRating, ratingFilter } from '../library/ratings'
import { genreID, sampleLyrics, type Catalog } from './catalog'
import { coverURL } from './covers'
import type { Scenario } from './scenario'
import { Store, wait } from './store'

export const plexAccounts: PlexAccountRow[] = [
  { id: 'robin', name: 'Robin' },
  { id: 'sam', name: 'Sam’s House' },
]
const signedInAccounts = plexAccounts.slice(0, 1)

const sources: SourceRow[] = [
  { key: 'plex:robin:home:music', server: 'Living Room', library: 'Music', enabled: true, status: 'ready' },
  { key: 'plex:robin:home:live', server: 'Living Room', library: 'Live Recordings', enabled: true, status: 'ready' },
  { key: 'plex:sam:house:music', server: 'Sam’s House', library: 'Music', enabled: true, status: 'ready' },
]

const sharedSources = new Set(['plex:sam:house:music'])

function accountSources(accounts: PlexAccountRow[]) {
  return sources.filter(source => accounts.some(({ id }) => source.key.startsWith(`plex:${id}:`)))
}

const byText = new Intl.Collator(undefined, { sensitivity: 'base', numeric: true }).compare

const albumOrder: Record<AlbumSort, (a: AlbumRow, b: AlbumRow) => number> = {
  title: (a, b) => byText(a.title, b.title),
  artist: (a, b) => byText(a.artist ?? '', b.artist ?? '') || (a.year ?? 0) - (b.year ?? 0),
  year: (a, b) => (a.year ?? 0) - (b.year ?? 0),
  modified: (a, b) => (a.modifiedAt ?? 0) - (b.modifiedAt ?? 0),
  rating: (a, b) => (a.userRating ?? 0) - (b.userRating ?? 0),
  duration: (a, b) => (a.durationSeconds ?? 0) - (b.durationSeconds ?? 0),
  added: (a, b) => (a.addedAt ?? 0) - (b.addedAt ?? 0),
}

const trackOrder: Record<Exclude<TrackSort, 'album'>, (a: TrackRow, b: TrackRow) => number> = {
  title: (a, b) => byText(a.title, b.title),
  artist: (a, b) => byText(a.artist ?? '', b.artist ?? ''),
  favorited: (a, b) => (a.lastRatedAt ?? a.addedAt ?? 0) - (b.lastRatedAt ?? b.addedAt ?? 0),
  added: (a, b) => (a.addedAt ?? 0) - (b.addedAt ?? 0),
  plays: (a, b) => a.playCount - b.playCount,
  modified: (a, b) => (a.modifiedAt ?? 0) - (b.modifiedAt ?? 0),
  played: (a, b) => (a.lastPlayedAt ?? 0) - (b.lastPlayedAt ?? 0),
  rating: (a, b) => (a.userRating ?? 0) - (b.userRating ?? 0),
  duration: (a, b) => a.durationSeconds - b.durationSeconds,
}

export class SampleLibrary extends Store<LibraryState> implements Library {
  #catalog: Catalog
  #scenario: Scenario
  #hidden: Record<HideableKind, Set<string>> = {
    playlist: new Set(),
    track: new Set(['track-6-1', 'track-9-4']),
    album: new Set(['album-6']),
    artist: new Set(['artist-38']),
  }

  constructor(catalog: Catalog, scenario: Scenario) {
    const accounts = scenario === 'signedOut' ? [] : scenario === 'ready' ? plexAccounts : signedInAccounts
    super({
      phase: scenario === 'signedOut' ? 'signedOut' : scenario === 'loading' ? 'loading' : 'ready',
      accounts,
      sources: accountSources(accounts).map((source, index) =>
        scenario === 'failed' && index === 1 ? { ...source, status: 'failed', problem: 'It didn’t answer.' } : source,
      ),
      progress: scenario === 'loading' ? { loaded: 4_200, total: 19_000 } : undefined,
      revision: 1,
    })
    this.#catalog = catalog
    this.#scenario = scenario
  }

  #update(change: Partial<LibraryState>) {
    this.set({ ...this.state, ...change, revision: this.state.revision + 1 })
  }

  async #answer<Value>(value: () => Value): Promise<Value> {
    await wait(this.#scenario === 'slow' ? 2_500 : 40)
    if (this.#scenario === 'broken') throw new Error('The sample library is broken')
    return value()
  }

  get #isEmpty() {
    return !this.state.accounts.length || this.#scenario === 'empty' || this.#scenario === 'loading'
  }

  #isHidden(row: { id: string; albumID?: string; artistID?: string }, kind: HideableKind) {
    return (
      this.#hidden[kind].has(row.id) ||
      (row.albumID !== undefined && this.#hidden.album.has(row.albumID)) ||
      (row.artistID !== undefined && this.#hidden.artist.has(row.artistID))
    )
  }

  get #albums() {
    return this.#isEmpty ? [] : this.#catalog.albums.filter((album) => !this.#isHidden(album, 'album'))
  }

  get #tracks() {
    return this.#isEmpty ? [] : this.#catalog.tracks.filter((track) => !this.#isHidden(track, 'track'))
  }

  get #artists() {
    return this.#isEmpty ? [] : this.#catalog.artists.filter((artist) => !this.#isHidden(artist, 'artist'))
  }

  async signIn(): Promise<PlexSignIn> {
    await wait(300)
    let cancel = () => {}
    const finished = new Promise<void>((resolve, reject) => {
      const timer = setTimeout(resolve, 3_000)
      cancel = () => {
        clearTimeout(timer)
        reject(new Error('Cancelled'))
      }
    }).then(() => this.#loadAfterSignIn())
    return { link: 'https://www.plex.tv/', finished, cancel }
  }

  #loadAfterSignIn() {
    const next = plexAccounts.find(account => !this.state.accounts.some(({ id }) => id === account.id))
    if (!next) return
    const accounts = [...this.state.accounts, next]
    if (this.state.accounts.length) {
      this.#update({ accounts, sources: accountSources(accounts) })
      return
    }
    this.#scenario = 'loading'
    const total = this.#catalog.tracks.length
    let loaded = 0
    this.#update({ phase: 'loading', accounts, sources: accountSources(accounts), progress: { loaded, total } })
    const timer = setInterval(() => {
      loaded = Math.min(total, loaded + 1_900)
      if (this.state.phase === 'loading' && loaded < total) return this.set({ ...this.state, progress: { loaded, total } })
      clearInterval(timer)
      if (this.state.phase !== 'loading') return
      this.#scenario = 'ready'
      this.#update({ phase: 'ready', progress: undefined })
    }, 250)
  }

  async signOut(accountID?: string) {
    await wait(200)
    const accounts = this.state.accounts.filter(account => accountID !== undefined && account.id !== accountID)
    this.#update({ phase: accounts.length ? 'ready' : 'signedOut', accounts, sources: accountSources(accounts), progress: undefined })
  }

  async refresh() {
    const settled = this.state.sources
    this.set({ ...this.state, sources: settled.map((row) => (row.enabled ? { ...row, status: 'loading' } : row)) })
    await wait(1_200)
    if (this.#scenario === 'broken') this.#scenario = 'ready'
    this.#update({
      sources: this.state.sources.map((row) => (row.enabled ? { ...row, status: 'ready', problem: undefined } : row)),
    })
  }

  async setSourceEnabled(key: string, enabled: boolean) {
    await wait(120)
    this.#update({
      sources: this.state.sources.map((row) =>
        row.key === key ? { ...row, enabled, status: enabled ? 'ready' : 'waiting', problem: undefined } : row,
      ),
    })
  }

  plexStats(periods: StatsPeriod[], source?: string) {
    return this.#answer(() => periods.map(period => {
      const missing = this.#missing(source)
      const shared = this.state.sources.filter(row => !source && row.enabled && sharedSources.has(row.key)).map(row => row.server)
      const available = this.state.sources.some(row => row.enabled && !sharedSources.has(row.key) && (!source || row.key === source))
      return {
        ...this.#totals(this.#plexListens(source), period, false, missing.length > 0, available),
        missing: missing.length ? missing : undefined, shared: shared.length ? shared : undefined,
      }
    }))
  }

  recordedStats(history: ListeningHistory, period: StatsPeriod) {
    return Promise.resolve(this.#totals(history.listens, period, true, false))
  }

  plexInsights(period: StatsPeriod, source?: string) {
    return this.#answer(() => {
      const missing = this.#missing(source)
      return missing.length ? { cards: [], missing } : this.#insights(this.#plexListens(source), period, false)
    })
  }

  recordedInsights(history: ListeningHistory, period: StatsPeriod) {
    return this.#answer(() => this.#insights(history.listens, period, true))
  }

  sampleHistory(): ListeningHistory {
    return { listens: this.#listens(undefined).listens, unreadable: [] }
  }

  #plexListens(source?: string) {
    return this.#listens(source).listens.filter(listen => !listen.skipped && !sharedSources.has(listen.source!))
      .map(({ at, source, track, title, artist, album, genres, year, plays }) =>
        ({ at, source, track, title, artist, album, genres, year, plays }))
  }

  #missing(source?: string) {
    return this.state.sources.filter(row => row.enabled && (source
      ? row.key === source && (row.status === 'failed' || sharedSources.has(row.key))
      : row.status === 'failed' && !sharedSources.has(row.key))).map(row => row.key)
  }

  #listens(source?: string) {
    const tracks = this.#tracks.slice(0, 40)
    const enabled = this.state.sources.filter(row => row.enabled && row.status !== 'failed' && (!source || row.key === source))
    const listens: Listen[] = []
    const now = Date.now() / 1000
    const playlist = this.#catalog.playlists[0]?.row.id
    if (enabled.length && tracks.length) for (let day = 0; day < 800; day++) {
      const known = Math.min(tracks.length, Math.max(12, tracks.length - Math.floor(day / 3)))
      const plays = 1 + day * 17 % 26
      for (let play = 0; play < plays; play++) {
        const track = tracks[(day * 7 + play * play) % known]
        const album = this.#catalog.albums.find(row => row.id === track.albumID)
        const skipped = play % 7 === 3
        const device = ['Mac', 'iPhone', 'iPad'][(day + Math.floor(play / 6)) % 3]
        listens.push({
          at: now - day * 86_400 - play * 2_400 - 60, source: enabled[day % enabled.length].key, track: track.id,
          title: track.title, artist: track.artist, album: track.album, genres: album?.genres, year: album?.year,
          plays: skipped ? 0 : 1, seconds: skipped ? 40 : track.durationSeconds, skipped,
          device: `Robin’s ${device}`, platform: device === 'Mac' ? 'macOS' : 'iOS',
          context: play % 5 === 0 ? { kind: 'playlist', id: playlist } : play % 11 === 0 ? { kind: 'station' } : undefined,
        })
      }
    }
    return { listens }
  }

  #totals(listens: Listen[], period: StatsPeriod, measured: boolean, incomplete: boolean, available = true) {
    const totals = new StatsTotals(period, measured)
    for (const listen of listens) totals.add(listen)
    const snapshot = totals.snapshot(available, incomplete)
    for (const list of [snapshot.rankings, snapshot.byTime]) {
      if (!list) continue
      for (const kind of statsKinds) list[kind] = list[kind].map(entry => ({ ...entry, item: this.#item(kind, entry.copy?.track) }))
    }
    return snapshot
  }

  #insights(listens: Listen[], period: StatsPeriod, measured: boolean) {
    const result = statsInsights(listens, period, {
      measured, locale: navigator.language,
      sourceName: key => this.state.sources.find(row => row.key === key)?.library,
      playlist: id => this.#catalog.playlists.find(({ row }) => row.id === id)?.row,
    })
    for (const card of result.cards) {
      for (const row of card.rows) row.item = row.kind && this.#item(row.kind, row.copy?.track)
    }
    return result
  }

  #item(kind: StatsKind, trackID?: string): HomeItem | undefined {
    const track = this.#tracks.find(row => row.id === trackID)
    if (!track) return
    if (kind === 'songs') return { kind: 'track', row: track }
    if (kind === 'albums') {
      const row = this.#albums.find(row => row.id === track.albumID)
      return row && { kind: 'album', row }
    }
    const row = this.#artists.find(row => row.id === track.artistID)
    return row && { kind: 'artist', row }
  }

  home() {
    return this.#answer(() => {
      if (!this.state.sources.some(({ enabled }) => enabled)) return []
      const shelves: HomeShelf[] = [
        { id: 'recent', title: 'Recently Added', items: [...this.#albums].sort((a, b) => (b.addedAt ?? 0) - (a.addedAt ?? 0))
          .slice(0, 16).map(row => ({ kind: 'album', row })) },
        { id: 'played', title: 'Recently Played', items: this.#tracks.filter(({ playCount }) => playCount > 0)
          .sort((a, b) => (b.lastPlayedAt ?? 0) - (a.lastPlayedAt ?? 0)).slice(0, 16).map(row => ({ kind: 'track', row })) },
        { id: 'popular', title: 'Most Played', items: [...this.#tracks].sort((a, b) => b.playCount - a.playCount)
          .slice(0, 16).map(row => ({ kind: 'track', row })) },
        { id: 'discover', title: 'Artists You Might Like', server: 'Living Room', items: this.#artists.slice(0, 16)
          .map(row => ({ kind: 'artist', row })) },
      ]
      return shelves.filter(({ items }) => items.length)
    })
  }

  albums(query: ListQuery<AlbumSort>) {
    const { sort, descending, genre, hideSingles } = query
    const rated = ratingFilter(query)
    return this.#answer(() => {
      const rows = this.#albums
        .filter((album) => !genre || album.genres.some((name) => genreID(name) === genre))
        .filter((album) => (!rated || mediaRating(album) === rated) && (!hideSingles || album.trackCount > 1))
        .sort(albumOrder[sort])
      return descending ? rows.reverse() : rows
    })
  }

  artists(query: ListQuery<ArtistSort> = { sort: 'title' }) {
    return this.#answer(() => {
      const rated = ratingFilter(query)
      const artists = rated && new Set(this.#albums.filter(row => mediaRating(row) === rated).map(row => row.artistID))
      const rows = this.#artists.filter(row => !artists || artists.has(row.id)).sort((a, b) => byText(a.name, b.name))
      const date = query.sort === 'added' ? 'addedAt' : 'modifiedAt'
      if (query.sort !== 'title') rows.sort((a, b) => (a[date] ?? 0) - (b[date] ?? 0))
      return query.descending ? rows.reverse() : rows
    })
  }

  moods() {
    return this.#answer(() => this.#isEmpty ? [] : ['Chill', 'Dreamy', 'Energetic', 'Focused', 'Reflective'].map(name => ({
      id: name.toLowerCase(), name,
    })))
  }

  async mood(id: string) {
    const moods = await this.moods()
    const mood = moods.find(item => item.id === id)
    if (mood) return { mood, tracks: this.#tracks.slice(moods.indexOf(mood) * 9, moods.indexOf(mood) * 9 + 12) }
  }

  waveform(id: string) {
    return this.#answer(() => this.#tracks.some(track => track.id === id)
      ? Array.from({ length: 128 }, (_, index) => 0.15 + 0.8 * Math.abs(Math.sin(index * 1.23) * Math.cos(index / 15)))
      : [])
  }

  trackRadio(id: string) {
    return this.#answer(() => {
      const tracks = this.#tracks
      const index = tracks.findIndex(track => track.id === id)
      return [...tracks.slice(index + 1), ...tracks.slice(0, index)].slice(0, 50)
    })
  }

  tracks(query: ListQuery<TrackSort>) {
    const { sort, descending, genre } = query
    const rated = ratingFilter(query)
    return this.#answer(() => {
      const albumsInGenre =
        genre &&
        new Set(
          this.#albums.filter((album) => album.genres.some((name) => genreID(name) === genre)).map((album) => album.id),
        )
      const rows = this.#tracks
        .filter((track) => !albumsInGenre || albumsInGenre.has(track.albumID ?? ''))
        .filter((track) => !rated || mediaRating(track) === rated)
        .sort(sort === 'album' ? (a, b) => tracksByAlbum(a, b, byText, descending) : trackOrder[sort])
      return descending && sort !== 'album' ? rows.reverse() : rows
    })
  }

  genres() {
    return this.#answer(() => (this.#isEmpty ? [] : this.#catalog.genres))
  }

  get #playlists() {
    return this.#isEmpty ? [] : this.#catalog.playlists.map(({ row }) => row).filter(row => !this.#hidden.playlist.has(row.id))
  }

  playlists() {
    return this.#answer(() => this.#playlists)
  }

  resolvePins(pins: PinnedItem[]) {
    return this.#answer(() => {
      const rows = new Map([
        ...this.#albums, ...this.#artists, ...this.#playlists,
      ].flatMap(row => (row.pinTargets ?? []).map(target => [pinIdentity(target), {
        type: target.type, routeID: row.id, title: target.title, artwork: row.artwork,
      }] as const)))
      return groupPins(pins, pin => rows.get(pinIdentity(pin)))
    })
  }

  hidden() {
    return this.#answer(() => ({
      playlists: this.#isEmpty ? [] : this.#catalog.playlists.map(({ row }) => row).filter(row => this.#hidden.playlist.has(row.id))
        .map(row => ({ ...row, hidden: true })),
      artists: this.#isEmpty ? [] : this.#catalog.artists.filter((artist) => this.#hidden.artist.has(artist.id)),
      albums: this.#isEmpty ? [] : this.#catalog.albums.filter((album) => this.#hidden.album.has(album.id)),
      tracks: this.#isEmpty ? [] : this.#catalog.tracks.filter((track) => this.#hidden.track.has(track.id)),
    }))
  }

  search(text: string, plexServerKeys?: string[]) {
    return this.#answer(() => {
      const words = text.toLocaleLowerCase().split(/\s+/).filter(Boolean)
      const matches = (...fields: (string | undefined)[]) => {
        const haystack = fields.join(' ').toLocaleLowerCase()
        return words.every((word) => haystack.includes(word))
      }
      return {
        artists: this.#artists.filter((artist) => matches(artist.name)),
        albums: this.#albums.filter((album) => matches(album.title, album.artist)),
        tracks: (!plexServerKeys || plexServerKeys.includes('plex:robin:home') ? this.#tracks : [])
          .filter(track => matches(track.title, track.artist)).slice(0, 200),
        playlists: this.#playlists.filter(row => matches(row.title)),
      }
    })
  }

  album(id: string) {
    return this.#answer(() => {
      if (this.#isEmpty) return
      const album = this.#catalog.albums.find((row) => row.id === id)
      return album && { album, tracks: this.#catalog.tracks.filter((track) => track.albumID === id && !this.#hidden.track.has(track.id)) }
    })
  }

  artist(id: string) {
    return this.#answer(() => {
      if (this.#isEmpty) return
      const artist = this.#catalog.artists.find((row) => row.id === id)
      if (!artist) return undefined
      return {
        artist,
        albums: this.#albums.filter((album) => album.artistID === id).sort((a, b) => (b.year ?? 0) - (a.year ?? 0)),
        favorites: this.#tracks.filter(track => track.artistID === id && track.favorite),
        popular: this.#tracks
          .filter((track) => track.artistID === id)
          .sort((a, b) => b.playCount - a.playCount)
          .slice(0, 10),
      }
    })
  }

  albumDetails(id: string) {
    return this.#answer<AlbumDetails | undefined>(() => {
      const album = this.#albums.find(row => row.id === id)
      if (!album) return
      return {
        summary: 'Recorded at the end of summer, when the rehearsal room windows stayed open until midnight.',
        label: 'Tidemark Records', released: `${album.year}-09-14`, genres: album.genres, styles: ['Chamber Pop'],
        moreBy: this.#albums.filter(row => row.id !== id && row.artistID === album.artistID).slice(0, 16),
        related: this.#albums.filter(row => row.artistID !== album.artistID && row.genres[0] === album.genres[0]).slice(0, 16),
      }
    })
  }

  artistDetails(id: string) {
    return this.#answer<ArtistDetails | undefined>(() => {
      const artist = this.#artists.find(row => row.id === id)
      if (!artist) return
      return {
        biography: id === 'artist-12' ? undefined :
          `${artist.name} began as a weekend recording project above a bicycle shop. The early records were made on whatever was in the room: a borrowed upright piano, a radio between stations, rain on a tin gutter.

Later albums grew larger without losing that closeness.`,
        country: 'Canada', genres: this.#albums.find(row => row.artistID === id)?.genres ?? [], styles: ['Chamber Pop'],
        related: this.#artists.filter(row => row.id !== id).slice(0, 12),
      }
    })
  }

  playlist(id: string) {
    return this.#answer(() => {
      if (this.#isEmpty) return
      const found = this.#catalog.playlists.find((playlist) => playlist.row.id === id)
      return found && { playlist: { ...found.row, hidden: this.#hidden.playlist.has(id) }, entries: found.entries }
    })
  }

  info(kind: HideableKind, id: string) {
    return this.#answer<CopyInfo[]>(() => {
      if (this.#isEmpty) return []
      if (kind === 'playlist') {
        const row = this.#catalog.playlists.find(playlist => playlist.row.id === id)?.row
        return row ? [{ ...row, library: row.kind === 'shared' ? 'Shared Playlist' : 'Living Room' }] : []
      }
      const track = kind === 'track' ? this.#catalog.tracks.find(row => row.id === id) : undefined
      const album = kind === 'album' ? this.#catalog.albums.find(row => row.id === id) : undefined
      const artist = kind === 'artist' ? this.#catalog.artists.find(row => row.id === id) : undefined
      if (!track && !album && !artist) return []
      const addedAt = track?.addedAt ?? album?.addedAt ?? this.#catalog.albums.find(row => row.artistID === id)?.addedAt
      const folder = `/Music/${track?.artist ?? album?.artist ?? ''}/${track?.album ?? album?.title ?? ''}`
      const first: CopyInfo = {
        id, account: 'Robin', server: 'Living Room', library: 'Music',
        artist: track?.artist ?? album?.artist, album: track?.album, year: album?.year,
        discNumber: track?.discNumber, trackNumber: track?.trackNumber, albumCount: artist?.albumCount,
        trackCount: album?.trackCount, playCount: track?.playCount,
        durationSeconds: track?.durationSeconds ?? (album && this.#catalog.tracks.filter(row => row.albumID === id)
          .reduce((total, row) => total + row.durationSeconds, 0)),
        addedAt, modifiedAt: addedAt && addedAt + 86_400,
        lastPlayedAt: track?.playCount && addedAt ? addedAt + 172_800 : undefined,
        file: track ? { codec: 'flac', bitrate: 940, sampleRate: 44_100, bitDepth: 16, channels: 2,
          size: 26_800_000, path: `${folder}/${track.trackNumber} ${track.title}.flac` }
          : album ? { path: folder } : undefined,
      }
      const other = this.state.sources.find(source => source.enabled && source.key === 'plex:sam:house:music')
      return other ? [first, {
        ...first, id: 'other-' + id, account: 'Sam’s House', server: other.server, library: other.library,
        file: track ? { codec: 'aac', bitrate: 256, channels: 2, path: `${folder}/${track.title}.m4a` } : first.file,
      }] : [first]
    })
  }

  lyrics(trackID: string) {
    return this.#answer(() => {
      if (this.#isEmpty) return []
      const track = this.#catalog.tracks.find((row) => row.id === trackID)
      return track ? sampleLyrics(track) : []
    })
  }

  setFavorite(trackID: string, favorite: boolean) {
    return this.setRating(trackID, favorite ? 'favorite' : 'unrated')
  }

  async setRating(copyID: string, rating: MediaRating) {
    await wait(80)
    const userRating = { favorite: 10, unrated: 0, disliked: 2 }[rating]
    const feedback = { rating, favorite: rating === 'favorite', userRating }
    this.#catalog.tracks = this.#catalog.tracks.map(row => row.id === copyID ? { ...row, ...feedback } : row)
    this.#catalog.albums = this.#catalog.albums.map(row => row.id === copyID ? { ...row, ...feedback } : row)
    this.#update({})
  }

  async setHidden(kind: HideableKind, id: string, hidden: boolean) {
    await wait(80)
    if (hidden) this.#hidden[kind].add(id)
    else this.#hidden[kind].delete(id)
    this.#update({})
  }

  async playlistDestinations(trackIDs: string[]) {
    return [
      { key: 'plex:robin:home', label: 'Living Room · Robin', trackIDs },
      ...(!trackIDs.length ? [{ key: 'plex:sam:house', label: 'Sam’s House', trackIDs: [] }] : []),
    ]
  }

  createSharedPlaylist(title: string) {
    const id = crypto.randomUUID()
    const row: PlaylistRow = {
      id, title, kind: 'shared', sharedAccess: 'owner', canEdit: true, trackCount: 0,
      pinTargets: [{ id, title, type: 'playlist', sourceCompositeKey: '' }],
    }
    this.#catalog.playlists.push({ row, entries: [] })
    this.#update({})
    return id
  }

  editSharedPlaylist(id: string, edit: SharedPlaylistEdit) {
    if (edit.kind === 'delete' || edit.kind === 'leave') {
      this.#catalog.playlists = this.#catalog.playlists.filter(({ row }) => row.id !== id)
      this.#update({})
    } else if (edit.kind === 'rename') this.updatePlaylist(id, { title: edit.title })
    else if (edit.kind === 'move') this.updatePlaylist(id, { move: edit })
  }

  async createPlaylist({ title, serverKey, trackIDs }: PlaylistCreate) {
    const id = crypto.randomUUID()
    const row: PlaylistRow = {
      id, title, kind: 'plex', canEdit: true, trackCount: 0,
      plexCopies: [{ id, serverKey, canEdit: true }],
      pinTargets: [{ id, title, type: 'playlist', sourceCompositeKey: serverKey }],
    }
    this.#catalog.playlists.push({ row, entries: [] })
    this.updatePlaylist(id, { add: trackIDs })
    return { id, skipped: 0 }
  }

  async editPlaylist(id: string, command: PlexPlaylistEdit) {
    await wait(150)
    const playlist = this.#catalog.playlists.find(({ row }) => row.id === id)
    if (playlist?.row.kind !== 'plex' || !playlist.row.canEdit) throw new Error('This playlist is read-only.')
    if (command.kind === 'delete') {
      this.#catalog.playlists = this.#catalog.playlists.filter(({ row }) => row.id !== id)
      this.#update({})
    } else if (command.kind === 'rename') {
      this.updatePlaylist(id, { title: command.title })
    } else if (command.kind === 'add') {
      this.updatePlaylist(id, { add: command.trackIDs.filter(id => !playlist.entries.some(entry => entry.track.id === id)) })
    } else if (command.kind === 'remove') {
      this.updatePlaylist(id, { remove: [command.itemID] })
    } else {
      this.updatePlaylist(id, { move: command })
    }
    return 0
  }

  updatePlaylist(id: string, { add = [], remove = [], title, move }: {
    add?: string[]; remove?: string[]; title?: string; move?: { itemID: string; afterID: string | null }
  }) {
    this.#catalog.playlists = this.#catalog.playlists.map((playlist) => {
      if (playlist.row.id !== id) return playlist
      const added = add.flatMap((trackID) => {
        const track = this.#catalog.tracks.find((row) => row.id === trackID)
        const entryID = crypto.randomUUID()
        return track ? [{
          entryID, track, plex: playlist.row.kind === 'plex' ? { playlistID: id, itemID: entryID } : undefined,
        }] : []
      })
      const entries = [...playlist.entries.filter((entry) => !remove.includes(entry.entryID)), ...added]
      if (move) {
        const from = entries.findIndex(entry => entry.entryID === move.itemID)
        if (from < 0 || (move.afterID !== null && !entries.some(entry => entry.entryID === move.afterID))) {
          throw new Error('The playlist changed. Try again.')
        }
        const [entry] = entries.splice(from, 1)
        entries.splice(entries.findIndex(candidate => candidate.entryID === move.afterID) + 1, 0, entry)
      }
      return {
        entries,
        row: {
          ...playlist.row,
          title: title ?? playlist.row.title,
          pinTargets: playlist.row.pinTargets?.map(pin => ({ ...pin, title: title ?? pin.title })),
          trackCount: entries.length,
          artwork: entries[0]?.track.artwork,
          durationSeconds: entries.reduce((sum, entry) => sum + entry.track.durationSeconds, 0),
        },
      }
    })
    this.#update({})
  }

  artworkURL(ref: string) {
    return coverURL(Number(ref.split(':')[1]))
  }

  async playable(): Promise<never> {
    throw new Error('Sample songs have no audio')
  }
}
