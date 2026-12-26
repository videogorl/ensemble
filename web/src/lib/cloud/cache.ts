import type { CachedPlaylist, PendingAdd } from './playlists'
import type { PendingEdit, SettingsCache } from './settings'

export interface AccountCache {
  settings: SettingsCache
  playlists: Record<string, CachedPlaylist>
  additions: Record<string, PendingAdd>
}

type PendingKind = 'edits' | 'additions'
type PendingEntry = PendingEdit | PendingAdd

interface PendingRow {
  account: string
  kind: PendingKind
  id: string
  entry: PendingEntry
}

const pendingEntries = ({ settings, additions }: AccountCache): Record<PendingKind, Record<string, PendingEntry>> =>
  ({ edits: settings.pending, additions })
const pendingKey = (kind: PendingKind, id: string) => JSON.stringify([kind, id])
const pendingPath = (key: string) => JSON.parse(key) as [PendingKind, string]

function success<T>(request: IDBRequest<T>) {
  return new Promise<T>((resolve, reject) => {
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })
}

export function readLocal(key: string) {
  try { return localStorage.getItem(key) ?? undefined } catch { return undefined }
}

export function saveLocal(key: string, value?: string) {
  try {
    if (value === undefined) localStorage.removeItem(key)
    else localStorage.setItem(key, value)
  } catch {}
}

export function accountCache() {
  let connection: Promise<IDBDatabase> | undefined
  const transaction = async (mode: IDBTransactionMode) => {
    connection ??= new Promise((resolve, reject) => {
      const request = indexedDB.open('ensemble.icloud', 2)
      request.onupgradeneeded = () => {
        const db = request.result
        if (db.objectStoreNames.contains('accounts')) db.deleteObjectStore('accounts')
        db.createObjectStore('accounts')
        db.createObjectStore('pending', { keyPath: ['account', 'kind', 'id'] })
      }
      request.onsuccess = () => resolve(request.result)
      request.onerror = () => reject(request.error)
      request.onblocked = () => reject(new Error('iCloud cache is unavailable.'))
    })
    return (await connection).transaction(['accounts', 'pending'], mode)
  }

  return {
    async open(account: string) {
      const value: AccountCache = { settings: { values: {}, pending: {} }, playlists: {}, additions: {} }
      let persisted = new Map<string, string>()
      let queue: Promise<void> = Promise.resolve()
      const enqueue = (operation: () => Promise<void>) => queue = queue.then(operation).catch(() => {})

      const adoptPending = () => enqueue(async () => {
        const store = (await transaction('readonly')).objectStore('pending')
        const rows: PendingRow[] = await success(store.getAll(IDBKeyRange.bound([account], [account, []])))
        const stored = new Map(rows.map(row => [pendingKey(row.kind, row.id), row.entry]))
        const pending = pendingEntries(value)
        for (const key of new Set([...persisted.keys(), ...stored.keys()])) {
          const [kind, id] = pendingPath(key)
          const changedHere = JSON.stringify(pending[kind][id]) !== persisted.get(key)
          if (changedHere) continue
          const entry = stored.get(key)
          if (entry) {
            pending[kind][id] = entry
            persisted.set(key, JSON.stringify(entry))
          } else {
            delete pending[kind][id]
            persisted.delete(key)
          }
        }
      })

      const save = () => enqueue(async () => {
        const saving = await transaction('readwrite')
        const completed = new Promise<void>((resolve, reject) => {
          saving.oncomplete = () => resolve()
          saving.onabort = () => reject(saving.error)
        })
        const { settings: { syncToken, values }, playlists } = value
        saving.objectStore('accounts').put({ settings: { syncToken, values }, playlists }, account)
        const store = saving.objectStore('pending')
        const current = new Map<string, string>()
        for (const [kind, entries] of Object.entries(pendingEntries(value)) as [PendingKind, Record<string, PendingEntry>][]) {
          for (const [id, entry] of Object.entries(entries)) {
            const key = pendingKey(kind, id)
            current.set(key, JSON.stringify(entry))
            if (persisted.get(key) !== current.get(key)) store.put({ account, kind, id, entry } satisfies PendingRow)
          }
        }
        for (const key of persisted.keys()) {
          if (!current.has(key)) store.delete([account, ...pendingPath(key)])
        }
        await completed
        persisted = current
      })

      const clear = () => {
        value.settings.values = {}
        value.settings.pending = {}
        delete value.settings.syncToken
        for (const id of Object.keys(value.playlists)) delete value.playlists[id]
        return save()
      }

      try {
        const accounts = (await transaction('readonly')).objectStore('accounts')
        const snapshot: { settings: Omit<SettingsCache, 'pending'>; playlists: AccountCache['playlists'] } | undefined
          = await success(accounts.get(account))
        if (snapshot) {
          Object.assign(value.settings, snapshot.settings)
          value.playlists = snapshot.playlists
        }
      } catch {}
      await adoptPending()
      return { value, save, clear, adoptPending }
    },
  }
}
