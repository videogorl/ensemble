import type { ActionEdit } from './cloud/actions'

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

export type MediaRating = 'favorite' | 'unrated' | 'disliked'

export type ReleaseFormat = 'album' | 'ep' | 'single'

export interface AlbumRow {
  id: string
  playlistServerKey?: string
  pinTargets?: PinTarget[]
  title: string
  artist?: string
  artistID?: string
  year?: number
  genres: string[]
  artwork?: ArtworkRef
  trackCount: number
  releaseFormat?: ReleaseFormat
  favorite: boolean
  rating?: MediaRating
  ratingID?: string
  userRating?: number
  durationSeconds?: number
  addedAt?: number
  modifiedAt?: number
}

export interface ArtistRow {
  id: string
  playlistServerKey?: string
  pinTargets?: PinTarget[]
  name: string
  artwork?: ArtworkRef
  albumCount: number
  addedAt?: number
  modifiedAt?: number
}

export interface TrackRow {
  id: string
  playlistServerKey?: string
  genres?: string[]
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
  rating?: MediaRating
  userRating?: number
  playCount: number
  addedAt?: number
  modifiedAt?: number
  lastPlayedAt?: number
  lastRatedAt?: number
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
  hidden?: boolean
  trackCount: number
  durationSeconds?: number
  addedAt?: number
  modifiedAt?: number
  lastPlayedAt?: number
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

export interface AlbumDetails {
  summary?: string
  label?: string
  released?: string
  genres: string[]
  styles: string[]
  moreBy: AlbumRow[]
  related: AlbumRow[]
}

export interface ArtistDetails {
  biography?: string
  country?: string
  genres: string[]
  styles: string[]
  related: ArtistRow[]
}

export interface ArtistPage {
  artist: ArtistRow
  albums: AlbumRow[]
  popular: TrackRow[]
  favorites: TrackRow[]
}

export interface PlaylistPage {
  playlist: PlaylistRow
  entries: PlaylistEntry[]
}

export type HomeItem =
  | { kind: 'album'; row: AlbumRow }
  | { kind: 'artist'; row: ArtistRow }
  | { kind: 'track'; row: TrackRow }
  | { kind: 'playlist'; row: PlaylistRow }

export interface HomeShelf {
  id: string
  title: string
  server?: string
  items: HomeItem[]
}

export type StatsRange = 'week' | 'month' | 'sixMonths' | 'year' | 'allTime'
export type StatsKind = 'artists' | 'songs' | 'albums'
export interface StatsPeriod { range: StatsRange; offset: number }

export interface StatsEntry {
  id: string
  title: string
  subtitle?: string
  plays: number
  seconds?: number
  copy?: { source: string; track: string }
  item?: HomeItem
}

export type StatsMetric = 'plays' | 'time'
export type StatsMovement = number | 'new'

export interface Listen {
  at: number
  track?: string
  source: string
  title?: string
  artist?: string
  album?: string
  plays: number
  seconds?: number
  skipped?: boolean
  genres?: string[]
  year?: number
  device?: string
  platform?: string
  context?: { kind: string; id?: string }
}

export interface ListeningHistory {
  listens: Listen[]
  unreadable: number[]
}

export interface StatsSnapshot {
  period: StatsPeriod
  available: boolean
  incomplete: boolean
  missing?: string[]
  shared?: string[]
  comparison?: { change: number; isPartial: boolean }
  movement?: Partial<Record<StatsMetric, Record<string, StatsMovement>>>
  plays: number
  seconds?: number
  songCount: number
  artistCount: number
  buckets: { at: number; value: number }[]
  rankings: Record<StatsKind, StatsEntry[]>
  byTime?: Record<StatsKind, StatsEntry[]>
}

export type InsightKind = 'listeningTime' | 'listeningClock' | 'discovery' | 'devices' | 'genres' | 'decades'
  | 'sources' | 'onRepeat' | 'topAlbum' | 'mostSkipped' | 'milestones' | 'playlists'

export interface InsightShare { label: string; fraction: number }
export interface InsightPoint { at: number; value: number; partial?: boolean }

export type InsightNoun = 'minute' | 'play'

export type InsightChart =
  | { type: 'bars'; noun: InsightNoun; unit: 'day' | 'week' | 'month' | 'year'; points: InsightPoint[]; split?: number; earlier?: number; recent?: number }
  | { type: 'clock'; noun: InsightNoun; values: number[]; firstWeekday: number }
  | { type: 'shares'; shares: InsightShare[] }
  | { type: 'cumulative'; points: InsightPoint[]; marks: number[] }

export interface InsightRow {
  title: string
  detail: string
  subtitle?: string
  section?: string
  group?: string
  kind?: StatsKind
  copy?: { source: string; track: string }
  item?: HomeItem
  playlistID?: string
}

export interface InsightCard {
  kind: InsightKind
  label: string
  headline: string
  number: string
  caption: string
  facts: string[]
  chart: InsightChart
  trend?: 'up' | 'down'
  rows: InsightRow[]
  compactRows?: number
  calendar?: { start: number; end: number; firstWeekday: number; days: [number, number][]; current: number; longest: number; note?: string }
}

export interface StatsInsights {
  cards: InsightCard[]
  thin?: string
  missing?: string[]
}

export interface SearchResults {
  artists: ArtistRow[]
  albums: AlbumRow[]
  tracks: TrackRow[]
  playlists: PlaylistRow[]
}

export type AlbumSort = 'title' | 'artist' | 'year' | 'added' | 'modified' | 'rating' | 'duration'
export type ArtistSort = 'title' | 'added' | 'modified'
export type TrackSort = 'title' | 'artist' | 'album' | 'added' | 'modified' | 'played' | 'rating' | 'plays' | 'duration' | 'favorited'

export interface ListQuery<Sort> {
  sort: Sort
  descending?: boolean
  genre?: string
  favoritesOnly?: boolean
  rated?: Exclude<MediaRating, 'unrated'>
  hideSingles?: boolean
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
  autoplayLookahead?: number
  phase: 'signedOut' | 'opening' | 'loading' | 'ready'
  accounts: PlexAccountRow[]
  sources: SourceRow[]
  progress?: { loaded: number; total: number }
  revision: number
  homeRevision?: number
  historyRevision?: number
}

export interface PlexSignIn {
  link: string
  finished: Promise<void>
  cancel(): void
}

export type HideableKind = 'track' | 'album' | 'artist' | 'playlist'

export interface InfoRequest {
  kind: HideableKind
  id: string
  title: string
  artwork?: ArtworkRef
}

export interface CopyInfo {
  id: string
  account?: string
  server?: string
  library?: string
  artist?: string
  album?: string
  year?: number
  discNumber?: number
  trackNumber?: number
  trackCount?: number
  albumCount?: number
  durationSeconds?: number
  playCount?: number
  addedAt?: number
  modifiedAt?: number
  lastPlayedAt?: number
  file?: {
    path?: string
    codec?: string
    bitrate?: number
    sampleRate?: number
    bitDepth?: number
    channels?: number
    size?: number
  }
}

export type StreamingQuality = 'original' | 'high' | 'medium' | 'low'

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

export interface MoodRow {
  id: string
  name: string
}

export interface MoodPage {
  mood: MoodRow
  tracks: TrackRow[]
}

export interface Library extends Observable<LibraryState> {
  signIn(): Promise<PlexSignIn>
  signOut(accountID?: string): Promise<void>
  refresh(): Promise<void>
  setSourceEnabled(key: string, enabled: boolean): Promise<void>

