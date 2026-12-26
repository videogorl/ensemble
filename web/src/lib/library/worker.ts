import type {
  AlbumSort, ArtistSort, HideableKind, LibraryState, ListQuery, LyricLine, MediaRating,
  Listen, ListeningHistory, PinnedItem, PlaylistCreate, PlexPlaylistEdit, SourceRow, StatsEntry, StatsKind, StatsPeriod, StatsSnapshot, StreamingQuality,
  TrackSort,
} from '../contract'
import { CatalogCache, completeMusicSections, refreshPlaylists, replaceSection, sameCatalogData, validPlaylists, validSection } from './cache'
import type { PlaylistData, SavedLists, Section } from './cache'
import { Catalog, serverUnreachable } from './catalog'
import type { Media } from './catalog'
import { Moods, moodTrackKeys } from './moods'
import { Details } from './details'
import { homeShelves, loadHubs } from './hubs'
import type { Hub } from './hubs'
import { copyInfo } from './info'
import { nearestTracks } from './similarity'
import { loadWaveform } from './waveform'
import { loadTrackRadio } from './stations'
import { LiveUpdates, liveTargets, type Changes } from './live'
import { updateLiveSection } from './liveRefresh'
import { loadLyrics } from './lyrics'
import { identifier, LibraryError, PlexAccount, PlexError, PlexServer, safeLabel } from './plex'
import { earliestPlexPlay, readPlexHistory } from './plexHistory'
import { StatsTotals, shiftDays, statsInterval, statsKinds } from './stats'
import type { HiddenEntry } from './stats'
import { statsInsights } from './statsInsights'
import { createPlexPlaylist, editPlexPlaylist, playlistOwner, PlaylistTasks } from './playlistEdits'
import { PreferenceProjection } from './preferences'
import type { CloudPreferences, HiddenMediaMutation, LibraryPreferences } from './preferences'
import type { Session } from './session'
import { hiddenIdentity } from './shared'
import type { SharedPlaylist } from './shared'
import { plexServerKey, sourceAccount, sourceServerKey } from './source'
import { loadRules } from './wasm'
import type { Rules } from './wasm'

export interface Bootstrap {
  locale: string
  sessions: Session[]
  preferences?: LibraryPreferences
}

interface Connection {
  session: Session
  controller: AbortController
  generation: number
  discovered: PromiseWithResolvers<void>
  cached?: Promise<void>
  refresh?: Promise<void>
  rating?: Promise<void>
  ratingRevision?: number
  progress?: { loaded: number; total: number }
}

type Pin = Awaited<ReturnType<PlexAccount['openPin']>>['pin']

export type WorkerEvent =
  | { state: LibraryState; artwork: [string, string][]; sessionVersion: number }
  | { preferences: LibraryPreferences }
  | { cloudEdit: LibraryPreferences; scope: string; editVersion: number }
  | { pageLoad: number; origin: string }

const cache = new CatalogCache()
const savingPause = 1000
const initial: LibraryState = { phase: 'opening', accounts: [], sources: [], revision: 0 }

const isWholeByTitle = (query: ListQuery<AlbumSort | ArtistSort | TrackSort>) =>
  query.sort === 'title' && !query.descending && !query.genre && !query.favoritesOnly && !query.rated && !query.hideSingles

const plexHistoryLifetime = 30 * 60_000

export class LibraryWorker {
  private readonly connections = new Map<string, Connection>()
  private generation = 0
  private sessionVersion = 0
  private similarityRequest = 0
  private readonly pendingWrites = new Map<string, Set<Promise<void>>>()
  private pin?: { value?: Pin; controller: AbortController; client: PlexAccount }
  private pageLoads = 0
  private readonly pageLoadReplies = new Map<number, (loaded: boolean) => void>()
  private locale = 'en'
  private readonly plexHistory = new Map<string, { server: PlexServer; start: number; end: number; readAt: number; rows: Map<string, Listen> }>()
  private rules?: Rules
  private preferenceProjection!: PreferenceProjection
  private sharedPlaylists: SharedPlaylist[] = []
  private lastHide?: { kind: HideableKind; id: string; identities: HiddenMediaMutation['identity'][] }
  private catalog?: Catalog
  private sections = new Map<string, Section>()
  private playlists = new Map<string, PlaylistData>()
  private readonly playlistTasks = new PlaylistTasks()
  private readonly servers = new Map<string, PlexServer>()
  private readonly unreachable = new Set<string>()
  private readonly hubs = new Map<string, Hub[]>()
  private readonly hubLoads = new Map<string, { server: PlexServer; task: Promise<void> }>()
  private readonly sources = new Map<string, SourceRow>()
  private readonly art = new Map<string, string>()
  private readonly detail = new Details()
  private readonly moodBrowser = new Moods()
  private readonly waveforms = new Map<string, Promise<number[]>>()
  private readonly lyricsByTrack = new Map<string, Promise<LyricLine[]>>()
  private visible = false
  private readonly live = new LiveUpdates((key, changes, signal) => this.applyLive(key, changes, signal))
  private state = initial
  private ready: Promise<void> = Promise.resolve()
  private saved: Promise<SavedLists | undefined> = Promise.resolve(undefined)
  private saving?: ReturnType<typeof setTimeout>

  private readonly emit: (event: WorkerEvent) => void

  constructor(emit: (event: WorkerEvent) => void) {
    this.emit = emit
  }

  initialize(input: Bootstrap) {
    this.ready = this.open(input)
    const [session] = input.sessions
    if (input.sessions.length === 1) {
      this.saved = this.openSaved(session)
      void this.ready.catch(() => {}).then(() => { this.saved = Promise.resolve(undefined) })
    }
    return this.ready
  }

  private async openSaved(session: Session) {
    const lists = await cache.readLists(session.account.id)
    if (!lists?.tracks.length || this.catalog || !this.connections.has(session.account.id)) return
    this.publish({ phase: 'ready' })
    return lists
  }

  private async open(input: Bootstrap) {
    this.locale = input.locale
    for (const session of input.sessions) this.connect(session)
    this.publish({ phase: input.sessions.length ? 'opening' : 'signedOut' })
    this.rules = await loadRules(input.locale)
    const playbackPolicy = this.rules<{ autoplayLookahead: number } | null>({ playbackPolicy: true })
    if (playbackPolicy) this.publish(playbackPolicy)
    this.preferenceProjection = new PreferenceProjection(this.rules, input.preferences)
    await Promise.all([...this.connections.values()].map(connection => this.openCache(connection)))
    try {
      if (this.sections.size || this.playlists.size) this.rebuild()
    } catch {
      this.sections.clear()
      this.playlists.clear()
      this.sources.clear()
    }
    if (this.catalog) this.publish({ phase: 'ready' })
    void this.refresh().catch(() => {})
  }

