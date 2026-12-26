import { validScope } from './plex'
import type { Account } from './plex'

export interface Session { token: string; account: Account; clientID: string }
interface Sessions { accounts: Session[]; legacyID?: string; epoch: number; cloudOwner?: string | null; revision?: number }

export const sessionsKey = 'ensemble.plex.sessions'
export const legacySessionKey = 'ensemble.plex.session'
const clientKey = 'ensemble.plex.client'

export function parse<Value>(raw: string | null): Value | undefined {
  try { return raw === null ? undefined : JSON.parse(raw) } catch { return undefined }
}

function validSession(value: Partial<Session> | undefined): value is Session {
  return !!value && typeof value.token === 'string' && !!value.token && validScope(value.clientID)
    && validScope(value.account?.id) && typeof value.account?.name === 'string'
}

export function setSession(sessions: Sessions, session: Session): Sessions {
  const id = session.account.id
  const accounts = sessions.accounts.some(existing => existing.account.id === id)
    ? sessions.accounts.map(existing => existing.account.id === id ? session : existing)
    : [...sessions.accounts, session]
  return { ...sessions, accounts, legacyID: sessions.legacyID ?? id }
}

export function removeSession(sessions: Sessions, id?: string): Sessions {
  if (id === undefined) return { ...sessions, accounts: [], legacyID: undefined, epoch: sessions.epoch + 1 }
  const accounts = sessions.accounts.filter(session => session.account.id !== id)
  return { ...sessions, accounts, legacyID: sessions.legacyID === id ? accounts[0]?.account.id : sessions.legacyID }
}

export function bindCloudOwner(sessions: Sessions, owner: string | null, legacyOwner?: string | null): Sessions {
  if (sessions.cloudOwner === owner) return sessions
  const previous = sessions.cloudOwner ?? legacyOwner
  const current = owner === null || (previous && previous !== owner) ? removeSession(sessions) : sessions
  return { ...current, cloudOwner: owner }
}

function legacySession(sessions: Sessions) {
  return sessions.accounts.find(session => session.account.id === sessions.legacyID)
}

export function readStoredSessions(storage: Pick<Storage, 'getItem'>): Sessions {
  const stored = parse<Sessions>(storage.getItem(sessionsKey))
  return stored && Array.isArray(stored.accounts) && stored.accounts.every(validSession)
    && Number.isSafeInteger(stored.epoch) && (stored.revision === undefined || Number.isSafeInteger(stored.revision))
    ? stored : { accounts: [], epoch: 0 }
}

export function restoreCloudOwner(sessions: Sessions, storage: Pick<Storage, 'getItem'>, ownerKey: string) {
  if (!sessions.cloudOwner) return sessions
  const owner = storage.getItem(ownerKey)
  if (owner === sessions.cloudOwner) return sessions
  const legacy = owner && parse<Partial<Session>>(storage.getItem(legacySessionKey))
  const retained = legacy ? sessions.accounts.find(session =>
    session.account.id === legacy.account?.id && session.token === legacy.token) : undefined
  return {
    ...removeSession(sessions), cloudOwner: owner,
    accounts: retained ? [retained] : [], legacyID: retained?.account.id,
  }
}

export function readSessions(storage: Pick<Storage, 'getItem'>, sessions = readStoredSessions(storage)): Sessions {
  const raw = storage.getItem(legacySessionKey)
  const previous = legacySession(sessions)
  if (raw === null) {
    if (!previous) return sessions
    return { ...removeSession(sessions, previous.account.id), legacyID: undefined }
  }
  const legacy = parse<Partial<Session>>(raw)
  if (!legacy || typeof legacy !== 'object') return sessions
  if (previous && legacy.account?.id === previous.account.id && legacy.token === previous.token) return sessions
  const clientID = legacy.clientID ?? parse<string>(storage.getItem(clientKey)) ?? crypto.randomUUID()
  const session = { ...legacy, clientID }
  if (!validSession(session)) return sessions
  const retained = previous && previous.account.id !== session.account.id
    ? removeSession(sessions, previous.account.id)
    : sessions
  return { ...setSession(retained, session), legacyID: session.account.id }
}

export function writeSessions(storage: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>, sessions: Sessions) {
  const legacy = legacySession(sessions)
  if (legacy) {
    const current = parse<Partial<Session>>(storage.getItem(legacySessionKey))
    if (current?.account?.id !== legacy.account.id || current?.token !== legacy.token) {
      storage.setItem(legacySessionKey, JSON.stringify(legacy))
    }
  } else if (storage.getItem(legacySessionKey) !== null) {
    storage.removeItem(legacySessionKey)
  }
  const next = JSON.stringify(sessions)
  if (storage.getItem(sessionsKey) !== next) storage.setItem(sessionsKey, next)
}
