import type { SharedItem, SharedPlaylist, SharedSong } from '../library/shared'
import { checked, field, incomplete, lookup, opaqueKey, zoneRecords } from './transport'
import type { CloudRecord, Container, Database, ShareResult, Zone, ZoneID } from './transport'

const itemID = /^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/
const rootName = 'playlist'
const rootType = 'CloudPlaylist'
const itemType = 'CloudPlaylistItem'
const zoneShare = 'cloudkit.zoneshare'
const zonePrefix = 'CloudPlaylist-'

export interface CachedPlaylist extends SharedPlaylist {
  zoneID: ZoneID
  shared: boolean
}

const playlistZone = (zone: ZoneID) => zone.zoneName.startsWith(zonePrefix)
  && itemID.test(zone.zoneName.slice(zonePrefix.length))
const sameZone = (a: ZoneID, b: ZoneID) => a.zoneName === b.zoneName && a.ownerRecordName === b.ownerRecordName

function shareZoneID(result?: ShareResult) {
  if (result?.serverErrorCode) return
  const zone = result?.zoneID ?? result?.share?.zoneID ?? result?.rootRecord?.zoneID ?? result?.record?.zoneID
  const ownerRecordName = result?.ownerIdentity?.userRecordName ?? zone?.ownerRecordName
  if (zone && ownerRecordName) return { zoneName: zone.zoneName, ownerRecordName }
}

export function personalKey(playlist: CachedPlaylist) {
  const uuid = playlist.zoneID.zoneName.slice(zonePrefix.length)
  return playlist.shared ? uuid + '/' + playlist.zoneID.ownerRecordName : uuid
}

function supported(record: CloudRecord, name: string, type: string) {
  const schema = field(record, 'schemaVersion')
  return record.recordName === name && record.recordType === type && typeof schema === 'number' && Number.isInteger(schema) && schema <= 1
}

function text(record: CloudRecord, name: string) {
  const value = field(record, name)
  return typeof value === 'string' ? value : undefined
}

function number(record: CloudRecord, name: string) {
  const value = field(record, name)
  return typeof value === 'number' && Number.isFinite(value) ? value : undefined
}

function integer(record: CloudRecord, name: string) {
  const value = number(record, name)
  return value !== undefined && Number.isSafeInteger(value) && Math.abs(value) <= 2_147_483_647 ? value : undefined
}

function decodeItem(record: CloudRecord): SharedItem {
  const title = text(record, 'title')
  const addedAt = number(record, 'addedAt')
  if (!itemID.test(record.recordName) || !supported(record, record.recordName, itemType)
    || title === undefined || addedAt === undefined) throw incomplete()
  return {
    id: record.recordName, title, addedAt, artist: text(record, 'artist'), album: text(record, 'album'),
    trackNumber: integer(record, 'trackNumber'), discNumber: integer(record, 'discNumber'),
    durationMs: integer(record, 'durationMs'), position: number(record, 'position'),
    plexServerID: text(record, 'plexServerID'), plexRatingKey: text(record, 'plexRatingKey'),
    appleCatalogID: text(record, 'appleCatalogID'), appleLibraryID: text(record, 'appleLibraryID'),
  }
}

function encodeItem(song: SharedSong, addedAt: number): CloudRecord {
  const record: CloudRecord = {
    recordName: crypto.randomUUID().toUpperCase(),
    recordType: itemType,
    parent: { recordName: rootName },
    fields: {
      schemaVersion: { value: 1, type: 'INT64' },
      addedAt: { value: addedAt, type: 'TIMESTAMP' },
      title: { value: song.title },
    },
  }
  for (const key of ['artist', 'album', 'plexServerID', 'plexRatingKey'] as const) {
    if (song[key]) record.fields[key] = { value: song[key] }
  }
  for (const key of ['trackNumber', 'discNumber', 'durationMs'] as const) {
    if ((song[key] ?? 0) > 0) record.fields[key] = { value: song[key], type: 'INT64' }
  }
  return record
}

