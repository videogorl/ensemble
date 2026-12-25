import type { AlbumSort, HideableKind, LibraryState, ListQuery, LyricLine, SourceRow, TrackSort } from '../contract'
import { CatalogCache, loadPlaylists, replaceSection, validPlaylists, validSection } from './cache'
import type { PlaylistData, SavedLists, Section } from './cache'
import { Catalog, serverUnreachable } from './catalog'
import type { Media } from './catalog'
import { loadLyrics } from './lyrics'
import { identifier, LibraryError, PlexAccount, PlexServer, safeLabel, validScope, whole } from './plex'
import type { Account } from './plex'
import { PreferenceProjection } from './preferences'
import type { CloudPreferences, HiddenMediaMutation, LibraryPreferences } from './preferences'
import type { SharedPlaylist } from './shared'
import { loadRules } from './wasm'
import type { Rules } from './wasm'

export interface Session { token: string; account: Account }
export interface Bootstrap {
  clientID: string
  locale: string
  session?: Session
  preferences?: LibraryPreferences
}

export type WorkerEvent =
  | { state: LibraryState; artwork: [string, string][]; sessionVersion: number }
  | { session: Session | null; sessionVersion: number }
  | { preferences: LibraryPreferences; browser?: boolean }
  | { cloudEdit: LibraryPreferences; scope: string; editVersion: number }
  | { signIn: number; error?: string }

const cache = new CatalogCache()
const savingPause = 1000
const initial: LibraryState = { phase: 'opening', sources: [], revision: 0 }

const isWholeByTitle = (query: ListQuery<AlbumSort | TrackSort>) =>
  query.sort === 'title' && !query.descending && !query.genre && !query.favoritesOnly

class LibraryWorker {
  private session?: Session
  private lifetime = new AbortController()
  private generation = 0
  private sessionVersion = 0
  private resetTask: Promise<void> = Promise.resolve()
  private refreshTask?: Promise<void>
  private ratingTask?: Promise<void>
  private pin?: { id: number; controller: AbortController }
  private client?: PlexAccount
  private locale = 'en'
  private rules?: Rules
  private preferenceProjection!: PreferenceProjection
  private sharedPlaylists: SharedPlaylist[] = []
  private catalog?: Catalog
  private readonly sections = new Map<string, Section>()
  private readonly playlists = new Map<string, PlaylistData>()
  private readonly servers = new Map<string, PlexServer>()
  private readonly unreachable = new Set<string>()
  private discovery = Promise.withResolvers<void>()
  private readonly sources = new Map<string, SourceRow>()
  private readonly art = new Map<string, string>()
  private readonly biographies = new Map<string, string>()
  private readonly lyricsByTrack = new Map<string, Promise<LyricLine[]>>()
  private readonly sourceServer = new Map<string, string>()
  private state = initial
  private ready: Promise<void> = Promise.resolve()
  private saved: Promise<SavedLists | undefined> = Promise.resolve(undefined)
  private saving?: ReturnType<typeof setTimeout>

  constructor(private readonly emit: (event: WorkerEvent) => void) {}

  initialize(input: Bootstrap) {
    this.saved = this.openSaved(input.session)
    this.ready = this.open(input)
    void this.ready.catch(() => {}).then(() => { this.saved = Promise.resolve(undefined) })
    return this.ready
  }

  private async openSaved(session?: Session) {
    const lists = session && await cache.readLists(session.account.id)
    if (!lists?.tracks.length || this.catalog) return
    this.publish({ phase: 'ready' })
    return lists
  }

