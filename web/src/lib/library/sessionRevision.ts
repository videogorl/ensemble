import { readStoredSessions } from './session'

const databaseName = 'ensemble-plex-session-revision'
const storeName = 'revision'
const revisionKey = 'sessions'
const visibilityTimeout = 1000

export class SessionRevision {
  private database?: Promise<IDBDatabase>

  private open() {
    return this.database ??= new Promise<IDBDatabase>((resolve, reject) => {
      const request = indexedDB.open(databaseName, 1)
      request.onupgradeneeded = () => request.result.createObjectStore(storeName)
      request.onsuccess = () => {
        const db = request.result
        db.onversionchange = () => { db.close(); this.database = undefined }
        resolve(db)
      }
      request.onerror = () => reject(request.error)
      request.onblocked = () => reject(new Error('Plex session storage is busy.'))
    })
  }

  async read(): Promise<number | undefined> {
    try {
      const db = await this.open()
      const transaction = db.transaction(storeName)
      const request = transaction.objectStore(storeName).get(revisionKey)
      return await new Promise<number>((resolve, reject) => {
        request.onsuccess = () => resolve(request.result ?? 0)
        transaction.onabort = () => reject(transaction.error)
      })
    } catch {
      return undefined
    }
  }

  async reserve(revision: number) {
    try {
      const db = await this.open()
      const transaction = db.transaction(storeName, 'readwrite')
      transaction.objectStore(storeName).put(revision, revisionKey)
      await new Promise<void>((resolve, reject) => {
        transaction.oncomplete = () => resolve()
        transaction.onabort = () => reject(transaction.error)
      })
    } catch {}
  }
}

export async function visibleSessions(
  storage: Pick<Storage, 'getItem'>,
  revision?: number,
  ownerKey?: string,
  events: EventTarget = window,
) {
  const read = () => readStoredSessions(storage)
  const stale = (sessions: ReturnType<typeof read>) => revision !== undefined && (
    (sessions.revision ?? 0) < revision
    || (ownerKey && sessions.cloudOwner && storage.getItem(ownerKey) !== sessions.cloudOwner)
  )
  const initial = read()
  if (!stale(initial)) return initial

  return new Promise<ReturnType<typeof read>>((resolve, reject) => {
    const finish = () => {
      deadline.removeEventListener('abort', expired)
      events.removeEventListener('storage', changed)
    }
    const check = (expired = false) => {
      try {
        const sessions = read()
        if (!expired && stale(sessions)) return
        finish()
        resolve(sessions)
      } catch (error) {
        finish()
        reject(error)
      }
    }
    const changed = () => check()
    const expired = () => check(true)
    const deadline = AbortSignal.timeout(visibilityTimeout)
    events.addEventListener('storage', changed)
    deadline.addEventListener('abort', expired, { once: true })
  })
}
