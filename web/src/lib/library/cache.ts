import type { AlbumRow, ArtistRow, GenreRow, PlaylistRow, ReleaseFormat, TrackRow } from '../contract'
import type { SavedHubs } from './hubs'
import { completePages, itemID, LibraryError, serverPath, validScope, whole } from './plex'
import type { PlexItem, PlexServer } from './plex'
import { releaseFormats } from './releases'

export interface Section {
  key: string
  serverID: string
  server: string
  library: string
  artists: PlexItem[]
  albums: PlexItem[]
  tracks: PlexItem[]
  genres: PlexItem[]
  releaseFormats?: Record<string, ReleaseFormat>
}

export interface PlaylistData {
  key: string
  serverID: string
  lists: { item: PlexItem; entries: PlexItem[] }[]
}

export interface SavedLists {
  albums: AlbumRow[]
  artists: ArtistRow[]
  tracks: TrackRow[]
  genres: GenreRow[]
  playlists: PlaylistRow[]
}

interface Stored {
  id: string
  account: string
  section?: Section
  playlists?: PlaylistData
  lists?: SavedLists
  home?: SavedHubs
}

const database = 'ensemble-library'
const catalog = 'catalog'
const listsID = (account: string) => 'lists:' + account

function success<T>(request: IDBRequest<T>) {
  return new Promise<T>((resolve, reject) => {
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })
}

export class CatalogCache {
  private database?: Promise<IDBDatabase>

  private open() {
    return this.database ??= new Promise<IDBDatabase>((resolve, reject) => {
      const request = indexedDB.open(database, 1)
      request.onupgradeneeded = () => {
        request.result.createObjectStore(catalog, { keyPath: 'id' }).createIndex('account', 'account')
      }
      request.onsuccess = () => {
        const db = request.result
        db.onversionchange = () => { db.close(); this.database = undefined }
        resolve(db)
      }
      request.onerror = () => reject(request.error)
      request.onblocked = () => reject(new Error('Library storage is busy.'))
    })
  }

  async read(account: string, receive: (value: Stored) => void) {
    try {
      const db = await this.open()
      const prefix = `plex:${account}:`
      const store = db.transaction(catalog).objectStore(catalog)
      const cursor = store.openCursor(IDBKeyRange.bound(prefix, prefix + '\uffff'))
      await new Promise<void>((resolve, reject) => {
        cursor.onerror = () => reject(cursor.error)
        cursor.onsuccess = () => {
          if (!cursor.result) return resolve()
          receive(cursor.result.value)
          cursor.result.continue()
        }
      })
    } catch {}
  }

  async readLists(account: string): Promise<SavedLists | undefined> {
    try {
      const db = await this.open()
      const stored: Stored | undefined = await success(db.transaction(catalog).objectStore(catalog).get(listsID(account)))
      const lists = stored?.lists
      return lists && { ...lists, playlists: lists.playlists.filter(list => list.kind !== 'shared') }
    } catch {
      return undefined
    }
  }

  async write(account: string, value: { section: Section } | { playlists: PlaylistData } | { lists: SavedLists } | { home: SavedHubs }) {
    const key = 'section' in value ? value.section.key : 'playlists' in value ? value.playlists.key
      : 'home' in value ? value.home.key + ':home' : listsID(account)
    try {
      const db = await this.open()
      await this.transaction(db, store => store.put({ ...value, account, id: key }))
    } catch {
      this.database = undefined
    }
  }

  async keepSections(serverKey: string, keys: ReadonlySet<string>) {
    try {
      const db = await this.open()
      await this.transaction(db, store => {
        const cursor = store.openKeyCursor(IDBKeyRange.bound(serverKey + ':', serverKey + ':\uffff'))
        cursor.onsuccess = () => {
          if (!cursor.result) return
          const key = String(cursor.result.primaryKey)
          if (!keys.has(key) && !keys.has(key.replace(/:home$/, ''))) store.delete(key)
          cursor.result.continue()
        }
      })
    } catch {
      this.database = undefined
    }
  }

  async clear(account: string) {
    try {
      const db = await this.open()
      await this.transaction(db, store => {
        const cursor = store.index('account').openKeyCursor(account)
        cursor.onsuccess = () => {
          if (!cursor.result) return
          store.delete(cursor.result.primaryKey)
          cursor.result.continue()
        }
      })
    } catch {
      this.database = undefined
    }
  }

