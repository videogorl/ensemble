import { getContext, setContext } from 'svelte'
import { MediaQuery, SvelteMap } from 'svelte/reactivity'
import { fromStore } from 'svelte/store'
import History from 'lucide-svelte/icons/history'
import CircleX from 'lucide-svelte/icons/circle-x'
import DiscAlbum from 'lucide-svelte/icons/disc-3'
import Eye from 'lucide-svelte/icons/eye'
import EyeOff from 'lucide-svelte/icons/eye-off'
import Heart from 'lucide-svelte/icons/heart'
import HeartOff from 'lucide-svelte/icons/heart-off'
import Info from 'lucide-svelte/icons/info'
import ListEnd from 'lucide-svelte/icons/list-end'
import ListPlus from 'lucide-svelte/icons/list-plus'
import ListStart from 'lucide-svelte/icons/list-start'
import MinusCircle from 'lucide-svelte/icons/minus-circle'
import MicVocal from 'lucide-svelte/icons/mic-vocal'
import Pin from 'lucide-svelte/icons/pin'
import PinOff from 'lucide-svelte/icons/pin-off'
import Pencil from 'lucide-svelte/icons/pencil'
import LogOut from 'lucide-svelte/icons/log-out'
import Trash from 'lucide-svelte/icons/trash-2'
import Radio from 'lucide-svelte/icons/radio'
import Play from 'lucide-svelte/icons/play'
import Repeat from 'lucide-svelte/icons/repeat'
import Repeat1 from 'lucide-svelte/icons/repeat-1'
import Shuffle from 'lucide-svelte/icons/shuffle'
import type {
  AlbumRow, ArtistRow, ArtworkRef, CloudState, HideableKind, InfoRequest, LibraryState, MediaRating,
  PinTarget, PlayOptions, PlayerState, PlaylistRow, ResolvedPin, Services, TrackRow,
} from '../../lib/contract'
import { pinIdentity } from '../../lib/library/pins'
import { mediaRating } from '../../lib/library/ratings'
import { count } from './format'
import { forgetListChoices } from './listView.svelte'
import { Overlays, type IconComponent, type MenuGroup, type MenuItem } from './overlays.svelte'
import { paths } from './paths'
import { RecentPlaylists } from './recentPlaylists.svelte'
import { RecentSearches } from './recentSearches.svelte'
import { Resource } from './resource.svelte'
import { sharing } from './sharing'
import { Router } from './router.svelte'

const artworkSizes = [96, 192, 384, 640, 1200]

const browseSections = ['artists', 'genres', 'playlists'] as const
export type BrowseSection = (typeof browseSections)[number]

interface TrackMenuOptions {
  hidden?: boolean
  play?: (() => void) | false
  shuffleFromHere?: () => void
  transport?: boolean
  nowPlaying?: boolean
  onremove?: { label: string; run(): void }
}

class AppModel {
  readonly router = new Router()
  readonly overlays = new Overlays()
  pendingQueueReplacement = $state.raw<() => void>()
  readonly recentPlaylists = new RecentPlaylists()
  readonly recentSearches = new RecentSearches()
  readonly #fitsColumns = new MediaQuery('(min-width: 1024px)')
  readonly #library: { readonly current: LibraryState }
  readonly #player: { readonly current: PlayerState }
  readonly #position: { readonly current: number }
  readonly #cloud: { readonly current: CloudState }
  readonly #revision = $derived.by(() => this.library.revision)
  readonly playlists: Resource<PlaylistRow[]>
  readonly pins: Resource<ResolvedPin[]>
  readonly #recentRatings = new SvelteMap<string, MediaRating>()
  readonly #ratingChanges = new Set<string>()

  constructor(readonly services: Services) {
    this.#library = fromStore(services.library)
    this.#player = fromStore(services.player)
    this.#position = fromStore(services.player.position)
    this.#cloud = fromStore(services.cloud)
    this.playlists = this.load((library) => library.playlists())
    this.pins = this.load(library => library.resolvePins(this.cloud.pins))
    let previousAutoplayNotice: string | undefined
    services.player.subscribe(({ autoplayNotice }) => {
      if (autoplayNotice && autoplayNotice !== previousAutoplayNotice) this.overlays.show(autoplayNotice)
      previousAutoplayNotice = autoplayNotice
    })
    services.library.subscribe(({ phase }) => {
      if (phase !== 'signedOut') return
      this.recentPlaylists.clear()
      this.recentSearches.clear()
      forgetListChoices()
    })
  }

  get library() {
    return this.#library.current
  }

  get player() {
    return this.#player.current
  }

