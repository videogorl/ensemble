import type { HideableKind, Library, Unsubscribe } from '../contract'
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

export interface MergingPreferences {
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

export const emptyPreferences: LibraryPreferences = { hiddenMutations: [], libraryFlags: [] }

export interface LibraryPreferenceSync {
  read(): Promise<LibraryPreferences>
  merge(remote: Partial<LibraryPreferences>): Promise<LibraryPreferences>
  subscribe(listener: (value: LibraryPreferences) => void): Unsubscribe
}

export interface PlexSessionScope {
  readonly account: string | undefined
  readonly current: boolean
  subscribe(listener: () => void): () => void
}

export interface BrowserLibrary extends Library {
  plexSession: PlexSessionScope
  readonly preferences: LibraryPreferenceSync
  readonly cloud: {
    activate(scope?: string): Promise<void>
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

  constructor(private readonly rules: Rules, stored?: LibraryPreferences) {
    if (stored) {
      try { this.browser = this.resolve(emptyPreferences, { remote: stored }) } catch {}
    }
    this.value = this.browser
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

  merge(remote: Partial<LibraryPreferences>) {
    return this.update(this.resolve(this.value, { remote: { ...emptyPreferences, ...remote } }))
  }

  edit(change: object) {
    if (!this.scope) return { changed: this.update(this.resolve(this.value, change)) }
    const delta = this.resolve(emptyPreferences, change)
    const changed = this.merge(delta)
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