  private openCache({ session, controller }: Connection) {
    return cache.read(session.account.id, ({ section, playlists, home }) => {
      if (controller.signal.aborted) return
      if (section && validSection(section)) {
        this.sections.set(section.key, section)
        this.register(section, 'waiting')
      }
      if (home && sourceAccount(home.key) === session.account.id && Array.isArray(home.shelves)) {
        this.hubs.set(home.key, home.shelves)
      }
      if (playlists && validPlaylists(playlists)) this.playlists.set(playlists.key, playlists)
    })
  }

  private connect(session: Session, generation = ++this.generation) {
    const connection: Connection = {
      session, controller: new AbortController(), generation, discovered: Promise.withResolvers(),
    }
    this.connections.set(session.account.id, connection)
    return connection
  }

  private client(clientID: string) {
    return new PlexAccount(clientID, origin => new Promise(resolve => {
      this.pageLoadReplies.set(++this.pageLoads, resolve)
      this.emit({ pageLoad: this.pageLoads, origin })
    }))
  }

  private publish(patch: Partial<LibraryState> = {}) {
    const connections = [...this.connections.values()]
    const loads = connections.flatMap(connection => connection.progress ?? [])
    const progress = loads.length ? loads.reduce((sum, next) => ({
      loaded: sum.loaded + next.loaded, total: sum.total + next.total,
    })) : undefined
    this.state = {
      ...this.state, ...patch, accounts: connections.map(({ session }) => session.account),
      sources: [...this.sources.values()], progress,
    }
    this.syncLive()
    this.emit({ state: this.state, artwork: [...this.art], sessionVersion: this.sessionVersion })
  }

  private rebuild(sectionsByKey = this.sections, playlists = this.playlists) {
    const collator = new Intl.Collator(this.locale, { sensitivity: 'accent' })
    const sections = [...sectionsByKey.values()].sort((a, b) => collator.compare(a.server, b.server)
      || collator.compare(a.library, b.library) || collator.compare(a.key, b.key))
    this.catalog = new Catalog(sections, playlists.values(), this.preferences,
      this.rules!, this.locale, [...this.sources.keys()], this.unreachable, this.sharedPlaylists)
    this.sections = sectionsByKey
    this.playlists = playlists
    for (const key of this.hubs.keys()) if (!this.sources.has(key)) this.hubs.delete(key)
    this.publish({ revision: this.state.revision + 1 })
    this.saveLists()
  }

  private saveLists() {
    this.saving ??= setTimeout(() => {
      this.saving = undefined
      const account = this.connections.keys().next().value
      if (account && this.connections.size === 1 && this.catalog) {
        const lists = this.catalog.lists()
        void this.cacheWrite(account, () => cache.write(account, { lists }))
      }
    }, savingPause)
  }

  private cacheWrite(account: string, write: () => Promise<void>) {
    const pending = this.pendingWrites.get(account) ?? new Set<Promise<void>>()
    this.pendingWrites.set(account, pending)
    const task = write().finally(() => {
      pending.delete(task)
      if (!pending.size) this.pendingWrites.delete(account)
    })
    pending.add(task)
    return task
  }

  private async list<Row>(saved: (lists: SavedLists) => Row[] | undefined, current: (catalog: Catalog) => Row[]) {
    const lists = await this.saved
    const rows = lists && saved(lists)
    if (rows) return rows
    await this.ready
    return this.catalog ? current(this.catalog) : []
  }

  private register(section: Pick<Section, 'key' | 'server' | 'library'>, status: SourceRow['status'], problem?: string) {
    const { key, server, library } = section
    const enabled = this.preferenceProjection.isEnabled(key)
    this.sources.set(key, { key, server, library, enabled, status, problem })
  }

  private serverStatus(serverKey: string, status: SourceRow['status'], problem?: string) {
    for (const [key, source] of this.sources) {
      if (sourceServerKey(key) === serverKey) this.sources.set(key, { ...source, status, problem })
    }
  }

  async signIn(clientID: string) {
    this.pin?.controller.abort()
    const client = this.client(clientID)
    const pin: NonNullable<LibraryWorker['pin']> = { client, controller: new AbortController() }
    this.pin = pin
    try {
      const { pin: value, link } = await client.openPin(pin.controller.signal)
      if (this.pin !== pin) throw new LibraryError('Plex sign-in was canceled.')
      pin.value = value
      return { id: value.id, link }
    } catch (error) {
      if (this.pin === pin) this.pin = undefined
      throw error
    }
  }

  async finishSignIn(id: number): Promise<Session> {
    const pin = this.pin
    if (pin?.value?.id !== id) throw new LibraryError('Plex sign-in was canceled.')
    const { client, controller: { signal }, value } = pin
    try {
      const token = await client.finishPin(value, signal)
      const account = await client.identify(token, signal)
      if (signal.aborted) throw new LibraryError('Plex sign-in was canceled.')
      return { token, account, clientID: client.clientID }
    } finally {
      if (this.pin === pin) this.pin = undefined
    }
  }

  cancelSignIn(id?: number) {
    if (id !== undefined && this.pin?.value?.id !== id) return
    this.pin?.controller.abort()
    this.pin = undefined
  }

  async followSessions(version: number, sessions: Session[], forgotten: string[]) {
    if (version <= this.sessionVersion) return
    this.sessionVersion = version
    const next = new Map(sessions.map(session => [session.account.id, session]))
    const generations = new Map<string, number>()
    const removed = new Set(forgotten)
    this.saved = Promise.resolve(undefined)
    for (const [id, connection] of this.connections) {
      const replacement = next.get(id)
      if (replacement?.token === connection.session.token && replacement.clientID === connection.session.clientID) {
        connection.session = replacement
        next.delete(id)
        continue
      }
      connection.controller.abort()
      connection.discovered.resolve()
      this.connections.delete(id)
      for (const key of this.servers.keys()) {
        if (sourceAccount(key) !== id) continue
        this.servers.delete(key)
        this.art.delete(key)
      }
      for (const key of this.unreachable) if (sourceAccount(key) === id) this.unreachable.delete(key)
      if (replacement) {
        generations.set(id, connection.generation)
        continue
      }
      removed.add(id)
      for (const key of this.sources.keys()) {
        if (sourceAccount(key) !== id) continue
        this.sources.delete(key)
        this.sections.delete(key)
      }
      for (const key of this.playlists.keys()) if (sourceAccount(key) === id) this.playlists.delete(key)
    }
    const changed = [...next.values()].map(session => this.connect(session, generations.get(session.account.id)))
    this.waveforms.clear()
    this.lyricsByTrack.clear()
    const clearing = Promise.all([...removed].map(async id => {
      await Promise.allSettled(this.pendingWrites.get(id) ?? [])
      if (!this.connections.has(id)) await cache.clear(id)
    }))
    if (!this.rules) {
      this.publish({ phase: this.connections.size ? 'opening' : 'signedOut' })
      await clearing
      return
    }
    this.rebuild()
    const working = changed.length > 0 || [...this.connections.values()].some(connection => connection.refresh)
    this.publish({
      phase: !this.connections.size ? 'signedOut'
        : working && !this.sections.size && !this.playlists.size ? 'opening' : 'ready',
    })
    for (const connection of changed) {
      connection.cached = this.openCache(connection)
      void this.refreshAccount(connection).catch(() => {})
    }
    await clearing
  }

