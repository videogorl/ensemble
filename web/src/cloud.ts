import { rememberSensitive } from './plex'
import { runRules } from './rules'
import type { Playable } from './plex'

type Field = { value: unknown; type?: string }
type Zone = { zoneName: string; ownerRecordName?: string }
type Record = {
  recordName: string
  recordType: string
  recordChangeTag?: string
  parent?: { recordName: string }
  fields: { [key: string]: Field | undefined }
}

interface Response {
  errors: { serverErrorCode?: string }[]
  records: Record[]
  zones: { zoneID: Zone }[]
}

interface Batch {
  create(record: Record): Batch
  update(record: Record): Batch
  delete(record: Record): Batch
  commit(): Promise<Response>
}

interface Database {
  fetchAllRecordZones(): Promise<Response>
  fetchRecords(name: string, options: { zoneID: Zone }): Promise<Response>
  newRecordsBatch(options: { zoneID: Zone }): Batch
}

interface User {
  userRecordName: string
}

interface Container {
  setUpAuth(): Promise<User | null>
  acceptShares(shortGUIDs: string): Promise<Response>
  whenUserSignsIn(): Promise<User>
  whenUserSignsOut(): Promise<void>
  privateCloudDatabase: Database
  sharedCloudDatabase: Database
}

interface CloudKit {
  configure(config: {
    locale: string
    containers: {
      containerIdentifier: string
      environment: 'development'
      apiTokenAuth: { apiToken: string; persist: boolean }
    }[]
  }): void
  getDefaultContainer(): Container
}

const token = import.meta.env.VITE_CLOUDKIT_API_TOKEN?.trim()
const containerIdentifier = import.meta.env.VITE_CLOUDKIT_CONTAINER?.trim()
const environment = import.meta.env.VITE_CLOUDKIT_ENVIRONMENT?.trim() || 'development'
export const cloudUnavailable = !token ? 'needs a CloudKit token'
  : environment !== 'development' ? 'Use the CloudKit development environment'
  : !containerIdentifier ? 'needs a CloudKit container' : ''

const settingsZone = { zoneName: 'EnsembleSettings' }
const accentName = 'ensemble.sync.accentColor'
const accentNames = ['purple', 'blue', 'pink', 'red', 'orange', 'yellow', 'green']
const hiddenName = 'currentHiddenMediaState'

function checked(response: Response) {
  if (response.errors?.length) throw response.errors[0]
  return response
}

async function fetchRecord(database: Database, zoneID: Zone, name: string, allowMissing = false) {
  const response = await database.fetchRecords(name, { zoneID })
  if (allowMissing && response.errors?.length === 1 && response.errors[0].serverErrorCode === 'NOT_FOUND') return undefined
  const record = checked(response).records.find(item => item.recordName === name)
  if (!record) throw new Error('CloudKit lookup returned no matching record')
  return record
}

function requireRecord(record: Record | undefined, type: string) {
  if (record?.recordType !== type) throw new Error(`Expected CloudKit record type ${type}`)
  return record
}

function changeTag(record: Record) {
  if (!record.recordChangeTag) throw new Error('CloudKit record has no change tag')
  return record.recordChangeTag
}

function accentPayload(record: Record) {
  const payload = record.fields.payload?.value
  const version = record.fields.schemaVersion?.value ?? 1
  if (version !== 1 || typeof payload !== 'string' || !accentNames.includes(payload)) {
    throw new Error('Unexpected schema version or accent-color value')
  }
  return payload
}

async function saveAccent(database: Database, record: Record, payload: string, modifiedAt: number) {
  const batch = database.newRecordsBatch({ zoneID: settingsZone })
  const updated = {
    recordType: 'SyncedSetting', recordName: accentName, recordChangeTag: changeTag(record),
    fields: { payload: { value: payload }, modifiedAt: { value: modifiedAt, type: 'TIMESTAMP' } },
  }
  const response = checked(await batch.update(updated).commit())
  const saved = response.records.find(item => item.recordName === accentName)
  if (!saved?.recordChangeTag) throw new Error('CloudKit update returned no change tag')
  return saved.recordChangeTag
}