function permission(record: Pick<CloudRecord, 'currentUserParticipant' | 'participants'> | undefined, owner: string) {
  const participant = record?.currentUserParticipant
    ?? record?.participants?.find(person => person.userIdentity?.userRecordName === owner)
  return participant?.permission ?? participant?.participantPermission
}

export class PlaylistSync {
  private readonly container: Container
  private readonly owner: string
  readonly cache: Record<string, CachedPlaylist>
  private readonly confirm: () => Promise<void>
  private readonly changed: () => void

  constructor(
    container: Container, owner: string, cache: Record<string, CachedPlaylist>,
    confirm: () => Promise<void>, changed: () => void,
  ) {
    this.container = container
    this.owner = owner
    this.cache = cache
    this.confirm = confirm
    this.changed = changed
  }

  private database(shared: boolean) {
    return shared ? this.container.sharedCloudDatabase : this.container.privateCloudDatabase
  }

  private async load(zone: Zone, shared: boolean): Promise<CachedPlaylist> {
    const { zoneID } = zone
    const database = this.database(shared)
    const { records } = await zoneRecords(database, zoneID)
    const root = records.get(rootName)
    if (!root || root.deleted || !supported(root, rootName, rootType)) throw incomplete()
    const title = text(root, 'title')
    if (title === undefined || number(root, 'createdAt') === undefined) throw incomplete()
    const items = [...records.values()].filter(record => !record.deleted && record.recordType === itemType).map(decodeItem)
    let canEdit = !shared
    if (shared) {
      const shareName = zone.share?.recordName ?? [...records.values()].find(record =>
        !record.deleted && ['cloudkit.share', 'cloudkit.zoneshare'].includes(record.recordType))?.recordName ?? zoneShare
      let access = permission(zone, this.owner) ?? permission(records.get(shareName), this.owner)
      if (!access) {
        try {
          const share = await lookup(database, zoneID, shareName)
          if (share && ['cloudkit.share', 'cloudkit.zoneshare'].includes(share.recordType)) access = permission(share, this.owner)
        } catch {}
      }
      canEdit = access === 'READ_WRITE'
    }
    const id = 'shared:' + await opaqueKey(zoneID.zoneName, shared ? zoneID.ownerRecordName! : '')
    return { id, zoneID, title, canEdit, items, shared }
  }

  async refresh(sharedOnly = false) {
    const scopes = sharedOnly ? [true] : [false, true]
    const reports = await Promise.all(scopes.map(async shared => {
      try {
        const response = checked(await this.database(shared).fetchAllRecordZones())
        if (!Array.isArray(response.zones) || response.moreComing
          || response.zones.some(zone => !zone.zoneID?.zoneName || zone.serverErrorCode)) throw incomplete()
        const zones = response.zones.filter(({ zoneID }) => playlistZone(zoneID))
        if (shared && zones.some(({ zoneID }) => !zoneID.ownerRecordName || zoneID.ownerRecordName === this.owner)) {
          throw incomplete()
        }
        const entries: CachedPlaylist[] = []
        let complete = true
        for (const zone of zones) {
          try {
            entries.push(await this.load(zone, shared))
          } catch {
            complete = false
          }
        }
        return { shared, entries, complete }
      } catch {
        return { shared, entries: [] as CachedPlaylist[], complete: false }
      }
    }))
    const complete = reports.every(report => report.complete)
    const loaded = reports.flatMap(report => report.entries)
    if (complete) {
      const ids = new Set(loaded.map(list => list.id))
      for (const [id, list] of Object.entries(this.cache)) {
        if ((!sharedOnly || list.shared) && !ids.has(id)) delete this.cache[id]
      }
    }
    for (const playlist of loaded) this.cache[playlist.id] = playlist
    this.changed()
    return { complete, loaded }
  }