  async refresh() {
    await this.ready
    const results = await Promise.allSettled([...this.connections.values()].map(connection => this.refreshAccount(connection)))
    if (results.length && results.every(result => result.status === 'rejected')) {
      throw new LibraryError('Plex servers couldn’t be loaded.')
    }
  }

  private refreshAccount(connection: Connection) {
    if (connection.refresh) return connection.refresh
    const { controller: { signal } } = connection
    const rating = connection.rating
    const task = (async () => {
      await Promise.allSettled([rating, connection.cached])
      if (signal.aborted) return
      if (connection.cached) {
        connection.cached = undefined
        if (this.sections.size || this.playlists.size) {
          this.rebuild()
          this.publish({ phase: 'ready' })
        }
      }
      await this.update(connection)
    })().finally(() => {
      connection.refresh = undefined
      connection.progress = undefined
      if (!signal.aborted) {
        if (this.catalog?.sourceKeys.join() !== [...this.sources.keys()].join()) this.rebuild()
        this.publish({ phase: 'ready' })
      }
    })
    connection.refresh = task
    return task
  }

  async networkChanged() {
    await this.ready
    for (const server of this.servers.values()) server.disconnect()
    this.art.clear()
    this.publish()
    await Promise.allSettled([...this.connections.values()].map(connection => connection.refresh))
    await this.refresh()
  }

  private async update(connection: Connection) {
    const { session: { account, token, clientID }, controller: { signal } } = connection
    this.publish({ phase: this.catalog?.trackRows.length ? 'ready' : 'loading' })
    const accountSources = new Set([...this.sources.keys()].flatMap(key => {
      const server = sourceServerKey(key)
      return server && sourceAccount(key) === account.id ? [server] : []
    }))
    const accountProblem = `plex:${account.id}`
    const refreshedSections = new Map<string, Section>()
    let servers: PlexServer[]
    try {
      servers = await this.client(clientID).servers(token, signal)
    } catch (error) {
      if (signal.aborted) return
      connection.discovered.resolve()
      const denied = error instanceof PlexError && (error.status === 401 || error.status === 403)
      const problem = denied ? 'Plex sign-in expired. Connect this account again.' : 'Plex servers couldn’t be loaded.'
      for (const key of accountSources) this.serverStatus(key, 'failed', problem)
      if (!accountSources.size) this.sources.set(accountProblem, {
        key: accountProblem, server: account.name, library: 'Plex', enabled: true, status: 'failed', problem,
      })
      const unavailable = [...accountSources].filter(key => denied || !this.servers.get(key)?.origin)
      for (const key of unavailable) {
        this.servers.delete(key)
        this.art.delete(key)
      }
      this.markUnreachable(unavailable)
      throw new LibraryError(problem)
    }
    if (signal.aborted) return
    this.sources.delete(accountProblem)
    const progress = { loaded: 0, total: 0 }
    connection.progress = progress
    const active = new Set(servers.map(server => plexServerKey(account.id, server.id)))
    const missing = [...accountSources].filter(key => !active.has(key))
    for (const key of missing) {
      this.serverStatus(key, 'failed', 'This server is missing from your Plex account.')
      this.servers.delete(key)
      this.art.delete(key)
    }
    for (const server of servers) this.servers.set(plexServerKey(account.id, server.id), server)
    connection.discovered.resolve()
    this.markUnreachable(missing)
    await Promise.all(servers.map(async server => {
      const serverKey = plexServerKey(account.id, server.id)
      server.onAddress = origin => {
        if (signal.aborted || this.servers.get(serverKey) !== server) return
        if (origin) this.art.set(serverKey, server.url(origin, '/photo/:/transcode', { minSize: '1' }))
        else this.art.delete(serverKey)
        if (origin && this.unreachable.delete(serverKey)) this.rebuild()
        else this.publish()
      }
      server.onUnreachable = () => {
        if (signal.aborted || this.servers.get(serverKey) !== server) return
        this.art.delete(serverKey)
        this.markUnreachable([serverKey])
      }
      try {
        const { sections: music, complete } = await completeMusicSections(server)
        if (signal.aborted) return
        this.sources.delete(serverKey)
        const records = music.map(section => ({
          id: section.key, source: {
            key: serverKey + ':' + section.key, serverID: server.id, server: server.name,
            library: safeLabel(section.title, 'Music Library'),
          },
        }))
        const listed = new Set(records.map(({ source }) => source.key))
        let removed = false
        for (const key of this.sources.keys()) {
          if (!complete || sourceServerKey(key) !== serverKey || listed.has(key)) continue
          if (this.sections.delete(key)) removed = true
          this.hubs.delete(key)
          this.sources.delete(key)
        }
        if (removed) this.rebuild()
        if (complete) await this.cacheWrite(account.id, () => cache.keepSections(serverKey, listed))
        if (signal.aborted) return
        progress.total += records.length
        for (const { source } of records) this.register(source, 'loading')
        this.publish()
        const home = Promise.all(records.map(({ source }) => this.refreshHubs(source.key)))
        const playlistLoad = this.playlistTasks.refresh(serverKey, async current => {
          const known = this.playlists.get(serverKey) ?? { key: serverKey, serverID: server.id, lists: [] }
          const { data } = await refreshPlaylists(server, known)
          if (!current() || signal.aborted || this.servers.get(serverKey) !== server
            || sameCatalogData(this.playlists.get(serverKey), data)) return
          this.rebuild(this.sections, new Map(this.playlists).set(serverKey, data))
          await this.cacheWrite(account.id, () => cache.write(account.id, { playlists: data }))
        }).catch(() => {})
        await Promise.all(records.map(async ({ id, source }) => {
          try {
            await replaceSection(server, source, id, async section => {
              if (signal.aborted) return
              const known = this.sections.get(section.key)
              if (sameCatalogData(known, section)) {
                this.register(source, 'ready')
              } else if (known) {
                refreshedSections.set(section.key, section)
              } else {
                this.rebuild(new Map(this.sections).set(section.key, section))
                this.register(source, 'ready')
                await this.cacheWrite(account.id, () => cache.write(account.id, { section }))
              }
            }, this.sections.get(source.key)?.releaseFormats)
          } catch {
            if (!signal.aborted) this.register(source, 'failed', 'The library refresh was incomplete.')
          } finally {
            if (!signal.aborted) {
              progress.loaded++
              this.publish({ phase: 'ready' })
            }
          }
        }))
        await Promise.all([playlistLoad, home])
      } catch {
        if (signal.aborted) return
        if (![...this.sources.keys()].some(key => sourceServerKey(key) === serverKey)) {
          this.register({ key: serverKey, server: server.name, library: 'Music' },
            'failed', 'This Plex server can’t be reached.')
        } else this.serverStatus(serverKey, 'failed', 'This Plex server can’t be reached.')
      }
    }))
    if (signal.aborted || !refreshedSections.size) return
    try {
      this.rebuild(new Map([...this.sections, ...refreshedSections]))
    } catch {
      for (const section of refreshedSections.values()) this.register(section, 'failed', 'The library refresh was incomplete.')
      return
    }
    for (const section of refreshedSections.values()) this.register(section, 'ready')
    await Promise.all([...refreshedSections.values()].map(section =>
      this.cacheWrite(account.id, () => cache.write(account.id, { section }))))
  }

