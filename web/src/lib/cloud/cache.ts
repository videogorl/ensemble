import type { CachedPlaylist, PendingAdd } from './playlists'
import type { SettingsCache } from './settings'

export interface AccountCache {
  settings: SettingsCache
  playlists: Record<string, CachedPlaylist>
  additions?: Record<string, PendingAdd>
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
  const store = (mode: IDBTransactionMode) => {
    connection ??= new Promise((resolve, reject) => {
      const request = indexedDB.open('ensemble.icloud', 1)
      request.onupgradeneeded = () => request.result.createObjectStore('accounts')
      request.onsuccess = () => resolve(request.result)
      request.onerror = () => reject(request.error)
      request.onblocked = () => reject(new Error('iCloud cache is unavailable.'))
    })
    return connection.then(db => db.transaction('accounts', mode).objectStore('accounts'))
  }
  return {
    async read(key: string): Promise<AccountCache> {
      try {
        const accounts = await store('readonly')
        const saved = await new Promise<AccountCache | undefined>((resolve, reject) => {
          const request = accounts.get(key)
          request.onsuccess = () => resolve(request.result)
          request.onerror = () => reject(request.error)
        })
        if (saved) return saved
      } catch {}
      return { settings: { values: {}, pending: {} }, playlists: {} }
    },
    async save(key: string, value: AccountCache) {
      try {
        const accounts = await store('readwrite')
        await new Promise<void>((resolve, reject) => {
          const transaction = accounts.transaction
          transaction.oncomplete = () => resolve()
          transaction.onabort = () => reject(transaction.error)
          accounts.put(value, key)
        })
      } catch {}
    },
  }
}