  get position() {
    return this.#position.current
  }

  get cloud() {
    return this.#cloud.current
  }

  get signedOut() {
    return this.cloud.signInRequired || this.library.phase === 'signedOut'
  }

  get currentTrack(): TrackRow | undefined {
    return this.player.queue[this.player.index]?.track
  }

  get nowPlayingVisible() {
    return this.router.nowPlayingOpen && this.currentTrack !== undefined
  }

  get browseSection(): BrowseSection | undefined {
    if (this.signedOut || !this.#fitsColumns.current || this.router.segments.length > 2) return undefined
    return browseSections.find((section) => section === this.router.segments[0])
  }

  get canCreatePlaylist() {
    return this.cloud.phase === 'signedIn' || this.library.sources.some(source => source.enabled)
  }

  newPlaylist() {
    this.overlays.playlistEditor = { kind: 'create', trackIDs: [] }
  }

  get editablePlaylists() {
    return (this.playlists.value ?? []).filter((playlist) => playlist.canEdit)
  }

  load<Value>(read: (library: Services['library']) => Promise<Value>) {
    return new Resource(() => {
      void this.#revision
      return read(this.services.library)
    })
  }

  artworkURL(ref: ArtworkRef, cssPixels: number) {
    void this.library
    const wanted = cssPixels * Math.min(devicePixelRatio, 3)
    return this.services.library.artworkURL(ref, artworkSizes.find((size) => size >= wanted) ?? artworkSizes.at(-1)!)
  }

  async attempt(work: Promise<unknown>, failure: string | ((error: unknown) => string)) {
    try {
      await work
      return true
    } catch (error) {
      this.overlays.show(typeof failure === 'string' ? failure : failure(error))
      return false
    }
  }

  async disconnectPlex() {
    const disconnected = await this.attempt(this.services.library.signOut(), 'Couldn’t disconnect Plex. Try again.')
    if (disconnected && this.library.phase === 'signedOut' && this.player.queue.length) this.services.player.play([])
    return disconnected
  }

  async signOut() {
    if (await this.disconnectPlex()) await this.attempt(this.services.cloud.signOut(), 'Couldn’t sign out of iCloud. Try again.')
  }

  play(tracks: TrackRow[], startAt = 0, options: PlayOptions = {}) {
    const chosen = tracks[startAt]
    if (chosen?.unplayableReason) return this.overlays.show(`“${chosen.title}” can’t play here. ${chosen.unplayableReason}.`)
    const playable = tracks.filter((track) => !track.unplayableReason)
    if (!playable.length) return this.overlays.show('There’s nothing here that can play in the browser.')
    this.#replaceQueue(playable, { ...options, startAt: Math.max(0, playable.indexOf(chosen)) })
  }

  shuffle(tracks: TrackRow[], options: PlayOptions = {}) {
    const playable = tracks.filter((track) => !track.unplayableReason)
    if (playable.length) this.#replaceQueue(playable, { ...options, shuffle: true })
    else this.play(tracks)
  }

  #replaceQueue(tracks: TrackRow[], options: PlayOptions) {
    const { status, queue, hasUserQueueEdits } = this.player
    const play = () => this.services.player.play(tracks, options)
    if (status === 'playing' && queue.length && hasUserQueueEdits) this.pendingQueueReplacement = play
    else play()
  }

  finishQueueReplacement(confirmed = false) {
    const pending = this.pendingQueueReplacement
    this.pendingQueueReplacement = undefined
    if (confirmed) pending?.()
  }

