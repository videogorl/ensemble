import { editActions, visibleActions, type ActionEdit } from './actions'
import type { AccentColor, PinCommand } from '../contract'
import { editPins, readablePins, visiblePins } from './pins'
import type { CloudPreferences, LibraryPreferences } from '../library/preferences'
import { AccountCheckError, accountRead, checked, code, field, incomplete, lookup, zoneRecords } from './transport'
import type { CloudRecord, Database } from './transport'

const settingsZone = { zoneName: 'EnsembleSettings' }

export const names = {
  accent: 'ensemble.sync.accentColor',
  flags: 'ensemble.sync.libraryFlags',
  merging: 'ensemble.sync.mergingPreferences',
  hidden: 'currentHiddenMediaState',
  personal: 'sharedPlaylistPersonal',
  sourceInventory: 'ensemble.sync.sourceInventory',
  pins: 'ensemble.sync.pins',
  actions: 'ensemble.sync.nowPlayingActions',
} as const
export type Name = typeof names[keyof typeof names]
const settingNames = Object.values(names)
const backfillNames = [names.sourceInventory, names.pins, names.actions]
const writableNames = settingNames.filter(name => name !== names.sourceInventory)

interface Value {
  payload: string
  modifiedAt?: number
}

interface Change {
  name: Name
  local?: Value
  server?: Value
}

interface PersonalEntry {
  rating: number
  lastPlayed?: number
}

interface Resolved extends Partial<LibraryPreferences> {
  value: Value
  write: boolean
  personal?: Record<string, PersonalEntry>
  sourceInventory?: {
    accounts: { provider: 'plex' | 'appleMusic'; accountID: string; displayName: string; addedAt: number; removedAt?: number }[]
  }
}

export type Resolve = (changes: Change[]) => Promise<(Resolved | null)[]>
type Values = Partial<Record<Name, Value>>

export interface PendingEdit {
  name: Name
  value: Value
}

export interface SettingsCache {
  syncToken?: string
  values: Values
  pending: Record<string, PendingEdit>
}

export function accentColor(value?: string): AccentColor | undefined {
  return value && ['purple', 'blue', 'pink', 'red', 'orange', 'yellow', 'green'].includes(value)
    ? value as AccentColor : undefined
}

const recordType = (name: Name) => name === names.hidden ? 'HiddenMediaState' : 'SyncedSetting'

function fromRecord(name: Name, record: CloudRecord): Value | undefined {
  const version = field(record, 'schemaVersion') ?? 1
  if (record.recordType !== recordType(name) || !Number.isInteger(version) || (version as number) > 1) return
  const payload = field(record, name === names.hidden ? 'mutations' : 'payload')
  if (typeof payload !== 'string' || (name === names.pins && !readablePins(payload))) return
  const modifiedAt = field(record, 'modifiedAt') ?? record.modified?.timestamp
  return { payload, modifiedAt: typeof modifiedAt === 'number' && Number.isFinite(modifiedAt) ? modifiedAt : undefined }
}

const encodeBytes = (value: string) => {
  const bytes = new TextEncoder().encode(value)
  let binary = ''
  for (const byte of bytes) binary += String.fromCharCode(byte)
  return btoa(binary)
}
const decodeBytes = (value: string) => new TextDecoder().decode(Uint8Array.from(atob(value), char => char.charCodeAt(0)))

type JsonObject = Record<string, unknown>

function preserveFields(name: Name, value: Value, server: Value): Value {
  if (name !== names.flags && name !== names.hidden) return value
  const hidden = name === names.hidden
  const original = JSON.parse(hidden ? decodeBytes(server.payload) : server.payload) as JsonObject[]
  if (!Array.isArray(original)) return value
  const updated = JSON.parse(hidden ? decodeBytes(value.payload) : value.payload) as JsonObject[]
  const identity = (entry: JsonObject) => {
    if (!hidden) return entry.key
    const id = entry.identity as JsonObject
    return JSON.stringify([id.kind, id.itemID, id.sourceCompositeKey])
  }
  const known = hidden ? ['identity', 'isHidden', 'modifiedAt', 'relatedCatalogID'] : ['key', 'isEnabled', 'updatedAt']
  const byID = new Map(original.map(entry => [identity(entry), entry]))
  const merged = updated.map(entry => {
    const previous = byID.get(identity(entry))
    if (!previous) return entry
    const extra = Object.fromEntries(Object.entries(previous).filter(([key]) => !known.includes(key)))
    if (hidden) entry.identity = { ...previous.identity as JsonObject, ...entry.identity as JsonObject }
    return { ...extra, ...entry }
  })
  const payload = JSON.stringify(merged)
  return { ...value, payload: hidden ? encodeBytes(payload) : payload }
}