  setLiveVisible(visible: boolean) {
    this.visible = visible
    this.syncLive()
  }

  private syncLive() {
    this.live.follow(liveTargets(this.sources.values(), key => this.servers.get(key)), this.visible)
  }

  private async applyLive(key: string, changes: Changes, signal: AbortSignal) {
    const account = sourceAccount(key)!
    const connection = this.connections.get(account)
    const server = this.servers.get(key)
    if (!connection || !server) return
    await Promise.allSettled([connection.refresh, connection.rating])
    const ratingRevision = connection.ratingRevision
    const current = () => !signal.aborted && !connection.refresh && this.servers.get(key) === server
    if (!current()) return
    const reader: Pick<PlexServer, 'container'> = {
      container: (path, query) => server.container(path, query, { signal, retry: false, keepAddress: true }),
    }
    for (const [id, items] of changes.sections) {
      if (!current()) return
      const source = key + ':' + id
      if (!this.sources.get(source)?.enabled) { changes.sections.delete(id); continue }
      const known = this.sections.get(source)
      if (!known) continue
      await updateLiveSection(reader, known, id, items, async section => {
        if (!current() || connection.rating || connection.ratingRevision !== ratingRevision
          || this.sections.get(source) !== known || !this.sources.get(source)?.enabled) return
        if (!sameCatalogData(known, section)) {
          this.rebuild(new Map(this.sections).set(source, section))
          await this.cacheWrite(account, () => cache.write(account, { section }))
          if (current()) await this.refreshHubs(source, reader)
        }
        changes.sections.delete(id)
      }).catch(() => {})
    }
    if (changes.playlists.size && current()) {
      await this.playlistTasks.refresh(key, async active => {
        const known = this.playlists.get(key) ?? { key, serverID: server.id, lists: [] }
        const { data, confirmed } = await refreshPlaylists(reader, known, changes.playlists)
        if (!active() || !current()) return
        if (!sameCatalogData(known, data)) {
          this.rebuild(this.sections, new Map(this.playlists).set(key, data))
          await this.cacheWrite(account, () => cache.write(account, { playlists: data }))
        }
        if (confirmed) changes.playlists.clear()
      }).catch(() => {})
    }
  }

  private markUnreachable(serverIDs: string[]) {
    const known = this.unreachable.size
    for (const serverID of serverIDs) this.unreachable.add(serverID)
    if (this.unreachable.size > known) this.rebuild()
  }

  private refreshHubs(key: string, reader?: Pick<PlexServer, 'container'>) {
    const serverKey = sourceServerKey(key)
    const section = key.split(':')[3]
    const server = serverKey && this.servers.get(serverKey)
    if (!server || !section || !this.sources.get(key)?.enabled) return
    const pending = this.hubLoads.get(key)
    if (pending?.server === server) return pending.task
    const task = loadHubs(reader ?? server, section).then(async shelves => {
      if (this.servers.get(serverKey) !== server || !this.sources.has(key) || sameCatalogData(this.hubs.get(key), shelves)) return
      this.hubs.set(key, shelves)
      this.publish({ homeRevision: (this.state.homeRevision ?? 0) + 1 })
      await this.cacheWrite(sourceAccount(key)!, () => cache.write(sourceAccount(key)!, { home: { key, shelves } }))
    }).catch(() => {}).finally(() => {
      if (this.hubLoads.get(key)?.task === task) this.hubLoads.delete(key)
    })
    this.hubLoads.set(key, { server, task })
    return task
  }

  async home() {
    await this.ready
    return homeShelves(this.sources.values(), this.hubs, (kind, id) => this.catalog?.homeItem(kind, id))
  }

  private async history(server: PlexServer, source: string, section: string, start: number, end: number) {
    const kept = this.plexHistory.get(source)
    const known = kept?.server === server && kept.start <= start && kept.end >= end
      && Date.now() - kept.readAt < plexHistoryLifetime ? kept : undefined
    const rows = new Map(known?.rows)
    const last = [...rows.values()].at(-1)
    await readPlexHistory(server, source, section, last ? last.at - 1 : known?.start ?? start, end,
      (row, historyKey) => rows.set(historyKey, row))
    this.plexHistory.set(source, known ? { ...known, rows } : { server, start, end, readAt: Date.now(), rows })
    return rows
  }