  private async open(input: Bootstrap) {
    this.client = new PlexAccount(input.clientID)
    this.locale = input.locale
    this.session = input.session
    this.publish(this.session ? { accountName: this.session.account.name } : { phase: 'signedOut' })
    const [rules, stored] = await Promise.all([
      loadRules(input.locale), this.session ? cache.read(this.session.account.id) : [],
    ])
    this.rules = rules
    this.preferenceProjection = new PreferenceProjection(rules, input.preferences)
    if (!this.session) return
    for (const { section, playlists } of stored) {
      if (section && validSection(section)) {
        this.sections.set(section.key, section)
        this.register(section, 'waiting')
      }
      if (playlists && validPlaylists(playlists)) this.playlists.set(playlists.key, playlists)
    }
    try {
      this.rebuild()
    } catch {
      this.sections.clear()
      this.playlists.clear()
      this.sources.clear()
      this.sourceServer.clear()
      this.publish({ revision: this.state.revision + 1 })
    }
    this.publish({ phase: this.catalog && (this.sections.size || this.playlists.size) ? 'ready' : 'opening' })
    void this.refresh().catch(() => {})
  }

  private publish(patch: Partial<LibraryState> = {}) {
    this.state = { ...this.state, ...patch, sources: [...this.sources.values()] }
    this.emit({ state: this.state, artwork: [...this.art], sessionVersion: this.sessionVersion })
  }

  private rebuild() {
    const collator = new Intl.Collator(this.locale, { sensitivity: 'accent' })
    const sections = [...this.sections.values()].sort((a, b) => collator.compare(a.server, b.server)
      || collator.compare(a.library, b.library) || collator.compare(a.key, b.key))
    this.catalog = new Catalog(sections, this.playlists.values(), this.preferences,
      this.rules!, this.locale, [...this.sources.keys()], this.unreachable, this.sharedPlaylists)
    this.publish({ revision: this.state.revision + 1 })
    this.saveLists()
  }

  private saveLists() {
    this.saving ??= setTimeout(() => {
      this.saving = undefined
      if (this.session && this.catalog) void cache.write(this.session.account.id, { lists: this.catalog.lists() })
    }, savingPause)
  }

  private async list<Row>(saved: (lists: SavedLists) => Row[] | undefined, current: (catalog: Catalog) => Row[]) {
    const lists = await this.saved
    const rows = lists && saved(lists)
    if (rows) return rows
    await this.ready
    return this.catalog ? current(this.catalog) : []
  }

  private register(section: Pick<Section, 'key' | 'serverID' | 'server' | 'library'>, status: SourceRow['status'], problem?: string) {
    const { key, serverID, server, library } = section
    const enabled = this.preferences.libraryFlags.find(flag => flag.key === key)?.isEnabled ?? true
    this.sourceServer.set(key, serverID)
    this.sources.set(key, { key, server, library, enabled, status, problem })
  }

  private serverStatus(serverID: string, status: SourceRow['status'], problem?: string) {
    for (const [key, source] of this.sources) {
      if (this.sourceServer.get(key) === serverID) this.sources.set(key, { ...source, status, problem })
    }
  }

  async signIn() {
    await this.ready
    if (this.pin) this.cancelSignIn(this.pin.id)
    const generation = this.generation
    const { pin, link } = await this.client!.openPin()
    if (generation !== this.generation) throw new LibraryError('Plex sign-in was canceled.')
    const controller = new AbortController()
    this.pin = { id: pin.id, controller }
    void this.finishSignIn(pin.id, pin)
    return { id: pin.id, link }
  }

  private async finishSignIn(id: number, pin: Awaited<ReturnType<PlexAccount['openPin']>>['pin']) {
    const active = this.pin
    if (!active || active.id !== id) return
    try {
      const token = await this.client!.finishPin(pin, active.controller.signal)
      const account = await this.client!.identify(token, active.controller.signal)
      if (this.pin !== active || active.controller.signal.aborted) return
      const reset = this.reset(account.id)
      const generation = this.generation
      await reset
      if (generation !== this.generation) throw new LibraryError('Plex sign-in was canceled.')
      this.pin = undefined
      this.session = { token, account }
      this.emit({ session: this.session, sessionVersion: this.sessionVersion })
      this.publish({ phase: 'opening', accountName: account.name })
      this.emit({ signIn: id })
      void this.refresh().catch(() => {})
    } catch {
      if (this.pin === active) {
        this.pin = undefined
        this.emit({ signIn: id, error: 'Plex couldn’t finish sign-in. Start again.' })
      }
    }
  }