function asRecord(name: Name, value: Value, previous?: CloudRecord): CloudRecord {
  return {
    recordName: name,
    recordType: recordType(name),
    recordChangeTag: previous?.recordChangeTag,
    fields: name === names.hidden ? { mutations: { value: value.payload, type: 'BYTES' } } : {
      payload: { value: value.payload },
      modifiedAt: { value: value.modifiedAt, type: 'TIMESTAMP' },
      ...(!previous ? { schemaVersion: { value: 1, type: 'INT64' } } : {}),
    },
  }
}

export class SettingsSync {
  private readonly database: Database
  readonly cache: SettingsCache
  private readonly resolve: Resolve
  private readonly confirm: () => Promise<void>
  private readonly changed: () => void | Promise<void>
  private readonly backfilled = new Set<Name>()

  constructor(database: Database, cache: SettingsCache, resolve: Resolve, confirm: () => Promise<void>, changed: () => void | Promise<void>) {
    this.database = database
    this.cache = cache
    this.resolve = resolve
    this.confirm = confirm
    this.changed = changed
  }

  async addEdit(edits: Values) {
    const changes = writableNames.flatMap(name =>
      edits[name] ? [{ name, local: edits[name] }] : [])
    const resolutions = await this.resolve(changes)
    for (const [index, { name }] of changes.entries()) {
      const result = resolutions[index]
      if (result) this.cache.pending[crypto.randomUUID()] = { name, value: result.value }
    }
    await this.changed()
  }

  private async mergedPending(name: Name) {
    const ids: string[] = []
    let value: Value | undefined
    for (const [id, edit] of Object.entries(this.cache.pending)) {
      if (edit.name !== name) continue
      if (value) {
        const [merged] = await this.resolve([{ name, local: edit.value, server: value }])
        if (!merged) continue
        value = merged.value
      } else value = edit.value
      ids.push(id)
    }
    return { ids, value }
  }

  async addLibraryEdit(delta: LibraryPreferences) {
    await this.addEdit({
      [names.flags]: delta.libraryFlags.length ? { payload: JSON.stringify(delta.libraryFlags), modifiedAt: Date.now() } : undefined,
      [names.hidden]: delta.hiddenMutations.length ? { payload: encodeBytes(JSON.stringify(delta.hiddenMutations)) } : undefined,
    })
  }

  async projection() {
    const changes = await Promise.all(settingNames.map(async name =>
      ({ name, server: this.cache.values[name], local: name === names.sourceInventory ? undefined : (await this.mergedPending(name)).value })))
    const results = await this.resolve(changes)
    const [accent, flags, merging, hidden, personal] = results
    const preferences: CloudPreferences = { confirmed: {}, pending: {} }
    if (flags?.libraryFlags) {
      const target = this.cache.values[names.flags] ? preferences.confirmed : preferences.pending
      target.libraryFlags = flags.libraryFlags
    }
    if (merging?.mergingPreferences) preferences.confirmed.mergingPreferences = merging.mergingPreferences
    if (hidden?.hiddenMutations) {
      const target = this.cache.values[names.hidden] ? preferences.confirmed : preferences.pending
      target.hiddenMutations = hidden.hiddenMutations
    }
    const sourceInventory = results[settingNames.indexOf(names.sourceInventory)]?.sourceInventory
    const knownPlexAccounts = sourceInventory?.accounts
      .filter(account => account.provider === 'plex' && (account.removedAt === undefined || account.addedAt > account.removedAt))
      .map(account => ({ id: account.accountID, name: account.displayName })) ?? []
    const pins = visiblePins(results[settingNames.indexOf(names.pins)]?.value.payload)
    const actions = visibleActions(results[settingNames.indexOf(names.actions)]?.value.payload)
    return { actions, pins, accent: accentColor(accent?.value.payload), preferences, personal: personal?.personal, knownPlexAccounts }
  }