  async openShareLink(link: string) {
    let url: URL
    try { url = new URL(link) } catch { throw new Error('Paste a valid iCloud share link.') }
    const guid = /^\/share\/([\w-]+)\/?$/.exec(url.pathname)?.[1]
    if (url.protocol !== 'https:' || url.hostname !== 'www.icloud.com' || !guid) {
      throw new Error('Paste a valid iCloud share link.')
    }
    const target = await this.shareZone(guid)
    try { await this.confirm() } catch { throw new Error('Sign in to iCloud again to join this Shared Playlist.') }
    let accepted: ZoneID | undefined
    try {
      const response = checked(await this.container.acceptShares(guid))
      accepted = shareZoneID(response.results?.[0])
    } catch {}
    const { loaded } = await this.refresh(true)
    const zone = accepted ?? target ?? await this.shareZone(guid)
    const joined = zone && loaded.find(playlist => sameZone(playlist.zoneID, zone))
    if (!joined) throw new Error('iCloud could not confirm that you joined this Shared Playlist.')
    return joined.id
  }

  private async shareZone(guid: string) {
    try {
      const response = checked(await this.container.fetchRecordInfos(guid))
      return shareZoneID(response.results?.[0])
    } catch {
      return undefined
    }
  }

  async add(id: string, songs: SharedSong[]) {
    if (!songs.length) return
    const date = Date.now()
    await this.modify(id, 'create', songs.map((song, index) => encodeItem(song, date + index)))
  }

  async remove(id: string, ids: string[]) {
    if (!ids.length) return
    const playlist = this.cache[id]
    if (!playlist?.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
    const known = new Set(playlist.items.map(item => item.id))
    if (ids.some(name => !itemID.test(name) || !known.has(name))) throw new Error('A selected playlist entry is unavailable.')
    await this.modify(id, 'delete', [...new Set(ids)])
  }

  private async modify(id: string, action: 'create' | 'delete', requested: CloudRecord[] | string[]) {
    const cached = this.cache[id]
    if (!cached?.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
    const database = this.database(cached.shared)
    const requestedIDs = requested.map(request => typeof request === 'string' ? request : request.recordName)
    let failure: { error: unknown } | undefined
    try {
      await this.confirm()
      const zone = cached.shared
        ? checked(await database.fetchAllRecordZones()).zones?.find(zone => sameZone(zone.zoneID, cached.zoneID))
        : { zoneID: cached.zoneID }
      if (!zone) throw incomplete()
      const list = await this.load(zone, cached.shared)
      if (!list.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
      this.cache[id] = list
      this.changed()
      const records: CloudRecord[] = []
      for (const request of requested) {
        if (typeof request !== 'string') {
          records.push(request)
          continue
        }
        const record = await lookup(database, list.zoneID, request)
        if (!record) continue
        if (!supported(record, request, itemType) || !record.recordChangeTag) throw incomplete()
        records.push({ recordName: request, recordType: itemType, recordChangeTag: record.recordChangeTag, fields: {} })
      }
      for (let start = 0; start < records.length; start += 100) {
        await this.confirm()
        const batch = database.newRecordsBatch({ zoneID: list.zoneID, atomic: true })
        const chunk = records.slice(start, start + 100)
        for (const record of chunk) batch[action](record)
        const response = checked(await batch.commit())
        if (chunk.some(record => !response.records?.some(saved =>
          saved.recordName === record.recordName && !saved.serverErrorCode))) throw incomplete()
        if (action === 'create') list.items.push(...chunk.map(decodeItem))
        else {
          const deleted = new Set(chunk.map(record => record.recordName))
          list.items = list.items.filter(item => !deleted.has(item.id))
        }
        this.changed()
      }
    } catch (error) {
      failure = { error }
    }
    const { loaded } = await this.refresh()
    if (!failure) return
    const readback = loaded.find(list => list.id === id)
    const present = new Set(readback?.items.map(item => item.id))
    if (!readback || !requestedIDs.every(recordName => present.has(recordName) === (action === 'create'))) {
      throw failure.error
    }
  }
}