  home(): Promise<HomeShelf[]>
  plexStats(periods: StatsPeriod[], source?: string, clearedAt?: number): Promise<StatsSnapshot[]>
  recordedStats(history: ListeningHistory, period: StatsPeriod): Promise<StatsSnapshot>
  plexInsights(period: StatsPeriod, source?: string, clearedAt?: number): Promise<StatsInsights>
  recordedInsights(history: ListeningHistory, period: StatsPeriod): Promise<StatsInsights>
  albums(query: ListQuery<AlbumSort>): Promise<AlbumRow[]>
  artists(query?: ListQuery<ArtistSort>): Promise<ArtistRow[]>
  tracks(query: ListQuery<TrackSort>): Promise<TrackRow[]>
  genres(): Promise<GenreRow[]>
  moods(): Promise<MoodRow[]>
  mood(id: string): Promise<MoodPage | undefined>
  playlists(): Promise<PlaylistRow[]>
  playlistDestinations(trackIDs: string[]): Promise<PlaylistDestination[]>
  createPlaylist(command: PlaylistCreate): Promise<{ id: string; skipped: number }>
  editPlaylist(id: string, command: PlexPlaylistEdit): Promise<number>
  resolvePins(pins: PinnedItem[]): Promise<ResolvedPin[]>
  hidden(): Promise<SearchResults>
  search(text: string, plexServerKeys?: string[]): Promise<SearchResults>