  private async plexListens(selected: string | undefined, start: number, end: number) {
    const connections = [...this.connections.values()]
    for (const key of this.plexHistory.keys()) if (!this.sources.has(key)) this.plexHistory.delete(key)
    const sources = [...this.sources.values()].filter(source =>
      source.enabled && source.key.split(':').length === 4 && (!selected || selected === source.key))
    const playsByServer = new Map<string, Set<string>>()
    const listens: Listen[] = []
    const read: { server: PlexServer; section: string }[] = []
    const missing: string[] = []
    const shared = new Set<string>()
    for (const source of sources) {
      const serverKey = sourceServerKey(source.key)!
      const server = this.servers.get(serverKey)
      if (server?.resource.owned === false) {
        shared.add(source.server)
        continue
      }
      const section = source.key.split(':')[3]
      let rows = new Map<string, Listen>()
      try {
        if (server?.resource.owned !== true) throw new Error('Plex history is unavailable.')
        if (start < end) {
          rows = await this.history(server, source.key, section, start, end)
        }
      } catch {
        missing.push(source.key)
        continue
      }
      if (server !== this.servers.get(serverKey) || !this.sources.get(source.key)?.enabled) {
        missing.push(source.key)
        continue
      }
      const seen = playsByServer.get(serverKey) ?? new Set<string>()
      for (const [historyKey, row] of rows) {
        if (seen.has(historyKey) || row.at < start || row.at >= end) continue
        seen.add(historyKey)
        listens.push(row)
      }
      playsByServer.set(serverKey, seen)
      read.push({ server, section })
    }
    if (connections.some(connection => connection.controller.signal.aborted)) throw new Error('The Plex accounts changed.')
    for (const source of this.sources.values()) {
      if (selected || !source.enabled || source.status !== 'failed' || source.key.split(':').length >= 4) continue
      if (this.servers.get(source.key)?.resource.owned === false) shared.add(source.server)
      else missing.push(source.key)
    }
    return { listens, read, missing, shared: [...shared] }
  }

  private async discovered() {
    await this.ready
    await Promise.all([...this.connections.values()].map(connection => connection.discovered.promise))
  }

  async plexStats(periods: StatsPeriod[], selected?: string, clearedAt = -1) {
    await this.discovered()
    const now = new Date()
    const totals = periods.map(period => new StatsTotals(period, false, this.locale, now))
    const intervals = totals.flatMap(total => [total.interval, ...total.before ? [total.before.interval] : []])
    const after = Math.floor(clearedAt) + 1
    const { listens, read, missing, shared } = await this.plexListens(selected,
      Math.max(Math.min(...intervals.map(([from]) => from)), after), Math.max(...intervals.map(([, until]) => until)))
    for (const listen of listens) for (const total of totals) total.add(listen)
    let comparable = !missing.length
    for (const total of totals) {
      if (!comparable || !total.before || total.reachesBack) continue
      const until = shiftDays(total.before.interval[0], 1)
      try {
        for (const { server, section } of read) {
          const first = after < until ? await earliestPlexPlay(server, section, after, until) : undefined
          if (first !== undefined) total.heard(first)
        }
      } catch {
        comparable = false
      }
    }
    const hidden = this.hiddenStats()
    return totals.map(total => this.resolvedStats({
      ...total.snapshot(read.length > 0, missing.length > 0, { hidden, comparable }),
      missing: missing.length ? missing : comparable ? undefined : [], shared: shared.length ? shared : undefined,
    }))
  }

  async recordedStats(history: ListeningHistory, period: StatsPeriod) {
    await this.ready
    const totals = new StatsTotals(period, true, this.locale)
    for (const listen of history.listens) totals.add(listen)
    const [start, end] = totals.interval
    const since = totals.before?.interval[0] ?? start
    const gap = (from: number) => history.unreadable.some(day => !(day + 86_400 <= from) && !(day >= end))
    const comparable = !gap(since)
    return this.resolvedStats({
      ...totals.snapshot(true, gap(start), { hidden: this.hiddenStats(), comparable }), missing: comparable ? undefined : [],
    })
  }

  async plexInsights(period: StatsPeriod, selected?: string, clearedAt = -1) {
    await this.discovered()
    const { listens, missing } = await this.plexListens(selected,
      Math.max(0, Math.floor(clearedAt) + 1), statsInterval({ range: 'allTime', offset: 0 })[1])
    if (missing.length) return { cards: [], missing }
    return this.insights(listens.map(listen => this.described(listen)), period, false)
  }

  async recordedInsights(history: ListeningHistory, period: StatsPeriod) {
    await this.ready
    const [, end] = statsInterval(period)
    if (history.unreadable.some(day => !(day >= end))) return { cards: [], missing: [] }
    return this.insights(history.listens, period, true)
  }

  private described(listen: Listen): Listen {
    const track = listen.track ? this.catalog?.track(`${listen.source}||${listen.track}`) : undefined
    if (!track) return listen
    return { ...listen, genres: track.genres, year: track.albumID ? this.catalog?.album(track.albumID)?.album.year : undefined }
  }

  private insights(listens: Listen[], period: StatsPeriod, measured: boolean) {
    const catalog = this.catalog
    const libraries = Map.groupBy(this.sources.values(), source => source.library)
    const result = statsInsights(listens, period, {
      measured, locale: this.locale,
      hidden: this.hiddenStats(),
      sourceName: key => {
        const source = this.sources.get(key)
        return source && (libraries.get(source.library)!.length > 1 ? `${source.library} (${source.server})` : source.library)
      },
      playlist: (id, source) => {
        const server = sourceServerKey(source)
        const rows = catalog?.playlistRows ?? []
        const found = rows.find(row => row.id === id)
          ?? rows.find(row => row.plexCopies?.some(copy => copy.serverKey === server && copy.id.endsWith(`||${id}`)))
        return found && { id: found.id, title: found.title }
      },
    })
    for (const card of result.cards) {
      for (const row of card.rows) row.item = row.kind && this.statsItem(row.kind, row.copy)
    }
    return result
  }

  private hiddenStats(): HiddenEntry {
    const { catalog } = this
    return (kind, copy) => !!copy && !!catalog?.hidesListening(kind, copy)
  }

  private statsItem(kind: StatsKind, copy: StatsEntry['copy']) {
    const catalog = this.catalog
    if (!catalog || !copy) return
    const id = `${copy.source}||${copy.track}`
    if (kind === 'songs') return catalog.homeItem('track', id)
    const track = catalog.track(id)
    if (kind === 'albums') {
      const album = track?.albumID && catalog.album(track.albumID)?.album
      return album ? { kind: 'album' as const, row: album } : undefined
    }
    const artist = track?.artistID && catalog.artist(track.artistID)?.artist
    return artist ? { kind: 'artist' as const, row: artist } : undefined
  }

  private resolvedStats(snapshot: StatsSnapshot): StatsSnapshot {
    for (const lists of [snapshot.rankings, snapshot.byTime]) {
      if (!lists) continue
      for (const kind of statsKinds) {
        lists[kind] = lists[kind].map(entry => ({ ...entry, item: this.statsItem(kind, entry.copy) }))
      }
    }
    return snapshot
  }

  private get preferences() { return this.preferenceProjection.value }