export type AccentEdit = {
  owner: string
  original: string
  previousTag: string
  temporary: string
  modifiedAt: number
  savedTag?: string
}

export type Playlist = { zone: Zone; title: string }
export type PlaylistEdit = { owner: string; zone: Zone; id: string }

export async function openCloudKit() {
  if (cloudUnavailable) throw new Error(cloudUnavailable)
  rememberSensitive(token)
  const sdk = window as Window & { CloudKit?: CloudKit }
  if (!sdk.CloudKit) {
    await new Promise<void>((resolve, reject) => {
      const script = document.createElement('script')
      script.src = 'https://cdn.apple-cloudkit.com/ck/2/cloudkit.js'
      script.addEventListener('load', () => resolve(), { once: true })
      script.addEventListener('error', () => {
        script.remove()
        reject(new Error('CloudKit JS failed to load'))
      }, { once: true })
      document.head.append(script)
    })
  }
  if (!sdk.CloudKit) throw new Error('CloudKit JS loaded without its global API')
  sdk.CloudKit.configure({
    locale: navigator.language,
    containers: [{
      containerIdentifier,
      environment: 'development',
      apiTokenAuth: { apiToken: token, persist: false },
    }],
  })
  return sdk.CloudKit.getDefaultContainer()
}

export class CloudProbe {
  constructor(private container: Container, private user: User) {
    rememberSensitive(user.userRecordName)
  }

  async readSettings() {
    const database = this.container.privateCloudDatabase
    const record = requireRecord(await fetchRecord(database, settingsZone, hiddenName), 'HiddenMediaState')
    const field = record.fields.mutations
    if (typeof field?.value !== 'string') {
      throw new Error(`HiddenMediaState.mutations returned ${typeof field?.value} (${field?.type ?? 'no type'}), expected base64 bytes`)
    }
    const bytes = atob(field.value).length
    const { result } = await runRules({ hiddenMutations: field.value })
    const accent = requireRecord(await fetchRecord(database, settingsZone, accentName), 'SyncedSetting')
    accentPayload(accent)
    changeTag(accent)
    if (result.mutationCount === undefined) throw new Error('Swift returned no hidden mutation count')
    const type = field.type === 'BYTES' ? 'BYTES field' : 'base64 string'
    return { bytes, count: result.mutationCount, type }
  }

  async changeAccent(onPending: (edit: AccentEdit) => void) {
    const database = this.container.privateCloudDatabase
    const record = requireRecord(await fetchRecord(database, settingsZone, accentName), 'SyncedSetting')
    const original = accentPayload(record)
    const edit: AccentEdit = {
      owner: this.user.userRecordName, original, previousTag: changeTag(record),
      temporary: original === 'purple' ? 'blue' : 'purple', modifiedAt: Date.now(),
    }
    onPending(edit)
    edit.savedTag = await saveAccent(database, record, edit.temporary, edit.modifiedAt)
    const reread = requireRecord(await fetchRecord(database, settingsZone, accentName), 'SyncedSetting')
    if (accentPayload(reread) !== edit.temporary || changeTag(reread) !== edit.savedTag) {
      throw new Error('Accent-color readback differed from the saved record')
    }
  }

  async restoreAccent(edit: AccentEdit) {
    if (edit.owner !== this.user.userRecordName) throw new Error('Sign in with the account that changed the setting')
    const database = this.container.privateCloudDatabase
    const record = requireRecord(await fetchRecord(database, settingsZone, accentName), 'SyncedSetting')
    const current = accentPayload(record)
    if (current === edit.original) return
    if (current !== edit.temporary || record.fields.modifiedAt?.value !== edit.modifiedAt
      || (edit.savedTag && record.recordChangeTag !== edit.savedTag)
      || record.recordChangeTag === edit.previousTag) {
      throw new Error('Accent color changed elsewhere. Review the current value in Ensemble.')
    }
    await saveAccent(database, record, edit.original, Date.now())
    const reread = requireRecord(await fetchRecord(database, settingsZone, accentName), 'SyncedSetting')
    if (accentPayload(reread) !== edit.original) throw new Error('Accent-color restore readback did not match')
  }

