export type Unsubscribe = () => void

export interface Observable<State> {
  readonly state: State
  subscribe(listener: (state: State) => void): Unsubscribe
}

export type ArtworkRef = string

export interface PinTarget {
  id: string
  sourceCompositeKey: string
  type: 'album' | 'artist' | 'playlist'
  title: string
}

export interface PinnedItem extends PinTarget {
  pinnedDate: number
}

export type PinCommand =
  | { kind: 'pin'; targets: PinTarget[] }
  | { kind: 'unpin' | 'reorder'; ids: string[] }

export interface ResolvedPin {
  type: PinTarget['type']
  routeID: string
  title: string
  artwork?: ArtworkRef
  pins: string[]
}

export interface AlbumRow {
  id: string
  pinTargets?: PinTarget[]
  title: string
  artist?: string
  artistID?: string
  year?: number
  genres: string[]
  artwork?: ArtworkRef
  trackCount: number
  favorite: boolean
  addedAt?: number
}

export interface ArtistRow {
  id: string
  pinTargets?: PinTarget[]
  name: string
  artwork?: ArtworkRef
  albumCount: number
}

export interface TrackRow {
  id: string
  title: string
  artist?: string
  artistID?: string
  album?: string
  albumID?: string
  artwork?: ArtworkRef
  discNumber: number
  trackNumber: number
  durationSeconds: number
  favorite: boolean
  playCount: number
  addedAt?: number
  unplayableReason?: string
}

export interface GenreRow {
  id: string
  name: string
  albumCount: number
}

export interface PlaylistRow {
  id: string
  pinTargets?: PinTarget[]
  title: string
  kind: 'plex' | 'smart' | 'shared'
  trackCount: number
  durationSeconds?: number
  artwork?: ArtworkRef
  otherOwnerName?: string
  canEdit: boolean
  sharedAccess?: 'owner' | 'participant'
  plexCopies?: { id: string; serverKey: string; canEdit: boolean }[]
}

export interface PlaylistDestination {
  key: string
  label: string
  trackIDs: string[]
}

export type PlexPlaylistEdit =
  | { kind: 'rename'; title: string }
  | { kind: 'delete' }
  | { kind: 'add'; trackIDs: string[] }
  | { kind: 'remove'; itemID: string }
  | { kind: 'move'; itemID: string; afterID: string | null }

export interface PlaylistCreate {
  title: string
  serverKey: string
  trackIDs: string[]
}

export interface PlaylistEntry {
  entryID: string
  track: TrackRow
  plex?: { playlistID: string; itemID: string }
}

export interface AlbumPage {
  album: AlbumRow
  tracks: TrackRow[]
}

export interface ArtistPage {
  artist: ArtistRow
  biography?: string
  albums: AlbumRow[]
  popular: TrackRow[]
}

export interface PlaylistPage {
  playlist: PlaylistRow
  entries: PlaylistEntry[]
}

export interface SearchResults {
  artists: ArtistRow[]
  albums: AlbumRow[]
  tracks: TrackRow[]
  playlists: PlaylistRow[]
}

export type AlbumSort = 'title' | 'artist' | 'year' | 'added'
export type TrackSort = 'title' | 'artist' | 'album' | 'added' | 'plays'

export interface ListQuery<Sort> {
  sort: Sort
  descending?: boolean
  genre?: string
  favoritesOnly?: boolean
}

export interface SourceRow {
  key: string
  server: string
  library: string
  enabled: boolean
  status: 'waiting' | 'loading' | 'ready' | 'failed'
  problem?: string
}

export interface PlexAccountRow {
  id: string
  name: string
}

export interface LibraryState {
  phase: 'signedOut' | 'opening' | 'loading' | 'ready'
  accounts: PlexAccountRow[]
  sources: SourceRow[]
  progress?: { loaded: number; total: number }
  revision: number
}

export interface PlexSignIn {
  link: string
  finished: Promise<void>
  cancel(): void
}

export type HideableKind = 'track' | 'album' | 'artist'

export interface Playable {
  track: TrackRow
  copiesBestFirst: {
    direct?: { url: string; contentType?: string }
    hls: { url: string; headers: Record<string, string>; nativeURL: string }
    report(event: 'playing' | 'paused' | 'stopped', seconds: number): Promise<void>
    scrobble(): Promise<void>
  }[]
}