  cancelSignIn(id: number) {
    if (this.pin?.id !== id) return
    this.pin.controller.abort()
    this.pin = undefined
    this.emit({ signIn: id, error: 'Plex sign-in was canceled.' })
  }

  private reset(nextAccount?: string) {
    const account = this.session?.account.id
    this.session = undefined
    this.generation++
    this.lifetime.abort()
    this.lifetime = new AbortController()
    const refresh = this.refreshTask
    const rating = this.ratingTask
    this.refreshTask = undefined
    this.ratingTask = undefined
    this.sections.clear()
    this.playlists.clear()
    this.catalog = undefined
    this.sources.clear()
    this.sourceServer.clear()
    this.servers.clear()
    this.unreachable.clear()
    this.discovery.resolve()
    this.discovery = Promise.withResolvers()
    this.art.clear()
    this.biographies.clear()
    this.lyricsByTrack.clear()
    this.publish({ phase: 'signedOut', accountName: undefined, progress: undefined, revision: this.state.revision + 1 })
    if (this.sharedPlaylists.length) this.rebuild()
    this.resetTask = this.resetTask.catch(() => {}).then(async () => {
      await Promise.allSettled([refresh, rating])
      if (account && account !== nextAccount) await cache.clear(account)
    })
    return this.resetTask
  }

  async signOut() {
    await this.ready.catch(() => {})
    if (this.pin) this.cancelSignIn(this.pin.id)
    this.emit({ session: null, sessionVersion: this.sessionVersion })
    await this.reset()
  }

  async followSession(version: number, session?: Session) {
    await this.ready.catch(() => {})
    this.sessionVersion = version
    if (this.pin) this.cancelSignIn(this.pin.id)
    const reset = this.reset(session?.account.id)
    const generation = this.generation
    await reset
    if (generation !== this.generation || !session) return
    this.session = session
    this.publish({ phase: 'opening', accountName: session.account.name })
    void this.refresh().catch(() => {})
  }

  async refresh() {
    await this.ready
    if (!this.session) return
    if (this.refreshTask) return this.refreshTask
    const session = this.session
    const lifetime = this.lifetime
    const rating = this.ratingTask
    const task = (async () => {
      await rating?.catch(() => {})
      if (!lifetime.signal.aborted) await this.update(session, lifetime.signal)
    })().finally(() => {
      if (this.refreshTask === task) this.refreshTask = undefined
    })
    this.refreshTask = task
    return task
  }

  async networkChanged() {
    await this.ready
    for (const server of this.servers.values()) server.disconnect()
    this.art.clear()
    this.publish()
    await this.refreshTask?.catch(() => {})
    await this.refresh()
  }