  album(id: string): Promise<AlbumPage | undefined>
  artist(id: string): Promise<ArtistPage | undefined>
  albumDetails(id: string): Promise<AlbumDetails | undefined>
  artistDetails(id: string): Promise<ArtistDetails | undefined>
  playlist(id: string): Promise<PlaylistPage | undefined>
  info(kind: HideableKind, id: string): Promise<CopyInfo[]>
  waveform(copyID: string): Promise<number[]>
  trackRadio(trackID: string): Promise<TrackRow[]>
  lyrics(trackID: string): Promise<LyricLine[]>

  setFavorite(trackID: string, favorite: boolean): Promise<void>
  setRating(copyID: string, rating: MediaRating): Promise<void>
  setHidden(kind: HideableKind, id: string, hidden: boolean): Promise<void>

  artworkURL(ref: ArtworkRef, pixels: number): string | undefined
  playable(trackID: string): Promise<Playable>
}

export interface QueueEntry {
  entryID: string
  source?: 'upNext' | 'autoplay'
  track: TrackRow
}

export type RepeatMode = 'off' | 'all' | 'one'

export interface PlayerState {
  streamingQuality: StreamingQuality
  streamTrack?: TrackRow
  smartShuffle: boolean
  refiningShuffle?: boolean
  autoplay: boolean
  autoplayNotice?: string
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

export interface PlayOptions {
  startAt?: number
  shuffle?: boolean
  autoplay?: boolean
}

export interface Player extends Observable<PlayerState> {
  readonly position: Observable<number>
  showPlaybackTargets?: () => void
  prepare(): void
  play(tracks: TrackRow[], options?: PlayOptions): void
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
  setStreamingQuality(quality: StreamingQuality): void
  setSmartShuffle(enabled: boolean): void
  setAutoplay(enabled: boolean): void
  setRepeat(mode: RepeatMode): void
  setShuffled(shuffled: boolean): void
  setVolume(volume: number): void
}

export type AccentColor = 'purple' | 'blue' | 'pink' | 'red' | 'orange' | 'yellow' | 'green'

export interface CloudState {
  phase: 'unavailable' | 'signedOut' | 'opening' | 'signedIn' | 'paused'
  scope?: string
  accountKey?: string
  signInRequired: boolean
  knownPlexAccounts: PlexAccountRow[]
  accent: AccentColor
  actions: (string | null)[]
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
  listeningClearedAt(): Promise<number | undefined>
  listeningStats(period: StatsPeriod): Promise<StatsSnapshot>
  listeningInsights(period: StatsPeriod): Promise<StatsInsights>
  editActions(edit: ActionEdit): Promise<void>
  editPins(command: PinCommand): Promise<void>
  openShareLink(url: string): Promise<{ playlistID: string }>
  createSharedPlaylist(title: string): Promise<string>
  editSharedPlaylist(id: string, command: SharedPlaylistEdit): Promise<void>
  addToSharedPlaylist(playlistID: string, trackIDs: string[]): Promise<void>
  removeFromSharedPlaylist(playlistID: string, entryIDs: string[]): Promise<void>
}

export interface Services {
  library: Library
  player: Player
  cloud: Cloud
}
