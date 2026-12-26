import type {
  AlbumRow, AlbumSort, HideableKind, Library, LibraryState, ListQuery, PinnedItem, PlaylistCreate, PlaylistRow, PlexAccountRow, PlexPlaylistEdit, PlexSignIn, SharedPlaylistEdit, SourceRow, TrackRow, TrackSort,
} from '../contract'
import { groupPins, pinIdentity } from '../library/pins'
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

function accountSources(accounts: PlexAccountRow[]) {
  return sources.filter(source => accounts.some(({ id }) => source.key.startsWith(`plex:${id}:`)))
}

const byText = new Intl.Collator(undefined, { sensitivity: 'base', numeric: true }).compare

const albumOrder: Record<AlbumSort, (a: AlbumRow, b: AlbumRow) => number> = {
  title: (a, b) => byText(a.title, b.title),
  artist: (a, b) => byText(a.artist ?? '', b.artist ?? '') || (a.year ?? 0) - (b.year ?? 0),
  year: (a, b) => (a.year ?? 0) - (b.year ?? 0),
  added: (a, b) => (a.addedAt ?? 0) - (b.addedAt ?? 0),
}

const trackOrder: Record<TrackSort, (a: TrackRow, b: TrackRow) => number> = {
  title: (a, b) => byText(a.title, b.title),
  artist: (a, b) => byText(a.artist ?? '', b.artist ?? ''),
  album: (a, b) => byText(a.album ?? '', b.album ?? '') || a.discNumber - b.discNumber || a.trackNumber - b.trackNumber,
  added: (a, b) => (a.addedAt ?? 0) - (b.addedAt ?? 0),
  plays: (a, b) => a.playCount - b.playCount,
}

export class SampleLibrary extends Store<LibraryState> implements Library {
  #catalog: Catalog
  #scenario: Scenario
  #hidden: Record<HideableKind, Set<string>> = {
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

  albums({ sort, descending, genre, favoritesOnly }: ListQuery<AlbumSort>) {
    return this.#answer(() => {
      const rows = this.#albums
        .filter((album) => !genre || album.genres.some((name) => genreID(name) === genre))
        .filter((album) => !favoritesOnly || album.favorite)
        .sort(albumOrder[sort])
      return descending ? rows.reverse() : rows
    })
  }

  artists() {
    return this.#answer(() => this.#artists.sort((a, b) => byText(a.name, b.name)))
  }

  tracks({ sort, descending, genre, favoritesOnly }: ListQuery<TrackSort>) {
    return this.#answer(() => {
      const albumsInGenre =
        genre &&
        new Set(
          this.#albums.filter((album) => album.genres.some((name) => genreID(name) === genre)).map((album) => album.id),
        )
      const rows = this.#tracks
        .filter((track) => !albumsInGenre || albumsInGenre.has(track.albumID ?? ''))
        .filter((track) => !favoritesOnly || track.favorite)
        .sort(trackOrder[sort])
      return descending ? rows.reverse() : rows
    })
  }

  genres() {
    return this.#answer(() => (this.#isEmpty ? [] : this.#catalog.genres))
  }

  playlists() {
    return this.#answer(() => (this.#isEmpty ? [] : this.#catalog.playlists.map((playlist) => playlist.row)))
  }

  resolvePins(pins: PinnedItem[]) {
    return this.#answer(() => {
      const rows = new Map([
        ...this.#albums, ...this.#artists, ...this.#catalog.playlists.map(({ row }) => row),
      ].flatMap(row => (row.pinTargets ?? []).map(target => [pinIdentity(target), {
        type: target.type, routeID: row.id, title: target.title, artwork: row.artwork,
      }] as const)))
      return groupPins(pins, pin => rows.get(pinIdentity(pin)))
    })
  }

  hidden() {
    return this.#answer(() => ({
      artists: this.#isEmpty ? [] : this.#catalog.artists.filter((artist) => this.#hidden.artist.has(artist.id)),
      albums: this.#isEmpty ? [] : this.#catalog.albums.filter((album) => this.#hidden.album.has(album.id)),
      tracks: this.#isEmpty ? [] : this.#catalog.tracks.filter((track) => this.#hidden.track.has(track.id)),
    }))
  }

  search(text: string) {
    return this.#answer(() => {
      const words = text.toLocaleLowerCase().split(/\s+/).filter(Boolean)
      const matches = (...fields: (string | undefined)[]) => {
        const haystack = fields.join(' ').toLocaleLowerCase()
        return words.every((word) => haystack.includes(word))
      }
      return {
        artists: this.#artists.filter((artist) => matches(artist.name)),
        albums: this.#albums.filter((album) => matches(album.title, album.artist)),
        tracks: this.#tracks.filter((track) => matches(track.title, track.artist)).slice(0, 200),
        playlists: this.#isEmpty ? [] : this.#catalog.playlists.map((playlist) => playlist.row).filter((row) => matches(row.title)),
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
        biography:
          id === 'artist-12'
            ? undefined
            : `${artist.name} began as a weekend recording project above a bicycle shop, trading tapes with friends before anyone thought to call it a band. The early records were made on whatever was in the room: a borrowed upright piano, a radio between stations, rain on a tin gutter.\n\nLater albums grew larger without losing that closeness. The songs still sound as if they were written for one listener, late, with the window open.`,
        albums: this.#albums.filter((album) => album.artistID === id).sort((a, b) => (b.year ?? 0) - (a.year ?? 0)),
        popular: this.#tracks
          .filter((track) => track.artistID === id)
          .sort((a, b) => b.playCount - a.playCount)
          .slice(0, 10),
      }
    })
  }

  playlist(id: string) {
    return this.#answer(() => {
      if (this.#isEmpty) return
      const found = this.#catalog.playlists.find((playlist) => playlist.row.id === id)
      return found && { playlist: found.row, entries: found.entries }
    })
  }

  lyrics(trackID: string) {
    return this.#answer(() => {
      if (this.#isEmpty) return []
      const track = this.#catalog.tracks.find((row) => row.id === trackID)
      return track ? sampleLyrics(track) : []
    })
  }

  async setFavorite(trackID: string, favorite: boolean) {
    await wait(80)
    this.#catalog.tracks = this.#catalog.tracks.map((track) => (track.id === trackID ? { ...track, favorite } : track))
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