  private async update(session: Session, signal: AbortSignal) {
    const { account, token } = session
    this.publish({ phase: this.catalog ? this.state.phase : 'loading' })
    let servers: PlexServer[]
    try {
      servers = await this.client!.servers(token, signal)
    } catch {
      if (signal.aborted) return
      this.discovery.resolve()
      const known = [...new Set(this.sourceServer.values())]
      for (const serverID of known) this.serverStatus(serverID, 'failed', 'Plex servers couldn’t be loaded.')
      this.markUnreachable(known.filter(serverID => !this.servers.get(serverID)?.origin))
      this.publish({ phase: 'ready', progress: undefined })
      throw new LibraryError('Plex servers couldn’t be loaded.')
    }
    if (signal.aborted) return
    const progress = { loaded: 0, total: 0 }
    const active = new Set(servers.map(server => server.id))
    const missing = [...new Set(this.sourceServer.values())].filter(serverID => !active.has(serverID))
    for (const serverID of missing) this.serverStatus(serverID, 'failed', 'This server is missing from your Plex account.')
    for (const serverID of this.servers.keys()) {
      if (!active.has(serverID)) {
        this.servers.delete(serverID)
        this.art.delete(serverID)
      }
    }
    for (const server of servers) this.servers.set(server.id, server)
    this.discovery.resolve()
    this.markUnreachable(missing)
    await Promise.all(servers.map(async server => {
      server.onAddress = origin => {
        if (signal.aborted || this.servers.get(server.id) !== server) return
        if (origin) this.art.set(server.id, server.url(origin, '/photo/:/transcode', { minSize: '1' }))
        else this.art.delete(server.id)
        if (origin && this.unreachable.delete(server.id)) this.rebuild()
        else this.publish()
      }
      server.onUnreachable = () => {
        if (!signal.aborted && this.servers.get(server.id) === server) this.markUnreachable([server.id])
      }
      try {
        const sections = whole(await server.container('/library/sections'))
        if (signal.aborted) return
        const music = sections.filter(item => item?.type === 'artist')
        const keys = new Set(music.map(section => section.key))
        if (keys.size !== music.length || music.some(section => !validScope(section.key))) {
          throw new Error('Plex returned incomplete library sections.')
        }
        const serverKey = `plex:${account.id}:${server.id}`
        const records = music.map(section => ({
          id: section.key, source: {
            key: serverKey + ':' + section.key, serverID: server.id, server: server.name,
            library: safeLabel(section.title, 'Music Library'),
          },
        }))
        this.sources.delete(serverKey)
        this.sourceServer.delete(serverKey)
        this.serverStatus(server.id, 'failed', 'This library is missing from its Plex server.')
        progress.total += records.length
        for (const { source } of records) this.register(source, 'loading')
        this.publish({ progress: { ...progress } })
        const playlistLoad = loadPlaylists(server, serverKey).then(async data => {
          if (signal.aborted) return
          await cache.write(account.id, { playlists: data })
          if (signal.aborted) return
          this.playlists.set(serverKey, data)
          this.rebuild()
        }).catch(() => {})
        await Promise.all(records.map(async ({ id, source }) => {
          try {
            await replaceSection(server, source, id, async section => {
              if (signal.aborted) return
              await cache.write(account.id, { section })
              if (signal.aborted) return
              this.sections.set(section.key, section)
              this.register(source, 'ready')
              this.rebuild()
            })
          } catch {
            if (!signal.aborted) this.register(source, 'failed', 'The library refresh was incomplete.')
          } finally {
            if (!signal.aborted) {
              progress.loaded++
              this.publish({ phase: 'ready', progress: { ...progress } })
            }
          }
        }))
        await playlistLoad
      } catch {
        if (signal.aborted) return
        if (![...this.sourceServer.values()].includes(server.id)) {
          this.register({ key: `plex:${account.id}:${server.id}`, serverID: server.id, server: server.name, library: 'Music' },
            'failed', 'This Plex server can’t be reached.')
        } else this.serverStatus(server.id, 'failed', 'This Plex server can’t be reached.')
      }
    }))
    if (signal.aborted) return
    if (this.catalog?.sourceKeys.join() !== [...this.sources.keys()].join()) this.rebuild()
    this.publish({ phase: 'ready', progress: undefined })
  }

  private markUnreachable(serverIDs: string[]) {
    const known = this.unreachable.size
    for (const serverID of serverIDs) this.unreachable.add(serverID)
    if (this.unreachable.size > known) this.rebuild()
  }

  private get preferences() { return this.preferenceProjection.value }