  async fetch() {
    let page: Awaited<ReturnType<typeof zoneRecords>>
    try {
      page = await this.changes(this.cache.syncToken)
      for (const name of backfillNames) {
        if (!this.cache.syncToken || this.backfilled.has(name) || this.cache.values[name] || page.records.has(name)) continue
        const record = await lookup(this.confirm, this.database, settingsZone, name)
        if (record) page.records.set(name, record)
      }
    } catch (error) {
      if (code(error) === 'ZONE_NOT_FOUND') return
      throw error
    }
    const changes = settingNames.flatMap(name => {
      const record = page.records.get(name)
      const server = record && !record.deleted ? fromRecord(name, record) : undefined
      const local = name === names.sourceInventory ? this.cache.values[name] : undefined
      return server ? [{ name, server, local }] : []
    })
    const results = await this.resolve(changes)
    await this.confirm()
    for (const [index, { name }] of changes.entries()) {
      const result = results[index]
      if (result) this.cache.values[name] = result.value
    }
    this.cache.syncToken = page.syncToken
    for (const name of backfillNames) this.backfilled.add(name)
    this.changed()
  }

  private async changes(cursor?: string) {
    try {
      return await zoneRecords(this.confirm, this.database, settingsZone, cursor, ['SyncedSetting', 'HiddenMediaState'])
    } catch (error) {
      if (cursor && ['CHANGE_TOKEN_EXPIRED', 'BAD_REQUEST'].includes(code(error) ?? '')) {
        return zoneRecords(this.confirm, this.database, settingsZone, undefined, ['SyncedSetting', 'HiddenMediaState'])
      }
      throw error
    }
  }

  async flush() {
    let failed = false
    for (const name of writableNames) {
      try {
        const { ids, value } = await this.mergedPending(name)
        if (value) await this.write(name, value, ids)
      } catch (error) {
        if (error instanceof AccountCheckError) throw error
        failed = true
      }
    }
    if (failed) throw new Error('Some iCloud choices are waiting to sync.')
  }

  private async currentRecord(name: Name) {
    try {
      return await lookup(this.confirm, this.database, settingsZone, name)
    } catch (error) {
      if (code(error) !== 'ZONE_NOT_FOUND') throw error
      await this.confirm()
      try {
        const response = checked(await accountRead(this.confirm, () => this.database.saveRecordZones({ zoneID: settingsZone })))
        if (!response.zones?.some(zone => zone.zoneID?.zoneName === settingsZone.zoneName)) throw incomplete()
      } catch (createError) {
        if (!['EXISTS', 'CONFLICT'].includes(code(createError) ?? '')) throw createError
      }
      return lookup(this.confirm, this.database, settingsZone, name)
    }
  }

  editActions(edit: ActionEdit) {
    return this.update(names.actions, payload => editActions(payload, edit))
  }

  editPins(command: PinCommand) {
    return this.update(names.pins, (payload, now) => editPins(payload ?? '[]', command, now))
  }

  private update(name: Name, apply: (payload: string | undefined, now: number) => string) {
    return this.write(name, server => {
      const now = Date.now()
      return {
        payload: apply(server?.payload, now),
        modifiedAt: Math.max(now, (server?.modifiedAt ?? 0) + 1),
      }
    }, [])
  }

  private async write(name: Name, edit: Value | ((server?: Value) => Value), pendingIDs: string[]) {
    for (let attempt = 0; attempt < 3; attempt++) {
      await this.confirm()
      const previous = await this.currentRecord(name)
      const server = previous ? fromRecord(name, previous) : undefined
      if (previous && (!server || !previous.recordChangeTag)) {
        if (name === names.pins) throw new Error('iCloud returned an unreadable pins list. Your pins were not changed.')
        throw incomplete()
      }
      const cached = !server ? this.cache.values[name] : undefined
      const local = typeof edit === 'function' ? edit(server ?? cached) : edit
      const [resolved] = await this.resolve([{ name, local, server: server ?? cached }])
      if (!resolved) throw incomplete()
      let value = resolved.value
      if (cached) value = preserveFields(name, value, cached)
      if (!previous || (resolved.write && value.payload !== server?.payload)) {
        if (server) value = preserveFields(name, value, server)
        const record = asRecord(name, value, previous ?? undefined)
        await this.confirm()
        const batch = this.database.newRecordsBatch({ zoneID: settingsZone })
        try {
          const response = checked(await accountRead(this.confirm, () => (previous ? batch.update(record) : batch.create(record)).commit()))
          if (!response.records?.some(saved => saved.recordName === name && saved.recordChangeTag && !saved.serverErrorCode)) {
            throw incomplete()
          }
        } catch (error) {
          if (['CONFLICT', 'EXISTS', 'NOT_FOUND'].includes(code(error) ?? '') && attempt < 2) continue
          throw error
        }
      }
      await this.confirm()
      this.cache.values[name] = value
      for (const id of pendingIDs) delete this.cache.pending[id]
      this.changed()
      return
    }
  }
}