  private preferencesChanged(browser = false) {
    for (const [key, source] of this.sources) {
      const enabled = this.preferenceProjection.isEnabled(key)
      this.sources.set(key, { ...source, enabled })
      if (enabled && !source.enabled) void this.refreshHubs(key)
    }
    if (browser) this.emit({ preferences: this.preferences })
    this.rebuild()
  }

  async activateCloud(scope?: string) {
    await this.ready
    if (scope === this.preferenceProjection.scope) return
    const previous = this.preferences
    const hadSharedPlaylists = this.sharedPlaylists.length > 0
    this.preferenceProjection.activate(scope)
    this.sharedPlaylists = []
    this.lastHide = undefined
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

  async setSourceEnabled(key: string, isEnabled: boolean) {
    await this.ready
    if (this.sources.has(key)) this.editPreferences({ sourceKey: key, isEnabled })
  }

  async setHidden(kind: HideableKind, id: string, isHidden: boolean) {
    await this.ready
    const shared = kind === 'playlist' ? this.sharedPlaylists.find(list => list.id === id) : undefined
    if (shared) {
      const identity = hiddenIdentity(shared)
      if (identity) this.editPreferences({ identities: [identity], isHidden })
      return
    }
    if (!isHidden) {
      const undo = this.lastHide?.kind === kind && this.lastHide.id === id ? this.lastHide : undefined
      const hidden = this.preferences.hiddenMutations.filter(mutation => mutation.isHidden && mutation.identity.kind === kind)
      const selected = hidden.find(({ identity }) => id === identity.sourceCompositeKey + '||' + identity.itemID)
      const identities = undo?.identities ?? (selected ? hidden.filter(mutation => mutation.modifiedAt === selected.modifiedAt)
        .map(mutation => mutation.identity) : [])
      if (identities.length) this.editPreferences({ identities, isHidden })
      this.lastHide = undefined
      return
    }
    const copies = this.catalog?.copies(id, kind === 'track' ? 'play' : kind) ?? []
    const identities: HiddenMediaMutation['identity'][] = copies.map(({ item, source }) => ({
      kind, itemID: item.ratingKey!, sourceCompositeKey: source,
    }))
    if (identities.length) {
      this.editPreferences({ identities, isHidden })
      this.lastHide = { kind, id, identities }
    }
  }

  albums(query: ListQuery<AlbumSort>) {
    return this.list(lists => isWholeByTitle(query) ? lists.albums : undefined, catalog => catalog.albums(query))
  }
  artists(query?: ListQuery<ArtistSort>) {
    return this.list(lists => !query || isWholeByTitle(query) ? lists.artists : undefined, catalog => catalog.artists(query))
  }
  tracks(query: ListQuery<TrackSort>) {
    return this.list(lists => isWholeByTitle(query) ? lists.tracks : undefined, catalog => catalog.tracks(query))
  }
  genres() { return this.list(lists => lists.genres, catalog => catalog.genreRows) }
  private playlistTracks(trackIDs: string[]) {
    return trackIDs.flatMap(id => {
      const media = this.catalog?.ratingCopy(id)?.media
      return media?.item.ratingKey ? [{ id, serverKey: media.serverKey, ratingKey: media.item.ratingKey }] : []
    })
  }

  async playlistDestinations(trackIDs: string[]) {
    await this.ready
    const enabled = new Set(this.state.sources.filter(source => source.enabled).map(source => sourceServerKey(source.key)))
    const tracks = this.playlistTracks(trackIDs)
    const byServer = Map.groupBy(tracks, track => track.serverKey)
    const source = tracks[0]?.serverKey
    return [...this.servers].flatMap(([key, server]) => {
      const eligible = byServer.get(key) ?? []
      if (!enabled.has(key) || (trackIDs.length && !eligible.length)) return []
      const account = this.connections.get(sourceAccount(key)!)?.session.account
      return account ? [{
        key, label: this.connections.size > 1 ? `${server.name} · ${account.name}` : server.name,
        trackIDs: eligible.map(track => track.id),
      }] : []
    }).sort((a, b) => Number(b.key === source) - Number(a.key === source))
  }

  private async writePlaylist<T>(
    key: string,
    operation: (server: PlexServer, publish: (id: string, value: PlaylistData['lists'][number] | null) => Promise<void>) => Promise<T>,
  ) {
    return this.playlistTasks.run(key, async () => {
      const account = sourceAccount(key)
      const connection = account && this.connections.get(account)
      const server = this.servers.get(key)
      if (!account || !connection || !server || !this.state.sources.some(source => source.enabled && sourceServerKey(source.key) === key)) {
        throw new LibraryError('Connect the Plex account that owns this playlist.')
      }
      return operation(server, async (id, value) => {
        if (connection.controller.signal.aborted || this.connections.get(account) !== connection) {
          throw new LibraryError('The Plex account changed. Refresh before trying again.')
        }
        const current = this.servers.get(key)
        if (!current) throw new LibraryError('The Plex server disconnected. Refresh before trying again.')
        const data = this.playlists.get(key)
        const lists = (data?.lists ?? []).filter(list => list.item.ratingKey !== id)
        if (value) lists.push(value)
        const playlists = { key, serverID: current.id, lists }
        this.rebuild(this.sections, new Map(this.playlists).set(key, playlists))
        await this.cacheWrite(account, () => cache.write(account, { playlists }))
      })
    })
  }

  async createPlaylist({ serverKey, title, trackIDs }: PlaylistCreate) {
    await this.ready
    let listed = false
    return this.writePlaylist(serverKey, async (server, publish) => {
      const keys = this.playlistTracks(trackIDs).filter(track => track.serverKey === serverKey).map(track => track.ratingKey)
      if (trackIDs.length && !keys.length) throw new LibraryError('None of these songs are on that Plex server.')
      const seed = [...this.sections].find(([key, section]) => sourceServerKey(key) === serverKey && section.tracks.length)?.[1]
      const created = await createPlexPlaylist(server, title, [...new Set(keys)], publish, seed?.tracks[0].ratingKey)
      listed = created.listed
      return { id: serverKey + '||' + created.id, skipped: trackIDs.length - keys.length }
    }).finally(() => { if (!listed) void this.refresh().catch(() => {}) })
  }

  async editPlaylist(id: string, command: PlexPlaylistEdit) {
    await this.ready
    const copy = playlistOwner(id)
    if (!copy) throw new LibraryError('The playlist’s Plex account could not be identified.')
    return this.writePlaylist(copy.key, async (server, publish) => {
      const trackIDs = command.kind === 'add' ? command.trackIDs : []
      const keys = this.playlistTracks(trackIDs).filter(track => track.serverKey === copy.key).map(track => track.ratingKey)
      if (command.kind === 'add' && !keys.length) throw new LibraryError('None of these songs are on that playlist’s Plex server.')
      await editPlexPlaylist(server, copy.ratingKey, command, keys, publish)
      return trackIDs.length - keys.length
    })
  }

  async resolvePins(pins: PinnedItem[]) { await this.ready; return this.catalog?.resolvePins(pins) ?? [] }
  listPlaylists() { return this.list(lists => lists.playlists, catalog => catalog.playlistRows) }
  async hidden() { await this.ready; return this.catalog?.hidden ?? { artists: [], albums: [], tracks: [], playlists: [] } }
  async search(text: string, plexServerKeys?: string[]) {
    await this.ready
    return this.catalog?.search(text, plexServerKeys) ?? { artists: [], albums: [], tracks: [], playlists: [] }
  }
  async album(id: string) { await this.ready; return this.catalog?.album(id) }
  async playlist(id: string) { await this.ready; return this.catalog?.playlist(id) }

  async artist(id: string) { await this.ready; return this.catalog?.artist(id) }

  async albumDetails(id: string) {
    await this.ready
    const version = this.sessionVersion
    const value = this.catalog && await this.detail.album(this.catalog, id, media => this.serverFor(media))
    return version === this.sessionVersion ? value : undefined
  }

  async artistDetails(id: string) {
    await this.ready
    const version = this.sessionVersion
    const value = this.catalog && await this.detail.artist(this.catalog, id, media => this.serverFor(media))
    return version === this.sessionVersion ? value : undefined
  }

  async info(kind: HideableKind, id: string) {
    await this.ready
    const version = this.sessionVersion
    const catalog = this.catalog
    if (!catalog) return []
    if (kind === 'playlist') {
      const playlist = catalog.playlist(id)?.playlist
      if (playlist?.kind === 'shared') return [{
        id, library: 'Shared Playlist', trackCount: playlist.trackCount,
        durationSeconds: playlist.durationSeconds, lastPlayedAt: playlist.lastPlayedAt,
      }]
    }
    const exact = kind === 'track' ? catalog.ratingCopy(id)?.media : undefined
    const group = catalog.copies(id, kind === 'track' ? 'play' : kind)
    const copies = exact ? [exact, ...group.filter(copy => copy !== exact)] : group
    const info = await Promise.all(copies.map(media => {
      const { item, source } = media
      const section = this.sections.get(source)
      const row = this.sources.get(source)
      const account = this.connections.get(sourceAccount(source)!)?.session.account
      return copyInfo(kind, item, section, {
        id: source + '||' + item.ratingKey, account: account?.name,
        server: row?.server ?? this.servers.get(media.serverKey)?.name,
        library: row?.library ?? item.librarySectionTitle,
      }, () => this.serverFor(media))
    }))
    return version === this.sessionVersion ? info : []
  }

  async moods() {
    await this.ready
    const version = this.sessionVersion
    const groups = await this.moodBrowser.groups(this.state.sources, this.servers, this.locale)
    return version === this.sessionVersion ? groups.map(([{ id, name }]) => ({ id, name })) : []
  }

  async mood(id: string) {
    await this.ready
    const version = this.sessionVersion
    const groups = await this.moodBrowser.groups(this.state.sources, this.servers, this.locale)
    const copies = groups.find(([mood]) => mood.id === id)
    if (!copies) return
    const results = await Promise.allSettled(copies.map(async copy => ({ copy, keys: await moodTrackKeys(copy) })))
    if (version !== this.sessionVersion) return
    if (results.every(result => result.status === 'rejected')) throw new LibraryError('Couldn’t load songs for this mood.')
    const seen = new Set<string>()
    const tracks = results.flatMap(result => {
      if (result.status !== 'fulfilled') return []
      const { copy, keys } = result.value
      return keys.flatMap(key => {
        const id = this.catalog?.stationTrack(copy.source, key)?.id
        if (!id) return []
        const group = this.catalog?.copies(id, 'play')[0]
        const identity = group ? group.source + '||' + group.item.ratingKey : id
        if (seen.has(identity)) return []
        seen.add(identity)
        return this.catalog?.track(id) ?? []
      })
    })
    return { mood: { id, name: copies[0].name }, tracks }
  }

  async nearestTracks(ids: string[]) {
    await this.ready
    const request = ++this.similarityRequest
    const version = this.sessionVersion
    const catalog = this.catalog
    if (!catalog) return {}
    return nearestTracks(ids.slice(0, 48), catalog, media => this.serverFor(media),
      () => version === this.sessionVersion && request === this.similarityRequest)
  }

  async trackRadio(id: string) {
    await this.ready
    const version = this.sessionVersion
    const media = this.catalog?.ratingCopy(id)?.media
    if (!media || !this.catalog?.canPlay(id)) return []
    const tracks = await loadTrackRadio(await this.serverFor(media), media.item.ratingKey!)
    if (version !== this.sessionVersion) return []
    const others = [...this.sources.keys()].filter(key => key !== media.source && sourceServerKey(key) === media.serverKey)
    return tracks.flatMap(({ ratingKey, sectionID }) => {
      const sources = sectionID == null ? [media.source, ...others] : [`${media.serverKey}:${sectionID}`]
      return sources.map(source => this.catalog?.stationTrack(source, ratingKey)).find(track => track) ?? []
    })
  }

  async waveform(id: string) {
    await this.ready
    const cached = this.waveforms.get(id)
    if (cached) return cached
    const version = this.sessionVersion
    const media = this.catalog?.ratingCopy(id)?.media
    if (!media) return []
    const request = this.serverFor(media).then(server => loadWaveform(server, media.item))
      .then(levels => version === this.sessionVersion ? levels : [])
    if (this.waveforms.size >= 64) this.waveforms.delete(this.waveforms.keys().next().value!)
    this.waveforms.set(id, request)
    void request.catch(() => {
      if (this.waveforms.get(id) === request) this.waveforms.delete(id)
    })
    return request
  }

  async lyrics(id: string) {
    await this.ready
    const known = this.lyricsByTrack.get(id)
    if (known) return known
    const request = this.findLyrics(id)
    if (this.lyricsByTrack.size >= 64) this.lyricsByTrack.delete(this.lyricsByTrack.keys().next().value!)
    this.lyricsByTrack.set(id, request)
    request.catch(() => {
      if (this.lyricsByTrack.get(id) === request) this.lyricsByTrack.delete(id)
    })
    return request
  }

  private async findLyrics(id: string): Promise<LyricLine[]> {
    let unanswered = false
    const exact = this.catalog?.ratingCopy(id)?.media
    const copies = this.catalog?.copies(id, 'play') ?? []
    for (const media of exact ? [exact, ...copies.filter(copy => copy !== exact)] : copies) {
      try {
        const server = this.servers.get(media.serverKey)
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

  setFavorite(id: string, favorite: boolean) {
    return this.setRating(id, favorite ? 'favorite' : 'unrated')
  }

  async setRating(id: string, choice: MediaRating) {
    await this.ready
    const target = this.catalog?.ratingCopy(id)
    if (!target || (target.media.item.type && !['track', 'album'].includes(target.media.item.type))) {
      throw new LibraryError('This item is no longer in your library.')
    }
    const accountID = sourceAccount(target.media.source)!
    const connection = this.connections.get(accountID)
    if (!connection) throw new LibraryError('This Plex account is no longer connected.')
    const { refresh, rating: previous } = connection
    const checkAccount = () => {
      if (this.connections.get(accountID) !== connection) throw new LibraryError('This Plex account changed.')
    }
    const task = (async () => {
      await Promise.allSettled([refresh, previous])
      checkAccount()
      const media = this.catalog?.ratingCopy(target.id)?.media
      if (!media || !this.catalog) throw new LibraryError('This track is no longer in your library.')
      const { item, source, serverKey } = media
      const rating = this.catalog.rating[choice]
      if (!Number.isFinite(rating)) throw new LibraryError('This rating isn’t available.')
      const server = await this.serverFor(media)
      await this.playlistTasks.run(serverKey, async () => {
        checkAccount()
        await server.request('/:/rate', { key: item.ratingKey!, identifier, rating: String(rating) }, { method: 'PUT' })
        checkAccount()
        item.userRating = rating
        item.lastRatedAt = Math.floor(Date.now() / 1000)
        const section = this.sections.get(source)
        const playlists = this.playlists.get(serverKey)
        const entries = playlists?.lists.flatMap(list => list.entries.filter(entry => entry.ratingKey === item.ratingKey))
        for (const entry of entries ?? []) {
          entry.userRating = rating
          entry.lastRatedAt = item.lastRatedAt
        }
        await Promise.all([
          section && this.cacheWrite(accountID, () => cache.write(accountID, { section })),
          playlists && entries?.length && this.cacheWrite(accountID, () => cache.write(accountID, { playlists })),
        ])
        checkAccount()
        this.rebuild()
      })
    })().finally(() => { if (connection.rating === task) connection.rating = undefined })
    connection.ratingRevision = (connection.ratingRevision ?? 0) + 1
    connection.rating = task
    return task
  }

  async playable(id: string, quality?: StreamingQuality) {
    await this.ready
    const track = this.catalog?.track(id)
    if (!track) throw new LibraryError('This track is no longer in your library.')
    if (!this.catalog?.canPlay(id)) throw new LibraryError('This track is hidden or its library is turned off.')
    const all = this.catalog.copies(id, 'play')
    await Promise.any(all.map(async media => (await this.serverFor(media)).connect()))
      .catch(() => { throw new LibraryError(serverUnreachable) })
    const copies = await Promise.allSettled(all.map(async ({ serverKey, item, source }) => {
      const server = this.servers.get(serverKey)
      const accountID = sourceAccount(serverKey)!
      const connection = this.connections.get(accountID)
      if (!server?.origin || !connection) return
      const stream = await server.stream(item, quality)
      if (connection.controller.signal.aborted) return
      return {
        ...stream, track: this.catalog?.track(source + '||' + item.ratingKey), source, accountID,
        generation: connection.generation, serverKey, ratingKey: item.ratingKey!, duration: track.durationSeconds,
      }
    }))
    if (!this.catalog?.canPlay(id)) throw new LibraryError('This track is hidden or its library is turned off.')
    const copiesBestFirst = copies.flatMap(result => {
      const copy = result.status === 'fulfilled' ? result.value : undefined
      return copy && copy.generation === this.connections.get(copy.accountID)?.generation
        && this.catalog?.canPlay(copy.source + '||' + copy.ratingKey) ? [copy] : []
    })
    if (!copiesBestFirst.length) throw new LibraryError(serverUnreachable)
    return { track, copiesBestFirst }
  }

  async report(generation: number, serverKey: string, ratingKey: string, duration: number, event: string, seconds: number) {
    const server = await this.reportingServer(generation, serverKey)
    await server?.request('/:/timeline', {
      ratingKey, key: '/library/metadata/' + encodeURIComponent(ratingKey), state: event, playQueueItemID: ratingKey,
      time: String(Math.round(seconds * 1000)), duration: String(Math.round(duration * 1000)),
    })
  }

  async scrobble(generation: number, serverKey: string, ratingKey: string) {
    const server = await this.reportingServer(generation, serverKey)
    if (!server) return
    await server.request('/:/scrobble', { key: ratingKey, identifier }, { retry: false })
    if (this.servers.get(serverKey) === server) this.publish({ historyRevision: (this.state.historyRevision ?? 0) + 1 })
  }

  private async reportingServer(generation: number, serverKey: string) {
    const accountID = sourceAccount(serverKey)!
    let connection = this.connections.get(accountID)
    while (generation === connection?.generation) {
      const server = this.servers.get(serverKey)
      if (server) return server
      await connection.discovered.promise
      const current = this.connections.get(accountID)
      if (current === connection) return this.servers.get(serverKey)
      connection = current
    }
  }

  pageLoaded(id: number, loaded: boolean) {
    this.pageLoadReplies.get(id)?.(loaded)
    this.pageLoadReplies.delete(id)
  }

  private async serverFor(media: Media) {
    if (!this.servers.has(media.serverKey)) await this.connections.get(sourceAccount(media.serverKey)!)?.discovered.promise
    const server = this.servers.get(media.serverKey)
    if (!server) throw new LibraryError('This track’s Plex server can’t be reached.')
    return server
  }
}

const port = self as unknown as {
  postMessage(message: unknown): void
  onmessage: (event: MessageEvent) => void
}
const library = new LibraryWorker(event => port.postMessage(event))

port.onmessage = async ({ data }: MessageEvent<{ id: number; method: keyof LibraryWorker; args: never[] }>) => {
  const { id, method, args } = data
  try {
    const result = await (library[method] as (...args: never[]) => unknown).apply(library, args)
    port.postMessage({ id, result })
  } catch (error) {
    const message = error instanceof LibraryError ? error.message : 'The library couldn’t complete this request.'
    port.postMessage({ id, error: message })
  }
}
