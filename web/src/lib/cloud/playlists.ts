import type { SharedPlaylistEdit } from '../contract'
import { positionsAfterMove } from './playlistOrder'
import { sharedPlaylistPrefix } from '../library/shared'
import type { SharedItem, SharedPlaylist, SharedSong } from '../library/shared'
import { AccountCheckError, accountRead, checked, code, field, incomplete, lookup, opaqueKey, zoneRecords } from './transport'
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

function shareTargetZone(result?: ShareResult) {
  return result?.zoneID ?? result?.share?.zoneID ?? result?.rootRecord?.zoneID ?? result?.record?.zoneID
}

function shareZoneID(result?: ShareResult) {
  if (result?.serverErrorCode) return
  const zone = shareTargetZone(result)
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

export interface PendingAdd {
  records: CloudRecord[]
  saved: string[]
  uncertain: string[]
}

export class PlaylistSync {
  private readonly container: Container
  private readonly owner: string
  readonly cache: Record<string, CachedPlaylist>
  private readonly confirm: () => Promise<void>
  private readonly changed: () => void | Promise<void>
  private readonly additions: Record<string, PendingAdd>
  private creation?: { title: string; zoneID: ZoneID; createdAt: number }

  constructor(
    container: Container, owner: string, cache: Record<string, CachedPlaylist>,
    confirm: () => Promise<void>, changed: () => void | Promise<void>,
    additions: Record<string, PendingAdd> = {},
  ) {
    this.container = container
    this.owner = owner
    this.cache = cache
    this.confirm = confirm
    this.changed = changed
    this.additions = additions
  }

  private database(shared: boolean) {
    return shared ? this.container.sharedCloudDatabase : this.container.privateCloudDatabase
  }

  private async load(
    zone: Zone, shared: boolean, readRecords?: Map<string, CloudRecord>,
  ): Promise<CachedPlaylist> {
    const { zoneID } = zone
    const database = this.database(shared)
    const records = readRecords ?? (await zoneRecords(this.confirm, database, zoneID)).records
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
          const share = await lookup(this.confirm, database, zoneID, shareName)
          if (share && ['cloudkit.share', 'cloudkit.zoneshare'].includes(share.recordType)) access = permission(share, this.owner)
        } catch (error) {
          if (error instanceof AccountCheckError) throw error
        }
      }
      canEdit = access === 'READ_WRITE'
    }
    const id = sharedPlaylistPrefix + await opaqueKey(zoneID.zoneName, shared ? zoneID.ownerRecordName! : '')
    return { id, zoneID, title, canEdit, items, shared }
  }

  async refresh(sharedOnly = false) {
    const scopes = sharedOnly ? [true] : [false, true]
    const reports = await Promise.all(scopes.map(async shared => {
      try {
        const response = checked(await accountRead(this.confirm, () => this.database(shared).fetchAllRecordZones()))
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
            const { records } = await zoneRecords(this.confirm, this.database(shared), zone.zoneID)
            const known = Object.values(this.cache).some(list => sameZone(list.zoneID, zone.zoneID))
            if (!shared && !records.size && !known) continue
            entries.push(await this.load(zone, shared, records))
          } catch (error) {
            if (error instanceof AccountCheckError) throw error
            complete = false
          }
        }
        return { shared, entries, complete }
      } catch (error) {
        if (error instanceof AccountCheckError) throw error
        return { shared, entries: [] as CachedPlaylist[], complete: false }
      }
    }))
    await this.confirm()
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
    const target = await this.shareInfo(guid)
    const targetZone = shareTargetZone(target)
    const root = target?.rootRecord ?? target?.record
    const rootIsShare = root && ['cloudkit.share', 'cloudkit.zoneshare'].includes(root.recordType)
    if ((targetZone?.zoneName && !playlistZone(targetZone))
      || (root?.recordType && !rootIsShare && root.recordType !== rootType)) {
      throw new Error('This iCloud link doesn’t open a Shared Playlist.')
    }
    if (!targetZone?.zoneName && root?.recordType !== rootType) {
      throw new Error('iCloud couldn’t confirm that this link opens a Shared Playlist. Try again.')
    }
    await this.confirm()
    let accepted: ZoneID | undefined
    try {
      const response = checked(await accountRead(this.confirm, () => this.container.acceptShares(guid)))
      accepted = shareZoneID(response.results?.[0])
    } catch (error) {
      if (error instanceof AccountCheckError) throw error
    }
    const { loaded } = await this.refresh(true)
    const zone = accepted ?? shareZoneID(target) ?? shareZoneID(await this.shareInfo(guid))
    const joined = zone && loaded.find(playlist => sameZone(playlist.zoneID, zone))
    if (!joined) throw new Error('iCloud could not confirm that you joined this Shared Playlist.')
    return joined.id
  }

  private async shareInfo(guid: string) {
    try {
      const response = checked(await accountRead(this.confirm, () => this.container.fetchRecordInfos(guid)))
      const result = response.results?.[0]
      if (!result?.serverErrorCode) return result
    } catch (error) {
      if (error instanceof AccountCheckError) throw error
    }
  }

  private async currentPlaylist(cached: CachedPlaylist) {
    const database = this.database(cached.shared)
    const zone = cached.shared
      ? checked(await accountRead(this.confirm, () => database.fetchAllRecordZones())).zones?.find(zone =>
        !zone.serverErrorCode && !!zone.zoneID && sameZone(zone.zoneID, cached.zoneID))
      : { zoneID: cached.zoneID }
    if (!zone) throw incomplete()
    const { records } = await zoneRecords(this.confirm, database, zone.zoneID)
    const list = await this.load(zone, cached.shared, records)
    return { database, zone, records, list, root: records.get(rootName)! }
  }

  private async saveRecords(database: Database, zoneID: ZoneID, action: 'create' | 'update', records: CloudRecord[]) {
    for (let start = 0; start < records.length; start += 100) {
      const chunk = records.slice(start, start + 100)
      if (action === 'update' && chunk.some(record => !record.recordChangeTag)) throw incomplete()
      await this.confirm()
      const batch = database.newRecordsBatch({ zoneID, atomic: true })
      for (const record of chunk) batch[action](record)
      const response = checked(await accountRead(this.confirm, () => batch.commit()))
      if (chunk.some(record => !response.records?.some(saved =>
        saved.recordName === record.recordName && saved.recordChangeTag && !saved.serverErrorCode))) throw incomplete()
    }
  }

  async create(rawTitle: string) {
    const title = rawTitle.trim()
    if (!title) throw new Error('Enter a playlist name.')
    const retry = this.creation?.title === title ? this.creation : undefined
    const attempt = retry ?? { title, zoneID: { zoneName: zonePrefix + crypto.randomUUID().toUpperCase() }, createdAt: Date.now() }
    this.creation = attempt
    const { zoneID, createdAt } = attempt
    const database = this.database(false)
    const existing = retry ? await zoneRecords(this.confirm, database, zoneID).catch(error => {
      if (code(error) !== 'ZONE_NOT_FOUND') throw error
    }) : undefined
    if (!existing) {
      await this.confirm()
      const response = checked(await accountRead(this.confirm, () => database.saveRecordZones({ zoneID })))
      if (!response.zones?.some(zone => zone.zoneID?.zoneName === zoneID.zoneName && !zone.serverErrorCode)) throw incomplete()
    }
    const root = existing?.records.get(rootName)
    if (root) {
      if (root.deleted || !supported(root, rootName, rootType) || text(root, 'title') !== title
        || number(root, 'createdAt') !== createdAt) throw incomplete()
    } else {
      await this.saveRecords(database, zoneID, 'create', [{
        recordName: rootName, recordType: rootType,
        fields: { schemaVersion: { value: 1, type: 'INT64' }, title: { value: title }, createdAt: { value: createdAt, type: 'TIMESTAMP' } },
      }])
    }
    const id = sharedPlaylistPrefix + await opaqueKey(zoneID.zoneName, '')
    await this.confirm()
    const list = existing ? await this.load({ zoneID }, false, root ? existing.records : undefined)
      : { id, zoneID, title, canEdit: true, items: [], shared: false }
    await this.confirm()
    this.cache[id] = list
    if (this.creation === attempt) this.creation = undefined
    await this.changed()
    return id
  }

  async edit(id: string, command: SharedPlaylistEdit) {
    const cached = this.cache[id]
    if (!cached) throw new Error('This Shared Playlist is unavailable.')
    if (command.kind === 'delete' || command.kind === 'leave') {
      if (cached.shared !== (command.kind === 'leave')) throw new Error('You don’t have permission for that action.')
      if (cached.shared) await this.leave(cached)
      else {
        const { database, zone } = await this.currentPlaylist(cached)
        await this.confirm()
        const response = checked(await accountRead(this.confirm, () => database.deleteRecordZones(zone.zoneID)))
        if (!response.zones?.some(deleted => deleted.zoneID?.zoneName === zone.zoneID.zoneName && !deleted.serverErrorCode)) {
          throw incomplete()
        }
      }
      await this.confirm()
      delete this.cache[id]
      await this.changed()
      return
    }

    if (!cached.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
    try {
      for (let attempt = 0; ; attempt++) {
        const { database, list, records, root } = await this.currentPlaylist(cached)
        if (!list.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
        const updates = command.kind === 'rename'
          ? [{ ...root, fields: { title: { value: command.title.trim() } } }]
          : positionsAfterMove(list.items, command.itemID, command.afterID).map(({ id, position }) => ({
            ...records.get(id)!, fields: { position: { value: position, type: 'DOUBLE' } },
          }))
        if (command.kind === 'rename' && !command.title.trim()) throw new Error('Enter a playlist name.')
        try {
          await this.saveRecords(database, list.zoneID, 'update', updates)
        } catch (error) {
          if (attempt === 0 && ['CONFLICT', 'NOT_FOUND'].includes(code(error) ?? '')) continue
          throw error
        }
        const current = await this.currentPlaylist(cached)
        await this.confirm()
        this.cache[id] = current.list
        await this.changed()
        return
      }
    } catch (error) {
      if (error instanceof AccountCheckError) throw error
      const latest = await this.currentPlaylist(cached).catch(() => undefined)
      if (latest) {
        await this.confirm()
        this.cache[id] = latest.list
        await this.changed()
      }
      throw error instanceof Error && !code(error) ? error : new Error('iCloud couldn’t confirm the playlist edit. Review it before retrying.')
    }
  }

  private async leave(cached: CachedPlaylist) {
    const { database, zone, root } = await this.currentPlaylist(cached)
    const name = root.share?.recordName ?? zone.share?.recordName
    const share = name && await lookup(this.confirm, database, zone.zoneID, name)
    if (!share || !['cloudkit.share', 'cloudkit.zoneshare'].includes(share.recordType) || !share.recordChangeTag) throw incomplete()
    await this.confirm()
    const batch = database.newRecordsBatch({ zoneID: zone.zoneID })
    const response = checked(await accountRead(this.confirm, () => batch.delete({
      recordName: share.recordName, recordType: share.recordType, recordChangeTag: share.recordChangeTag, fields: {},
    }).commit()))
    if (!response.records?.some(deleted => deleted.recordName === name && !deleted.serverErrorCode)) throw incomplete()
  }

  async invite(id: string) {
    const cached = this.cache[id]
    if (!cached || cached.shared) throw new Error('Only the owner can invite people.')
    const { database, list, records, root } = await this.currentPlaylist(cached)
    const orphans = list.items.flatMap(item => {
      const record = records.get(item.id)!
      if (record.parent?.recordName === rootName) return []
      if (record.parent) throw incomplete()
      return [{ ...record, fields: {}, parent: { recordName: rootName } }]
    })
    await this.saveRecords(database, list.zoneID, 'update', orphans)
    const latest = orphans.length ? (await this.currentPlaylist(cached)).root : root
    await this.confirm()
    const result = await accountRead(this.confirm, () => database.shareWithUI({
      record: latest, zoneID: list.zoneID, shareTitle: list.title,
      supportedAccess: ['PRIVATE'], supportedPermissions: ['READ_WRITE', 'READ_ONLY'],
    }))
    if (result?.share) {
      const current = await this.currentPlaylist(cached)
      await this.confirm()
      this.cache[id] = current.list
      await this.changed()
    }
  }

  async add(id: string, tracks: string[], resolve: () => Promise<SharedSong[]>) {
    if (!tracks.length) return
    if (!this.cache[id]?.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
    const key = JSON.stringify([id, tracks])
    let pending = this.additions[key]
    if (!pending) {
      const songs = await resolve()
      const date = Date.now()
      pending = { records: songs.map((song, index) => encodeItem(song, date + index)), saved: [], uncertain: [] }
      this.additions[key] = pending
    }
    try {
      await this.modify(id, 'create', pending.records, pending)
      delete this.additions[key]
      await this.changed()
    } catch (error) {
      if (error instanceof AccountCheckError) throw error
      const saved = pending.saved.length
      const uncertain = pending.uncertain.length
      if (!saved && !uncertain) {
        delete this.additions[key]
        await this.changed()
        throw error instanceof Error && !code(error) ? error : new Error('iCloud couldn’t add the selected songs. Try again.')
      }
      const remaining = pending.records.length - saved - uncertain
      const progress = [
        saved ? `${saved} added.` : '',
        uncertain ? `iCloud hasn’t confirmed ${uncertain}.` : '',
        remaining ? `${remaining} still to add.` : '',
      ].filter(Boolean).join(' ')
      throw new Error(`${progress} Retry the same selection to finish adding it.`)
    }
  }

  async remove(id: string, ids: string[]) {
    if (!ids.length) return
    const playlist = this.cache[id]
    if (!playlist?.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
    const known = new Set(playlist.items.map(item => item.id))
    if (ids.some(name => !itemID.test(name) || !known.has(name))) throw new Error('A selected playlist entry is unavailable.')
    await this.modify(id, 'delete', [...new Set(ids)])
  }

  private async modify(id: string, action: 'create' | 'delete', requested: CloudRecord[] | string[], pending?: PendingAdd) {
    const cached = this.cache[id]
    if (!cached?.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
    const database = this.database(cached.shared)
    const requestedIDs = requested.map(request => typeof request === 'string' ? request : request.recordName)
    const markSaved = (ids: string[]) => {
      if (!pending || !ids.length) return
      const saved = new Set([...pending.saved, ...ids])
      pending.saved = [...saved]
      pending.uncertain = pending.uncertain.filter(id => !saved.has(id))
      this.changed()
    }
    let failure: { error: unknown } | undefined
    try {
      await this.confirm()
      const { list } = await this.currentPlaylist(cached)
      await this.confirm()
      if (!list.canEdit) throw new Error('You don’t have permission to edit this Shared Playlist.')
      this.cache[id] = list
      this.changed()
      const present = new Set(list.items.map(item => item.id))
      markSaved(requestedIDs.filter(name => present.has(name)))
      const saved = new Set(pending?.saved)
      const records: CloudRecord[] = []
      for (const request of requested) {
        if (typeof request !== 'string') {
          if (!saved.has(request.recordName)) records.push({ ...request, parent: { recordName: rootName } })
          continue
        }
        const record = await lookup(this.confirm, database, list.zoneID, request)
        if (!record) continue
        if (!supported(record, request, itemType) || !record.recordChangeTag) throw incomplete()
        records.push({ recordName: request, recordType: itemType, recordChangeTag: record.recordChangeTag, fields: {} })
      }
      for (let start = 0; start < records.length; start += 100) {
        const chunk = records.slice(start, start + 100)
        const sending = new Set(chunk.map(record => record.recordName).filter(id => !pending?.uncertain.includes(id)))
        if (pending) {
          pending.uncertain.push(...sending)
          await this.changed()
        }
        await this.confirm()
        const batch = database.newRecordsBatch({ zoneID: list.zoneID, atomic: true })
        for (const record of chunk) batch[action](record)
        const response = await accountRead(this.confirm, () => batch.commit())
        if (pending && response.errors?.length) pending.uncertain = pending.uncertain.filter(id => !sending.has(id))
        checked(response)
        if (chunk.some(record => !response.records?.some(saved =>
          saved.recordName === record.recordName && !saved.serverErrorCode))) throw incomplete()
        if (action === 'create') {
          list.items.push(...chunk.map(decodeItem))
          markSaved(chunk.map(record => record.recordName))
        } else {
          const deleted = new Set(chunk.map(record => record.recordName))
          list.items = list.items.filter(item => !deleted.has(item.id))
        }
        this.changed()
      }
    } catch (error) {
      if (error instanceof AccountCheckError) throw error
      failure = { error }
    }
    if (!failure) return
    const { loaded } = await this.refresh()
    const readback = loaded.find(list => list.id === id)
    const present = new Set(readback?.items.map(item => item.id))
    markSaved(requestedIDs.filter(name => present.has(name)))
    if (pending ? pending.saved.length !== requestedIDs.length : !readback || requestedIDs.some(name => present.has(name))) {
      throw failure.error
    }
  }
}
