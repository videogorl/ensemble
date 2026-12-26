import type { PlexPlaylistEdit } from '../contract'
import { loadPlaylistEntries, loadPlaylistHeaders } from './cache'
import type { PlaylistData } from './cache'
import { identifier, LibraryError, PlexError, whole } from './plex'
import type { PlexItem, PlexServer } from './plex'
import { sourceServerKey } from './source'

type Server = Pick<PlexServer, 'id' | 'container' | 'request'>
type Snapshot = PlaylistData['lists'][number]
type Publish = (id: string, snapshot: Snapshot | null) => Promise<void>

export const canEditPlaylist = (item: PlexItem) =>
  (item.smart === false || item.smart === undefined) && (item.owned === true || item.owned === undefined)
  && (item.readOnly === false || item.readOnly === undefined) && (item.canEdit === true || item.canEdit === undefined)

export const playlistItemID = (item: PlexItem) => {
  const value = item.playlistItemID
  return (typeof value === 'string' || Number.isSafeInteger(value)) && /^\d+$/.test(String(value))
    ? String(value) : undefined
}

export function playlistOwner(id: string) {
  const [key, ratingKey, extra] = id.split('||')
  if (key && ratingKey && extra === undefined && sourceServerKey(key) === key) return { key, ratingKey }
}

export class PlaylistTasks {
  private readonly pending = new Map<string, Promise<unknown>>()
  private readonly refreshes = new Map<string, object>()

  run<T>(key: string, operation: () => Promise<T>): Promise<T> {
    this.refreshes.delete(key)
    const result = (this.pending.get(key) ?? Promise.resolve()).then(operation)
    const settled = result.catch(() => {})
    this.pending.set(key, settled)
    return result.finally(() => {
      if (this.pending.get(key) === settled) this.pending.delete(key)
    })
  }

  async refresh(key: string, load: (current: () => boolean) => Promise<void>) {
    const ticket = {}
    this.refreshes.set(key, ticket)
    const current = () => this.refreshes.get(key) === ticket
    try {
      await this.pending.get(key)
      if (current()) await load(current)
    } finally {
      if (current()) this.refreshes.delete(key)
    }
  }
}

const changed = () => new LibraryError('The playlist changed in Plex. Review it and try again.')
const unconfirmed = () => new LibraryError('Plex couldn’t confirm the change. Refresh the playlist before trying again.')
const title = (value: string) => {
  const trimmed = value.trim()
  if (!trimmed) throw new LibraryError('Enter a playlist name.')
  return trimmed
}
const write = (method: string) => ({ method, retry: false })
const playlistPath = (id: string) => '/playlists/' + encodeURIComponent(id)

function metadata(server: Server, keys: string[]) {
  if (!keys.every(key => /^\d+$/.test(key))) throw new LibraryError('Plex returned invalid song identifiers.')
  return `server://${server.id}/${identifier}/library/metadata/${keys.join(',')}`
}

async function match(server: Server, id: string) {
  return (await loadPlaylistHeaders(server)).find(item => item.ratingKey === id)
}

async function snapshot(server: Server, id: string) {
  const item = await match(server, id)
  if (!item) throw changed()
  return { item, entries: await loadPlaylistEntries(server, item) }
}

async function removeSeed(server: Server, item: PlexItem, seed: string) {
  const entries = await loadPlaylistEntries(server, { ...item, leafCount: 1 })
  const itemID = entries.length === 1 && entries[0].ratingKey === seed ? playlistItemID(entries[0]) : undefined
  if (!itemID) throw changed()
  await server.request(playlistPath(item.ratingKey!) + '/items/' + encodeURIComponent(itemID), {}, write('DELETE'))
}

export async function createPlexPlaylist(server: Server, name: string, keys: string[], publish: Publish, seed?: string) {
  const songs = keys.length ? keys : seed ? [seed] : []
  if (!songs.length) throw new LibraryError('Plex needs at least one song to make a playlist.')
  const query = { title: title(name), type: 'audio', smart: '0', uri: metadata(server, songs) }
  const unanswered = () => new LibraryError('Plex didn’t confirm the new playlist. Check your playlists before trying again.')
  const response = whole(await server.container('/playlists', query, write('POST')).catch(error => {
    if (error instanceof PlexError && error.status >= 400 && error.status < 500 && error.status !== 408) throw error
    throw unanswered()
  }))
  const id = response[0]?.ratingKey
  if (response.length !== 1 || !id) throw unanswered()
  if (!keys.length) await removeSeed(server, response[0], seed!).catch(() => {
    throw new LibraryError(`Plex made “${query.title}” but left one song in it. Remove that song from the playlist.`)
  })
  const current = await snapshot(server, id).catch(() => undefined)
  if (current) await publish(id, current)
  return { id, listed: !!current }
}

export async function editPlexPlaylist(
  server: Server, id: string, edit: PlexPlaylistEdit, keys: string[], publish: Publish,
) {
  const item = await match(server, id)
  if (!item) throw changed()
  if (!canEditPlaylist(item)) throw new LibraryError('This Plex playlist is read-only.')
  const path = playlistPath(id)
  let operation: () => Promise<Response>
  if (edit.kind === 'rename') {
    const name = title(edit.title)
    operation = () => server.request(path, { title: name }, write('PUT'))
  } else if (edit.kind === 'delete') {
    operation = () => server.request(path, {}, write('DELETE'))
  } else {
    const entries = await loadPlaylistEntries(server, item)
    if (edit.kind === 'add') {
      const existing = new Set(entries.map(entry => entry.ratingKey))
      const fresh = [...new Set(keys)].filter(key => !existing.has(key))
      if (!fresh.length) return
      const uri = metadata(server, fresh)
      operation = () => server.request(path + '/items', { uri }, write('PUT'))
    } else {
      const ids = entries.map(playlistItemID)
      const valid = new Set(ids)
      if (valid.has(undefined) || valid.size !== ids.length || !valid.has(edit.itemID)
        || (edit.kind === 'move' && (edit.afterID === edit.itemID || (edit.afterID !== null && !valid.has(edit.afterID))))) {
        await publish(id, { item, entries })
        throw changed()
      }
      const itemPath = path + '/items/' + encodeURIComponent(edit.itemID)
      operation = edit.kind === 'remove'
        ? () => server.request(itemPath, {}, write('DELETE'))
        : () => server.request(itemPath + '/move', edit.afterID === null ? {} : { after: edit.afterID }, write('PUT'))
    }
  }
  try {
    await operation()
  } catch (error) {
    if (error instanceof PlexError && [404, 409, 412].includes(error.status)) {
      const current = await snapshot(server, id).catch(() => undefined)
      if (current) await publish(id, current)
      throw changed()
    }
    throw error
  }
  if (edit.kind === 'delete') {
    await publish(id, null)
  } else {
    const current = await snapshot(server, id).catch(() => { throw unconfirmed() })
    await publish(id, current)
  }
}
