import type { Playable, HideableKind, Library, StreamingQuality, Unsubscribe } from '../contract'
import type { SharedPlaylist, SharedSong } from './shared'
import type { Rules } from './wasm'

export interface HiddenMediaMutation {
  identity: { kind: HideableKind | 'playlist'; itemID: string; sourceCompositeKey: string }
  isHidden: boolean
  modifiedAt: number
  relatedCatalogID?: string
}

export interface LibraryFlagEntry {
  key: string
  isEnabled: boolean
  updatedAt?: number
}

interface MergingPreferences {
  isEnabled: boolean
  mergeArtists: boolean
  mergeAlbums: boolean
  mergeTracks: boolean
  mergePlaylists: boolean
  preferredSourceKeys: string[]
}

export interface LibraryPreferences {
  hiddenMutations: HiddenMediaMutation[]
  libraryFlags: LibraryFlagEntry[]
  mergingPreferences?: MergingPreferences
}

const emptyPreferences: LibraryPreferences = { hiddenMutations: [], libraryFlags: [] }

export interface PlexSessionScope {
  readonly accounts: ReadonlySet<string>
  readonly legacyAccount: string | undefined
  readonly current: boolean
  subscribe(listener: () => void): () => void
}

export type PlexPlayable = Omit<Playable, 'copiesBestFirst'> & {
  copiesBestFirst: (Playable['copiesBestFirst'][number] & { accountID?: string; source?: string; track?: Playable['track'] })[]
}

export interface BrowserLibrary extends Library {
  nearestTracks(ids: string[]): Promise<Record<string, Record<string, number>>>
  plexSession: PlexSessionScope
  playable(trackID: string, quality?: StreamingQuality): Promise<PlexPlayable>
  readonly cloud: {
    activate(scope?: string, owner?: string | null): Promise<void>
    apply(scope: string, preferences: CloudPreferences, playlists: SharedPlaylist[], editedThrough: number): Promise<void>
    settings<T>(scope: string, changes: object[]): Promise<T>
    songs(ids: string[]): Promise<SharedSong[]>
    subscribeEdits(listener: (scope: string, delta: LibraryPreferences, version: number) => void): Unsubscribe
  }
}

export interface CloudPreferences {
  confirmed: Partial<LibraryPreferences>
  pending: Partial<LibraryPreferences>
}

export class PreferenceProjection {
  value = emptyPreferences
  scope?: string
  private browser = emptyPreferences
  private account: CloudPreferences = { confirmed: {}, pending: {} }
  private version = 0
  private hiddenVersion = 0
  private flagVersion = 0
  private readonly rules: Rules

  constructor(rules: Rules, stored?: LibraryPreferences) {
    this.rules = rules
    if (stored) {
      try { this.browser = this.resolve(emptyPreferences, { remote: stored }) } catch {}
    }
    this.value = this.browser
  }

  isEnabled(sourceKey: string) {
    const flagKey = sourceKey.slice(sourceKey.indexOf(':') + 1)
    return this.value.libraryFlags.find(flag => flag.key === flagKey)?.isEnabled ?? true
  }

  activate(scope?: string) {
    this.scope = scope
    this.account = { confirmed: {}, pending: {} }
    this.version = this.hiddenVersion = this.flagVersion = 0
    this.value = this.browser
  }

  apply(preferences: CloudPreferences, editedThrough: number) {
    const { confirmed, pending } = preferences
    if (this.hiddenVersion > editedThrough) {
      delete confirmed.hiddenMutations
      delete pending.hiddenMutations
    }
    if (this.flagVersion > editedThrough) {
      delete confirmed.libraryFlags
      delete pending.libraryFlags
    }
    const account = {
      confirmed: { ...this.account.confirmed, ...confirmed },
      pending: { ...this.account.pending, ...pending },
    }
    if (confirmed.hiddenMutations) delete account.pending.hiddenMutations
    if (confirmed.libraryFlags) delete account.pending.libraryFlags
    if (JSON.stringify(account) === JSON.stringify(this.account)) return false
    this.account = account
    const baseline = { ...this.browser, ...account.confirmed }
    return this.update(this.resolve(baseline, { remote: { ...emptyPreferences, ...account.pending } }))
  }

  edit(change: object) {
    if (!this.scope) return { changed: this.update(this.resolve(this.value, change)) }
    const delta = this.resolve(emptyPreferences, change)
    const changed = this.update(this.resolve(this.value, { remote: delta }))
    const editVersion = ++this.version
    if (delta.hiddenMutations.length) {
      this.account.pending.hiddenMutations = this.value.hiddenMutations
      this.hiddenVersion = editVersion
    }
    if (delta.libraryFlags.length) {
      this.account.pending.libraryFlags = this.value.libraryFlags
      this.flagVersion = editVersion
    }
    return { changed, edit: { cloudEdit: delta, scope: this.scope, editVersion } }
  }

  private resolve(local: LibraryPreferences, change: object) {
    return this.rules<LibraryPreferences>({ settings: { local, ...change } })
  }

  private update(value: LibraryPreferences) {
    const changed = JSON.stringify(value) !== JSON.stringify(this.value)
    this.value = value
    if (!this.scope) this.browser = value
    return changed
  }
}