  private preferencesChanged(browser = false) {
    const flags = new Map(this.preferences.libraryFlags.map(flag => [flag.key, flag.isEnabled]))
    for (const [key, source] of this.sources) this.sources.set(key, { ...source, enabled: flags.get(key) ?? true })
    this.emit({ preferences: this.preferences, browser })
    this.rebuild()
  }

  async activateCloud(scope?: string) {
    await this.ready
    if (scope === this.preferenceProjection.scope) return
    const previous = this.preferences
    const hadSharedPlaylists = this.sharedPlaylists.length > 0
    this.preferenceProjection.activate(scope)
    this.sharedPlaylists = []
    if (hadSharedPlaylists || this.preferences !== previous) this.preferencesChanged()
  }

  async applyCloud(scope: string, settings: CloudPreferences, playlists: SharedPlaylist[], editedThrough: number) {
    await this.ready
    if (scope !== this.preferenceProjection.scope) return
    const settingsChanged = this.preferenceProjection.apply(settings, editedThrough)
    const playlistsChanged = JSON.stringify(playlists) !== JSON.stringify(this.sharedPlaylists)
    this.sharedPlaylists = playlists
    if (settingsChanged) this.preferencesChanged()
    else if (playlistsChanged) this.rebuild()
  }

  async cloudSettings(scope: string, changes: object[]) {
    await this.ready
    if (scope !== this.preferenceProjection.scope) throw new LibraryError('iCloud account changed.')
    return this.rules!<unknown[]>({ cloudSettings: changes })
  }

  async sharedSongs(ids: string[]) {
    await this.ready
    return ids.map(id => {
      const song = this.catalog?.sharedSong(id)
      if (!song) throw new LibraryError('Select a Plex track to add to this playlist.')
      return song
    })
  }

  private editPreferences(change: object) {
    const { changed, edit } = this.preferenceProjection.edit(change)
    if (changed) this.preferencesChanged(!edit)
    if (edit) this.emit(edit)
  }

  async readPreferences() { await this.ready; return this.preferences }
  async mergePreferences(remote: Partial<LibraryPreferences>) {
    await this.ready
    if (this.preferenceProjection.merge(remote)) this.preferencesChanged(!this.preferenceProjection.scope)
    return this.preferences
  }

  async setSourceEnabled(key: string, isEnabled: boolean) {
    await this.ready
    if (this.sources.has(key)) this.editPreferences({ sourceKey: key, isEnabled })
  }

  async setHidden(kind: HideableKind, id: string, isHidden: boolean) {
    await this.ready
    const copies = this.catalog?.copies(id, kind === 'track' ? 'play' : kind) ?? []
    const identities: HiddenMediaMutation['identity'][] = copies.map(({ item, source }) => ({
      kind, itemID: item.ratingKey!, sourceCompositeKey: source,
    }))
    if (identities.length) this.editPreferences({ identities, isHidden })
  }

  albums(query: ListQuery<AlbumSort>) {
    return this.list(lists => isWholeByTitle(query) ? lists.albums : undefined, catalog => catalog.albums(query))
  }
  artists() { return this.list(lists => lists.artists, catalog => catalog.artistRows) }
  tracks(query: ListQuery<TrackSort>) {
    return this.list(lists => isWholeByTitle(query) ? lists.tracks : undefined, catalog => catalog.tracks(query))
  }
  genres() { return this.list(lists => lists.genres, catalog => catalog.genreRows) }
  listPlaylists() { return this.list(lists => lists.playlists, catalog => catalog.playlistRows) }
  async hidden() { await this.ready; return this.catalog?.hidden() ?? { artists: [], albums: [], tracks: [] } }
  async search(text: string) {
    await this.ready
    return this.catalog?.search(text) ?? { artists: [], albums: [], tracks: [], playlists: [] }
  }
  async album(id: string) { await this.ready; return this.catalog?.album(id) }
  async playlist(id: string) { await this.ready; return this.catalog?.playlist(id) }