  async #withTracks(read: () => Promise<TrackRow[]>, use: (tracks: TrackRow[]) => void) {
    try {
      use(await read())
    } catch {
      this.overlays.show('Couldn’t get those songs. Try again.')
    }
  }

  albumTracks = async (id: string) => (await this.services.library.album(id))?.tracks ?? []
  playlistTracks = async (id: string) => (await this.services.library.playlist(id))?.entries.map(({ track }) => track) ?? []
  artistTracks = async (id: string) => {
    const page = await this.services.library.artist(id)
    const albums = await Promise.all((page?.albums ?? []).map((album) => this.albumTracks(album.id)))
    return albums.flat()
  }

  genreTracks = async (id: string) => {
    const { library } = this.services
    const [albums, tracks] = await Promise.all([
      library.albums({ sort: 'artist', genre: id }),
      library.tracks({ sort: 'title', genre: id }),
    ])
    const tracksByAlbum = Map.groupBy(tracks, (track) => track.albumID)
    return albums.flatMap(({ id }) =>
      (tracksByAlbum.get(id) ?? []).sort((a, b) => a.discNumber - b.discNumber || a.trackNumber - b.trackNumber),
    )
  }

  playFrom(read: () => Promise<TrackRow[]>) {
    return this.#withTracks(read, (tracks) => this.play(tracks))
  }

  shuffleFrom(read: () => Promise<TrackRow[]>) {
    return this.#withTracks(read, (tracks) => this.shuffle(tracks))
  }

  radioFrom(read: () => Promise<TrackRow[]>) {
    this.services.player.prepare()
    return this.#withTracks(read, tracks => this.shuffle(tracks, { autoplay: true }))
  }

  rating(row: TrackRow | AlbumRow) {
    return this.#recentRatings.get(this.#ratingID(row)) ?? mediaRating(row)
  }

  isFavorite(track: TrackRow) {
    return this.rating(track) === 'favorite'
  }

  toggleFavorite(track: TrackRow) {
    return this.#setRating(track, this.isFavorite(track) ? 'unrated' : 'favorite')
  }

  #ratingID(row: TrackRow | AlbumRow) {
    return ('ratingID' in row && row.ratingID) || row.id
  }

  async #setRating(row: TrackRow | AlbumRow, rating: MediaRating) {
    const id = this.#ratingID(row)
    if (this.#ratingChanges.has(id) || this.rating(row) === rating) return
    const previous = this.#recentRatings.get(id)
    this.#ratingChanges.add(id)
    this.#recentRatings.set(id, rating)
    try {
      const saved = await this.attempt(this.services.library.setRating(id, rating), 'Couldn’t change that rating. Try again.')
      if (!saved) {
        if (previous) this.#recentRatings.set(id, previous)
        else this.#recentRatings.delete(id)
      }
      if (this.#recentRatings.size > 256) {
        const oldest = [...this.#recentRatings.keys()].find(key => !this.#ratingChanges.has(key))
        if (oldest) this.#recentRatings.delete(oldest)
      }
    } finally {
      this.#ratingChanges.delete(id)
    }
  }

  #ratingGroup(row: TrackRow | AlbumRow): MenuGroup {
    const choices = [
      { id: 'favorite', label: 'Favorite', icon: Heart },
      { id: 'unrated', label: 'No Rating', icon: MinusCircle },
      { id: 'disliked', label: 'Dislike', icon: HeartOff },
    ] as const
    const current = this.rating(row)
    return choices.map(({ id, label, icon }) => ({
      action: id === 'favorite' ? 'favorite' : undefined, label, icon, checked: current === id, run: () => void this.#setRating(row, id),
    }))
  }

  async setHidden(kind: HideableKind, id: string, title: string, hidden: boolean) {
    const saved = await this.attempt(
      this.services.library.setHidden(kind, id, hidden),
      `Couldn’t ${hidden ? 'hide' : 'unhide'} “${title}”. Try again.`,
    )
    if (!saved) return
    this.overlays.show(hidden ? `“${title}” is hidden` : `“${title}” is back in your library`, {
      label: 'Undo',
      run: () => void this.setHidden(kind, id, title, !hidden),
    })
  }

  async appendToPlaylist(playlist: PlaylistRow, trackIDs: string[], serverKey?: string) {
    const { scope } = this.cloud
    if (playlist.kind === 'shared') {
      await this.services.cloud.addToSharedPlaylist(playlist.id, trackIDs)
      this.recentPlaylists.remember(scope, playlist.id)
      return 0
    }
    const { library } = this.services
    const copies = playlist.plexCopies ?? []
    const target = copies.length > 1 ? serverKey ?? (await library.playlistDestinations(trackIDs))[0]?.key : undefined
    const copy = target ? copies.find(copy => copy.serverKey === target) : copies.length === 1 ? copies[0] : undefined
    if (!copy?.canEdit) throw new Error('This playlist has no editable copy on the selected Plex server.')
    const skipped = await library.editPlaylist(copy.id, { kind: 'add', trackIDs })
    if (skipped < trackIDs.length) this.recentPlaylists.remember(scope, copy.id, copy.serverKey)
    return skipped
  }

  async addToPlaylist(playlist: PlaylistRow, trackIDs: string[], serverKey?: string) {
    try {
      const skipped = await this.appendToPlaylist(playlist, trackIDs, serverKey)
      this.overlays.show(skipped
        ? `“${playlist.title}” updated. ${count(skipped, 'song')} skipped (different music source).`
        : `“${playlist.title}” updated`)
      return true
    } catch (error) {
      this.overlays.show(error instanceof Error ? error.message : `Couldn’t add to “${playlist.title}”. Try again.`)
      return false
    }
  }

  #playGroup(
    title: string,
    read: () => Promise<TrackRow[]>,
    { play = () => void this.playFrom(read), shuffle, radio }: { play?: (() => void) | false; shuffle?: MenuItem; radio?: MenuItem } = {},
  ): MenuGroup {
    const queue = (method: 'playNext' | 'playLast', message: string) =>
      void this.#withTracks(read, (tracks) => {
        const playable = tracks.filter((track) => !track.unplayableReason)
        if (!playable.length) return this.play(tracks)
        this.services.player[method](playable)
        this.overlays.show(message)
      })
    return [
      ...(play ? [{ label: 'Play', icon: Play, run: play }] : []),
      ...(radio?.label === 'Start Track Radio' ? [radio] : []),
      ...(shuffle ? [shuffle] : []),
      ...(radio?.label === 'Radio' ? [radio] : []),
      { label: 'Play Next', icon: ListStart, run: () => queue('playNext', `“${title}” plays next`) },
      { label: 'Play Last', icon: ListEnd, run: () => queue('playLast', `“${title}” plays last`) },
    ]
  }

  #playAllGroup(title: string, read: () => Promise<TrackRow[]>, radio = false): MenuGroup {
    return this.#playGroup(title, read, {
      shuffle: { label: 'Shuffle', icon: Shuffle, run: () => void this.shuffleFrom(read) },
      radio: radio ? { label: 'Radio', icon: Radio, run: () => void this.radioFrom(read) } : undefined,
    })
  }

  #transportGroup(): MenuGroup {
    const { player } = this.services
    const { shuffled, repeat } = this.player
    const repeatItem = (label: string, icon: IconComponent, mode: 'all' | 'one'): MenuItem => ({
      label,
      icon,
      checked: repeat === mode,
      run: () => player.setRepeat(repeat === mode ? 'off' : mode),
    })
    return [
      { label: 'Shuffle', icon: Shuffle, checked: shuffled, run: () => player.setShuffled(!shuffled) },
      repeatItem('Repeat', Repeat, 'all'),
      repeatItem('Repeat One', Repeat1, 'one'),
    ]
  }

  #goTo(action: 'goToAlbum' | 'goToArtist', path?: string): MenuGroup {
    if (!path || (this.router.path === path && !this.router.nowPlayingOpen)) return []
    const album = action === 'goToAlbum'
    return [{ action, label: album ? 'Go to Album' : 'Go to Artist', icon: album ? DiscAlbum : MicVocal, run: () => this.router.go(path) }]
  }

  #addGroup(title: string, trackIDs: () => Promise<string[]>, source: TrackRow | AlbumRow | ArtistRow | PlaylistRow): MenuGroup {
    if (!this.library.sources.some(source => source.enabled) && !this.editablePlaylists.length) return []
    const run = () => {
      this.overlays.addingToPlaylist = { title, trackIDs, exclude: 'kind' in source ? source.id : undefined }
    }
    const group: MenuGroup = [{ action: 'addToPlaylist', label: 'Add to Playlist…', icon: ListPlus, run }]
    if ('kind' in source) return group
    const server = source.playlistServerKey
    const target = () => this.recentPlaylists.target(this.cloud.scope, this.editablePlaylists, server, this.cloud.phase === 'signedIn')
    const recent = target()
    if (recent) group.push({
      action: 'addToRecentPlaylist', label: `Add to ${recent.title}`, icon: History,
      run: () => void this.attempt(trackIDs().then(ids => {
        const current = target()
        if (!ids.length || current?.id !== recent.id || current.title !== recent.title) return run()
        void this.addToPlaylist(current, ids, server)
      }), 'Couldn’t get those songs. Try again.'),
    })
    return group
  }

  #pinGroup(targets?: PinTarget[]): MenuGroup {
    if (!targets?.length || this.cloud.phase !== 'signedIn') return []
    const ids = targets.map(pinIdentity)
    const pinned = new Set(this.cloud.pins.map(pinIdentity))
    const allPinned = ids.every(id => pinned.has(id))
    return [{
      label: allPinned ? 'Unpin' : 'Pin',
      icon: allPinned ? PinOff : Pin,
      run: () => void this.attempt(
        this.services.cloud.editPins(allPinned ? { kind: 'unpin', ids } : { kind: 'pin', targets }),
        error => error instanceof Error ? error.message : 'Couldn’t update pins in iCloud. Try again.',
      ),
    }]
  }

  #info(request: InfoRequest): MenuItem {
    return { action: 'info', label: 'Get Info…', icon: Info, run: () => { this.overlays.itemInfo = request } }
  }

  #hideItem(kind: HideableKind, id: string, title: string, hidden: boolean): MenuItem {
    return {
      label: hidden ? 'Unhide' : 'Hide',
      icon: hidden ? Eye : EyeOff,
      run: () => void this.setHidden(kind, id, title, !hidden),
    }
  }

  trackMenu(
    track: TrackRow,
    { hidden = false, play, shuffleFromHere, transport = false, nowPlaying = false, onremove }: TrackMenuOptions = {},
  ): MenuGroup[] {
    const exact = nowPlaying ? this.player.streamTrack ?? track : track
    const shuffle = shuffleFromHere && { label: 'Shuffle from Here', icon: Shuffle, run: shuffleFromHere }
    const radio = { label: 'Start Track Radio', icon: Radio, run: () => this.play([exact], 0, { shuffle: false, autoplay: true }) }
    return [
      track.unplayableReason ? [] : this.#playGroup(track.title, async () => [track], { play, shuffle, radio }),
      this.#addGroup(track.title, async () => [track.id], track),
      this.#ratingGroup(exact),
      [
        ...this.#goTo('goToAlbum', track.albumID && paths.album(track.albumID)),
        ...this.#goTo('goToArtist', track.artistID && paths.artist(track.artistID)),
      ],
      sharing(this.overlays, track),
      transport ? this.#transportGroup() : [],
      [
        this.#info({ ...exact, kind: 'track' }),
        this.#hideItem('track', track.id, track.title, hidden),
        ...(onremove ? [{ label: onremove.label, icon: CircleX, run: onremove.run }] : []),
      ],
    ]
  }

  albumMenu(album: AlbumRow, { hidden = false } = {}): MenuGroup[] {
    const read = () => this.albumTracks(album.id)
    return [
      this.#playAllGroup(album.title, read, true),
      this.#addGroup(album.title, async () => (await read()).map(({ id }) => id), album),
      this.#ratingGroup(album),
      [
        ...this.#goTo('goToAlbum', paths.album(album.id)),
        ...this.#goTo('goToArtist', album.artistID && paths.artist(album.artistID)),
      ],
      sharing(this.overlays, album),
      this.#pinGroup(album.pinTargets),
      [this.#info({ ...album, kind: 'album' }), this.#hideItem('album', album.id, album.title, hidden)],
    ]
  }

  artistMenu(artist: ArtistRow, { hidden = false } = {}): MenuGroup[] {
    const read = () => this.artistTracks(artist.id)
    return [
      this.#playAllGroup(artist.name, read, true),
      this.#addGroup(artist.name, async () => (await read()).map(({ id }) => id), artist),
      this.#goTo('goToArtist', paths.artist(artist.id)),
      sharing(this.overlays, artist),
      this.#pinGroup(artist.pinTargets),
      [
        this.#info({ ...artist, kind: 'artist', title: artist.name }),
        this.#hideItem('artist', artist.id, artist.name, hidden),
      ],
    ]
  }

  playlistMenu(playlist: PlaylistRow): MenuGroup[] {
    const read = () => this.playlistTracks(playlist.id)
    return [
      this.#playAllGroup(playlist.title, read),
      this.#addGroup(playlist.title, async () => (await read()).map(({ id }) => id), playlist),
      sharing(this.overlays, playlist),
      this.#pinGroup(playlist.pinTargets),
      [
        this.#info({ ...playlist, kind: 'playlist' }),
        ...(playlist.canEdit ? [
          { label: 'Add Songs…', icon: ListPlus, run: () => { this.overlays.addingSongs = playlist } },
          { label: 'Rename Playlist…', icon: Pencil, run: () => { this.overlays.playlistEditor = { kind: 'rename', playlist } } },
        ] : []),
        ...(playlist.kind === 'shared' ? [] : [this.#hideItem('playlist', playlist.id, playlist.title, !!playlist.hidden)]),
        ...((playlist.kind === 'plex' && playlist.canEdit) || playlist.sharedAccess === 'owner' ? [
          { label: 'Delete Playlist…', icon: Trash, run: () => { this.overlays.playlistEditor = { kind: 'delete', playlist } } },
        ] : []),
        ...(playlist.sharedAccess === 'participant' ? [
          { label: 'Leave Playlist…', icon: LogOut, run: () => { this.overlays.playlistEditor = { kind: 'leave', playlist } } },
        ] : []),
      ],
    ]
  }
}

const contextKey = Symbol('Ensemble')

export const provideApp = (services: () => Services) => setContext(contextKey, new AppModel(services()))
export const useApp = () => getContext<AppModel>(contextKey)