  private transaction(db: IDBDatabase, write: (store: IDBObjectStore) => void) {
    return new Promise<void>((resolve, reject) => {
      const transaction = db.transaction(catalog, 'readwrite')
      transaction.oncomplete = () => resolve()
      transaction.onabort = () => reject(transaction.error)
      write(transaction.objectStore(catalog))
    })
  }
}

const optionalText = (value: unknown) => value == null || typeof value === 'string'
const optionalNumber = (value: unknown) => value == null || (typeof value === 'number' && Number.isFinite(value)
  && value >= -2147483648 && value <= 2147483647)

export function validMetadata(item: PlexItem) {
  if (!serverPath(item.key) || ![
    item.title, item.parentTitle, item.grandparentTitle, item.originalTitle, item.parentRatingKey, item.grandparentRatingKey,
    item.thumb, item.parentThumb, item.grandparentThumb, item.art, item.composite,
  ].every(optionalText) || ![
    item.year, item.leafCount, item.userRating, item.duration, item.index, item.parentIndex, item.viewCount, item.addedAt,
  ].every(optionalNumber) || (item.year != null && !Number.isInteger(item.year))) return
  if (item.Genre != null && (!Array.isArray(item.Genre) || !item.Genre.every(genre => typeof genre?.tag === 'string'))) return
  if (item.Media != null && (!Array.isArray(item.Media) || !item.Media.every(media => media
    && (media.Part == null || (Array.isArray(media.Part)
      && media.Part.every(part => part && optionalText(part.file) && optionalText(part.key))))))) return
  return itemID(item)
}

const genreID = (item: PlexItem) => typeof item.title === 'string' && item.title.trim()
  && typeof item.key === 'string' && item.key.trim() === item.key ? item.key : undefined

export function validSection(section: Section) {
  return typeof section.key === 'string' && typeof section.serverID === 'string' && typeof section.server === 'string'
    && typeof section.library === 'string'
    && [section.artists, section.albums, section.tracks].every(items =>
      Array.isArray(items) && items.every(item => item && validMetadata(item)))
    && Array.isArray(section.genres) && section.genres.every(item => item && genreID(item))
}

export function validPlaylists(data: PlaylistData) {
  return typeof data.key === 'string' && typeof data.serverID === 'string' && Array.isArray(data.lists)
    && data.lists.every(list => list?.item && validMetadata(list.item)
      && Array.isArray(list.entries) && list.entries.every(item => item && validMetadata(item)))
}

export function sameCatalogData(before: unknown, after: unknown): boolean {
  if (before === after) return true
  if (!before || !after || typeof before !== 'object' || typeof after !== 'object') return false
  if (Array.isArray(before)) {
    return Array.isArray(after) && before.length === after.length
      && before.every((item, index) => sameCatalogData(item, after[index]))
  }
  if (Array.isArray(after)) return false
  const left = before as Record<string, unknown>
  const right = after as Record<string, unknown>
  const keys = Object.keys(left)
  return keys.length === Object.keys(right).length
    && keys.every(key => Object.hasOwn(right, key) && sameCatalogData(left[key], right[key]))
}

export async function completeMusicSections(server: Pick<PlexServer, 'container'>) {
  const page = await server.container('/library/sections')
  if (page.Metadata !== undefined) throw new Error('Plex returned incomplete library sections.')
  const sections = whole(page)
  if (new Set(sections.map(section => section?.key)).size !== sections.length
    || sections.some(section => !validScope(section?.key) || !section.type?.trim() || !section.title?.trim())) {
    throw new Error('Plex returned incomplete library sections.')
  }
  return {
    sections: sections.filter(section => section.type === 'artist'),
    complete: page.totalSize !== undefined || Array.isArray(page.Directory),
  }
}