  async artist(id: string) {
    await this.ready
    const page = this.catalog?.artist(id)
    if (!page) return
    const cached = this.biographies.get(id)
    if (cached) return { ...page, biography: cached }
    const signal = this.lifetime.signal
    for (const media of this.catalog?.copies(id, 'artist') ?? []) {
      try {
        const response = await this.servers.get(media.serverID)?.container('/library/metadata/' + encodeURIComponent(media.item.ratingKey!))
        if (signal.aborted) return
        const biography = response?.Metadata?.[0]?.summary
        if (biography) {
          this.biographies.set(id, biography)
          return { ...page, biography }
        }
      } catch {}
    }
    return page
  }

  async lyrics(id: string) {
    await this.ready
    const known = this.lyricsByTrack.get(id)
    if (known) return known
    const request = this.findLyrics(id)
    this.lyricsByTrack.set(id, request)
    request.catch(() => {
      if (this.lyricsByTrack.get(id) === request) this.lyricsByTrack.delete(id)
    })
    return request
  }

  private async findLyrics(id: string): Promise<LyricLine[]> {
    let unanswered = false
    for (const media of this.catalog?.copies(id, 'play') ?? []) {
      try {
        const server = this.servers.get(media.serverID)
        if (!server) throw new Error('This Plex server isn’t connected.')
        const lines = await loadLyrics(server, media.item.ratingKey!)
        if (lines.length) return lines
      } catch {
        unanswered = true
      }
    }
    if (unanswered) throw new Error('Plex didn’t answer with lyrics.')
    return []
  }

  async setFavorite(id: string, favorite: boolean) {
    await this.ready
    const refresh = this.refreshTask
    const previous = this.ratingTask
    const signal = this.lifetime.signal
    const task = (async () => {
      await Promise.allSettled([refresh, previous])
      if (signal.aborted) return
      const copies = this.catalog?.copies(id, 'rate') ?? []
      if (!copies.length || !this.catalog) throw new LibraryError('This track is no longer in your library.')
      const rating = favorite ? this.catalog.rating.favorite : this.catalog.rating.clear
      const results = await Promise.allSettled(copies.map(async media => {
        await (await this.serverFor(media)).request('/:/rate', {
          key: media.item.ratingKey!, identifier, rating: String(rating),
        }, { method: 'PUT' })
        return media
      }))
      if (signal.aborted) return
      const updated = new Set<string>()
      const changedSections = new Set<Section>()
      const changedPlaylists: PlaylistData[] = []
      for (const result of results) {
        if (result.status !== 'fulfilled') continue
        const { item, source, serverID } = result.value
        item.userRating = rating
        updated.add(serverID + '||' + item.ratingKey)
        const section = this.sections.get(source)
        if (section) changedSections.add(section)
      }
      for (const playlists of this.playlists.values()) {
        let changed = false
        for (const { entries } of playlists.lists) {
          for (const entry of entries) {
            if (!updated.has(playlists.serverID + '||' + entry.ratingKey)) continue
            entry.userRating = rating
            changed = true
          }
        }
        if (changed) changedPlaylists.push(playlists)
      }
      const account = this.session?.account.id
      if (account) {
        await Promise.all([
          ...[...changedSections].map(section => cache.write(account, { section })),
          ...changedPlaylists.map(playlists => cache.write(account, { playlists })),
        ])
      }
      if (signal.aborted) return
      if (updated.size) this.rebuild()
      if (results.some(result => result.status === 'rejected')) throw new LibraryError('Plex couldn’t update every copy of this track.')
    })().finally(() => { if (this.ratingTask === task) this.ratingTask = undefined })
    this.ratingTask = task
    return task
  }