  async joinPlaylist(link: string) {
    rememberSensitive(link)
    const url = new URL(link)
    const shortGUID = /^\/share\/([\w-]+)$/.exec(url.pathname)?.[1]
    if (url.hostname !== 'www.icloud.com' || !shortGUID) throw new Error('Paste an iCloud share link')
    rememberSensitive(shortGUID)
    checked(await this.container.acceptShares(shortGUID))
  }

  async listPlaylists() {
    const database = this.container.sharedCloudDatabase
    const { zones } = checked(await database.fetchAllRecordZones())
    const shared = zones.map(item => item.zoneID).filter(zone =>
      /^CloudPlaylist-[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/.test(zone.zoneName)
      && zone.ownerRecordName && zone.ownerRecordName !== this.user.userRecordName)
    const playlists: Playlist[] = []
    for (const zone of shared) {
      const root = requireRecord(await fetchRecord(database, zone, 'playlist'), 'CloudPlaylist')
      const title = root.fields.title?.value
      if (typeof title !== 'string') throw new Error('Shared Playlist has no title')
      if (root.fields.schemaVersion?.value === 1) playlists.push({ zone, title })
    }
    return { zones: shared.length, playlists }
  }

  async addItem(playlist: Playlist, song: Playable, onPending: (edit: PlaylistEdit) => void) {
    const database = this.container.sharedCloudDatabase
    const root = requireRecord(await fetchRecord(database, playlist.zone, 'playlist'), 'CloudPlaylist')
    if (root.fields.schemaVersion?.value !== 1) throw new Error('Unsupported Shared Playlist schema version')
    const track = song.track
    const id = crypto.randomUUID().toUpperCase()
    const record: Record = {
      recordName: id, recordType: 'CloudPlaylistItem', parent: { recordName: 'playlist' },
      fields: {
        schemaVersion: { value: 1, type: 'INT64' },
        title: { value: track.title },
        addedAt: { value: Date.now(), type: 'TIMESTAMP' },
        plexServerID: { value: song.serverID },
        plexRatingKey: { value: track.id },
      },
    }
    if (track.artistName) record.fields.artist = { value: track.artistName }
    if (track.albumName) record.fields.album = { value: track.albumName }
    if (track.trackNumber > 0) record.fields.trackNumber = { value: track.trackNumber, type: 'INT64' }
    if (track.discNumber > 0) record.fields.discNumber = { value: track.discNumber, type: 'INT64' }
    if (track.duration > 0) record.fields.durationMs = { value: Math.floor(track.duration * 1000), type: 'INT64' }
    onPending({ owner: this.user.userRecordName, zone: playlist.zone, id })
    checked(await database.newRecordsBatch({ zoneID: playlist.zone }).create(record).commit())
    const reread = requireRecord(await fetchRecord(database, playlist.zone, id), 'CloudPlaylistItem')
    if (reread.fields.plexRatingKey?.value !== track.id || reread.fields.plexServerID?.value !== song.serverID) {
      throw new Error('Shared Playlist item readback differed from the added record')
    }
  }

  async removeItem(edit: PlaylistEdit) {
    if (edit.owner !== this.user.userRecordName) throw new Error('Sign in with the account that added the item')
    const database = this.container.sharedCloudDatabase
    const record = await fetchRecord(database, edit.zone, edit.id, true)
    if (!record) return
    if (record.recordType !== 'CloudPlaylistItem' || record.fields.schemaVersion?.value !== 1) {
      throw new Error('The probe item changed type or schema')
    }
    changeTag(record)
    const response = checked(await database.newRecordsBatch({ zoneID: edit.zone }).delete(record).commit())
    if (!response.records.find(item => item.recordName === edit.id)) throw new Error('CloudKit delete returned no matching result')
    if (await fetchRecord(database, edit.zone, edit.id, true)) throw new Error('The probe item still exists after delete')
  }
}
