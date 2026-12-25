import type { HideableKind, Library, Unsubscribe } from '../contract'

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

export interface LibraryPreferences {
  hiddenMutations: HiddenMediaMutation[]
  libraryFlags: LibraryFlagEntry[]
}

export const emptyPreferences: LibraryPreferences = { hiddenMutations: [], libraryFlags: [] }

export interface LibraryPreferenceSync {
  read(): Promise<LibraryPreferences>
  merge(remote: Partial<LibraryPreferences>): Promise<LibraryPreferences>
  subscribe(listener: (value: LibraryPreferences) => void): Unsubscribe
}

export interface BrowserLibrary extends Library {
  readonly preferences: LibraryPreferenceSync
}