export interface LyricLine {
  text: string
  startSeconds?: number
}

export interface Library extends Observable<LibraryState> {
  signIn(): Promise<PlexSignIn>
  signOut(accountID?: string): Promise<void>
  refresh(): Promise<void>
  setSourceEnabled(key: string, enabled: boolean): Promise<void>

  albums(query: ListQuery<AlbumSort>): Promise<AlbumRow[]>
  artists(): Promise<ArtistRow[]>
  tracks(query: ListQuery<TrackSort>): Promise<TrackRow[]>
  genres(): Promise<GenreRow[]>
  playlists(): Promise<PlaylistRow[]>
  playlistDestinations(trackIDs: string[]): Promise<PlaylistDestination[]>
  createPlaylist(command: PlaylistCreate): Promise<{ id: string; skipped: number }>
  editPlaylist(id: string, command: PlexPlaylistEdit): Promise<number>
  resolvePins(pins: PinnedItem[]): Promise<ResolvedPin[]>
  hidden(): Promise<{ artists: ArtistRow[]; albums: AlbumRow[]; tracks: TrackRow[] }>
  search(text: string): Promise<SearchResults>

  album(id: string): Promise<AlbumPage | undefined>
  artist(id: string): Promise<ArtistPage | undefined>
  playlist(id: string): Promise<PlaylistPage | undefined>
  lyrics(trackID: string): Promise<LyricLine[]>

  setFavorite(trackID: string, favorite: boolean): Promise<void>
  setHidden(kind: HideableKind, id: string, hidden: boolean): Promise<void>

  artworkURL(ref: ArtworkRef, pixels: number): string | undefined
  playable(trackID: string): Promise<Playable>
}

export interface QueueEntry {
  entryID: string
  track: TrackRow
}

export type RepeatMode = 'off' | 'all' | 'one'

export interface PlayerState {
  queue: QueueEntry[]
  hasUserQueueEdits: boolean
  index: number
  status: 'idle' | 'loading' | 'playing' | 'paused' | 'failed'
  problem?: string
  durationSeconds: number
  repeat: RepeatMode
  shuffled: boolean
  volume: number
}

export interface Player extends Observable<PlayerState> {
  readonly position: Observable<number>
  play(tracks: TrackRow[], options?: { startAt?: number; shuffle?: boolean }): void
  playNext(tracks: TrackRow[]): void
  playLast(tracks: TrackRow[]): void
  toggle(): void
  next(): void
  previous(): void
  seek(seconds: number): void
  jump(entryID: string): void
  move(entryID: string, toIndex: number): void
  remove(entryID: string): void
  clearUpcoming(): void
  setRepeat(mode: RepeatMode): void
  setShuffled(shuffled: boolean): void
  setVolume(volume: number): void
}

export type AccentColor = 'purple' | 'blue' | 'pink' | 'red' | 'orange' | 'yellow' | 'green'

export interface CloudState {
  phase: 'unavailable' | 'signedOut' | 'opening' | 'signedIn' | 'paused'
  signInRequired: boolean
  knownPlexAccounts: PlexAccountRow[]
  accent: AccentColor
  pins: PinnedItem[]
  problem?: string
}

export type SharedPlaylistEdit =
  | { kind: 'rename'; title: string }
  | { kind: 'delete' }
  | { kind: 'leave' }
  | { kind: 'move'; itemID: string; afterID: string | null }

export interface Cloud extends Observable<CloudState> {
  signIn(): Promise<void>
  signOut(): Promise<void>
  setAccent(accent: AccentColor): Promise<void>
  editPins(command: PinCommand): Promise<void>
  openShareLink(url: string): Promise<{ playlistID: string }>
  createSharedPlaylist(title: string): Promise<string>
  editSharedPlaylist(id: string, command: SharedPlaylistEdit): Promise<void>
  inviteToSharedPlaylist(id: string): Promise<void>
  addToSharedPlaylist(playlistID: string, trackIDs: string[]): Promise<void>
  removeFromSharedPlaylist(playlistID: string, entryIDs: string[]): Promise<void>
}

export interface Services {
  library: Library
  player: Player
  cloud: Cloud
}