  async playable(id: string) {
    await this.ready
    const track = this.catalog?.track(id)
    if (!track) throw new LibraryError('This track is no longer in your library.')
    if (!this.catalog?.canPlay(id)) throw new LibraryError('This track is hidden or its library is turned off.')
    const generation = this.generation
    const all = this.catalog.copies(id, 'play')
    await Promise.any(all.map(async media => (await this.serverFor(media)).connect()))
      .catch(() => { throw new LibraryError(serverUnreachable) })
    const connected = all.filter(media => this.servers.get(media.serverID)?.origin)
    const copies = await Promise.allSettled(connected.map(async media => ({
      ...await (await this.serverFor(media)).stream(media.item),
      generation, serverID: media.serverID, ratingKey: media.item.ratingKey!,
      key: '/library/metadata/' + encodeURIComponent(media.item.ratingKey!), duration: track.durationSeconds,
    })))
    if (generation !== this.generation) throw new LibraryError('The Plex session changed.')
    const copiesBestFirst = copies.flatMap(result => result.status === 'fulfilled' ? [result.value] : [])
    if (!copiesBestFirst.length) throw new LibraryError(serverUnreachable)
    return { track, copiesBestFirst }
  }

  async report(generation: number, serverID: string, ratingKey: string, key: string, duration: number, event: string, seconds: number) {
    if (generation !== this.generation) return
    await this.servers.get(serverID)?.request('/:/timeline', {
      ratingKey, key, state: event, time: String(Math.round(seconds * 1000)), duration: String(Math.round(duration * 1000)),
      playQueueItemID: ratingKey,
    })
  }

  async scrobble(generation: number, serverID: string, ratingKey: string) {
    if (generation !== this.generation) return
    await this.servers.get(serverID)?.request('/:/scrobble', { key: ratingKey, identifier }, { retry: false })
  }

  private async serverFor(media: Media) {
    if (!this.servers.has(media.serverID)) await this.discovery.promise
    const server = this.servers.get(media.serverID)
    if (!server) throw new LibraryError('This track’s Plex server can’t be reached.')
    return server
  }
}

const port = self as unknown as {
  postMessage(message: unknown): void
  onmessage: (event: MessageEvent) => void
}
const library = new LibraryWorker(event => port.postMessage(event))
const operations = {
  initialize: library.initialize.bind(library),
  signIn: library.signIn.bind(library),
  cancelSignIn: library.cancelSignIn.bind(library),
  signOut: library.signOut.bind(library),
  followSession: library.followSession.bind(library),
  refresh: library.refresh.bind(library),
  networkChanged: library.networkChanged.bind(library),
  setSourceEnabled: library.setSourceEnabled.bind(library),
  setHidden: library.setHidden.bind(library),
  readPreferences: library.readPreferences.bind(library),
  activateCloud: library.activateCloud.bind(library),
  applyCloud: library.applyCloud.bind(library),
  cloudSettings: library.cloudSettings.bind(library),
  sharedSongs: library.sharedSongs.bind(library),
  mergePreferences: library.mergePreferences.bind(library),
  albums: library.albums.bind(library),
  artists: library.artists.bind(library),
  tracks: library.tracks.bind(library),
  genres: library.genres.bind(library),
  playlists: library.listPlaylists.bind(library),
  hidden: library.hidden.bind(library),
  search: library.search.bind(library),
  album: library.album.bind(library),
  artist: library.artist.bind(library),
  playlist: library.playlist.bind(library),
  lyrics: library.lyrics.bind(library),
  setFavorite: library.setFavorite.bind(library),
  playable: library.playable.bind(library),
  report: library.report.bind(library),
  scrobble: library.scrobble.bind(library),
}

export type Operations = typeof operations

port.onmessage = async ({ data }: MessageEvent<{ id: number; method: keyof Operations; args: never[] }>) => {
  const { id, method, args } = data
  try {
    const result = await (operations[method] as (...args: never[]) => unknown)(...args)
    port.postMessage({ id, result })
  } catch (error) {
    const message = error instanceof LibraryError ? error.message : 'The library couldn’t complete this request.'
    port.postMessage({ id, error: message })
  }
}