export async function replaceSection(
  server: Pick<PlexServer, 'container'>,
  source: Pick<Section, 'key' | 'serverID' | 'server' | 'library'>,
  sectionID: string,
  commit: (section: Section) => Promise<void>,
  previousFormats?: Section['releaseFormats'],
) {
  const base = '/library/sections/' + encodeURIComponent(sectionID)
  const types = { '8': 'artist', '9': 'album', '10': 'track' } as const
  const read = async (path: string, params: Record<string, string>) => {
    const page = await server.container(base + path, params)
    if (!matchesSection(page, sectionID)) throw new Error('Plex returned data for another library.')
    return page
  }
  const media = (type: keyof typeof types) => completePages(params => read('/all', {
    ...params, type, ...(type === '8' ? {} : { includeMedia: '1', includeElements: 'Media' }),
  }), item => {
    if (!matchesSection(item, sectionID) || (item.type != null && item.type !== types[type])
      || (type === '8' && typeof item.title !== 'string')) return
    return validMetadata(item)
  })
  const [artists, albums, tracks, genres, formats] = await Promise.all([
    media('8'), media('9'), media('10'),
    completePages(params => read('/genre', params), item => matchesSection(item, sectionID) ? genreID(item) : undefined),
    releaseFormats(server, base).catch(() => previousFormats),
  ])
  const found = formats && Object.fromEntries(albums.flatMap(album => {
    const key = album.ratingKey!
    return Object.hasOwn(formats, key) ? [[key, formats[key]]] : []
  }))
  const { key, serverID, server: serverName, library } = source
  await commit({ key, serverID, server: serverName, library, artists, albums, tracks, genres, releaseFormats: found })
}

export function matchesSection(item: { librarySectionID?: number | string }, sectionID: string) {
  return item.librarySectionID === undefined || String(item.librarySectionID) === sectionID
}

type Reader = Pick<PlexServer, 'container'>

async function playlistPages(server: Reader, path: string, query: Record<string, string>,
  identity: (item: PlexItem) => string | undefined, count?: number) {
  let confirmed = false
  let first = true
  const rows = await completePages(async paging => {
    const page = await server.container(path, { ...query, ...paging })
    if (page.Directory !== undefined) throw new Error('Plex returned incomplete playlist metadata.')
    if (!first) return { ...page, totalSize: page.totalSize ?? count }
    first = false
    confirmed = page.totalSize !== undefined || count !== undefined
    return { ...page, totalSize: page.totalSize ?? count ?? page.size }
  }, identity)
  return { rows, confirmed }
}

async function readPlaylistHeaders(server: Reader) {
  const { rows, confirmed } = await playlistPages(server, '/playlists', { playlistType: 'audio' }, item =>
    (item.type === undefined || item.type === 'playlist') && item.key?.startsWith('/playlists/')
      && (item.playlistType === undefined || ['audio', 'video', 'photo'].includes(item.playlistType))
      && typeof item.title === 'string' ? validMetadata(item) : undefined)
  return { headers: rows.filter(item => !item.playlistType || item.playlistType === 'audio'), confirmed }
}

export async function loadPlaylistHeaders(server: Reader) {
  return (await readPlaylistHeaders(server)).headers
}

export async function loadPlaylistEntries(server: Reader, item: PlexItem) {
  const count = Number.isSafeInteger(item.leafCount) && item.leafCount! >= 0 ? item.leafCount : undefined
  let withoutID = 0
  const { rows, confirmed } = await playlistPages(server, `/playlists/${encodeURIComponent(item.ratingKey!)}/items`, {}, entry => {
    if ((entry.type !== undefined && entry.type !== 'track') || !validMetadata(entry)) return
    return entry.playlistItemID == null ? 'row:' + withoutID++ : 'id:' + entry.playlistItemID
  }, count)
  if (!confirmed) throw new Error('Plex returned incomplete playlist items.')
  return rows
}

export async function refreshPlaylists(server: Reader, known: PlaylistData, touched?: ReadonlySet<string>) {
  const { headers, confirmed } = await readPlaylistHeaders(server)
  const prior = new Map(known.lists.map(list => [list.item.ratingKey, list]))
  const lists: PlaylistData['lists'] = []
  const ids = new Set(headers.map(item => item.ratingKey))
  let skipped = false
  for (const item of headers) {
    const previous = prior.get(item.ratingKey)
    prior.delete(item.ratingKey)
    if (previous && touched && !touched.has('*') && !touched.has(item.ratingKey!) && sameCatalogData(previous.item, item)) {
      lists.push(previous)
      continue
    }
    try {
      lists.push({ item, entries: await loadPlaylistEntries(server, item) })
    } catch (error) {
      if (error instanceof LibraryError) throw error
      skipped = true
      if (previous) lists.push(previous)
    }
  }
  if (!confirmed) lists.push(...prior.values())
  const checked = touched?.has('*') ? headers.length > 0 : [...touched ?? []].every(id => ids.has(id))
  return { data: { ...known, lists }, confirmed: !skipped && (confirmed || (!prior.size && checked)) }
}
