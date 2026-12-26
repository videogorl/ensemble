export interface Field {
  value: unknown
  type?: string
}

export interface ZoneID {
  zoneName: string
  ownerRecordName?: string
}

interface Participant {
  permission?: string
  participantPermission?: string
  userIdentity?: { userRecordName?: string }
}

export interface CloudRecord {
  recordName: string
  recordType: string
  recordChangeTag?: string
  fields: Record<string, Field | undefined>
  modified?: { timestamp?: number }
  parent?: { recordName: string }
  share?: { recordName: string }
  zoneID?: ZoneID
  deleted?: boolean
  currentUserParticipant?: Participant
  participants?: Participant[]
  serverErrorCode?: string
}

export interface Zone {
  zoneID: ZoneID
  share?: { recordName: string }
  currentUserParticipant?: Participant
}

interface ZonePage extends Zone {
  records?: CloudRecord[]
  moreComing?: boolean
  syncToken?: string
  errors?: CloudFailure[]
  serverErrorCode?: string
}

export interface ShareResult {
  zoneID?: ZoneID
  share?: CloudRecord
  record?: CloudRecord
  rootRecord?: CloudRecord
  ownerIdentity?: { userRecordName?: string }
  serverErrorCode?: string
}

interface CloudFailure {
  serverErrorCode?: string
  ckErrorCode?: string
}

export interface Response {
  errors?: CloudFailure[]
  records?: CloudRecord[]
  zones?: ZonePage[]
  results?: ShareResult[]
  moreComing?: boolean
  hasErrors?: boolean
}

interface Batch {
  create(record: CloudRecord): Batch
  update(record: CloudRecord): Batch
  delete(record: CloudRecord): Batch
  commit(): Promise<Response>
}

export interface Database {
  fetchAllRecordZones(): Promise<Response>
  fetchRecordZoneChanges(options: { zoneID: ZoneID; syncToken?: string; desiredRecordTypes?: string[] }): Promise<Response>
  fetchRecords(name: string, options: { zoneID: ZoneID }): Promise<Response>
  saveRecordZones(zone: { zoneID: ZoneID }): Promise<Response>
  deleteRecordZones(zone: ZoneID): Promise<Response>
  shareWithUI(options: {
    record: CloudRecord; zoneID: ZoneID; shareTitle: string; supportedAccess: string[]; supportedPermissions: string[]
  }): Promise<{ share?: CloudRecord }>
  newRecordsBatch(options: { zoneID: ZoneID; atomic?: boolean }): Batch
}

export interface User {
  userRecordName: string
}

export interface Container {
  setUpAuth(): Promise<User | null>
  whenUserSignsIn(): Promise<User>
  whenUserSignsOut(): Promise<void>
  fetchCurrentUserIdentity(): Promise<User>
  signOut(): void
  acceptShares(shortGUID: string): Promise<Response>
  fetchRecordInfos(shortGUID: string): Promise<Response>
  privateCloudDatabase: Database
  sharedCloudDatabase: Database
}

export const incomplete = () => new Error('iCloud returned an incomplete response.')

export function code(error: unknown): string | undefined {
  if (typeof error !== 'object' || error === null) return
  const { serverErrorCode, ckErrorCode } = error as CloudFailure
  return serverErrorCode ?? ckErrorCode
}

export function checked<T extends Response>(response: T): T {
  if (response.errors?.length) throw response.errors[0]
  if (response.hasErrors) throw incomplete()
  return response
}

export function field(record: CloudRecord, name: string): unknown {
  return record.fields?.[name]?.value
}

export class AccountCheckError extends Error {}

export async function accountRead<T>(confirm: () => Promise<void>, read: () => Promise<T>): Promise<T> {
  try {
    return await read()
  } finally {
    try { await confirm() } catch (error) {
      if (error instanceof AccountCheckError) throw error
      throw new AccountCheckError(error instanceof Error ? error.message : 'iCloud could not confirm the account.')
    }
  }
}

export async function lookup(confirm: () => Promise<void>, database: Database, zoneID: ZoneID, name: string) {
  let response: Response
  try {
    response = await accountRead(confirm, () => database.fetchRecords(name, { zoneID }))
  } catch (error) {
    if (code(error) === 'NOT_FOUND') return null
    throw error
  }
  if (response.errors?.length === 1 && code(response.errors[0]) === 'NOT_FOUND' && !response.records?.length) return null
  checked(response)
  if (response.records?.length !== 1 || response.records[0].recordName !== name) throw incomplete()
  const record = response.records[0]
  if (record.serverErrorCode === 'NOT_FOUND') return null
  if (record.serverErrorCode || record.deleted || !record.fields) throw incomplete()
  return record
}

export async function zoneRecords(confirm: () => Promise<void>, database: Database, zoneID: ZoneID, start?: string, desiredRecordTypes?: string[]) {
  const records = new Map<string, CloudRecord>()
  let syncToken = start
  for await (const page of zonePages(confirm, database, zoneID, start, desiredRecordTypes)) {
    for (const record of page.records) records.set(record.recordName, record)
    syncToken = page.syncToken
  }
  return { records, syncToken: syncToken! }
}

export async function* zonePages(confirm: () => Promise<void>, database: Database, zoneID: ZoneID,
  start?: string, desiredRecordTypes?: string[]) {
  const cursors = new Set([start])
  let syncToken = start
  for (;;) {
    const response = checked(await accountRead(confirm, () => database.fetchRecordZoneChanges({ zoneID, syncToken, desiredRecordTypes })))
    const page = response.zones?.[0]
    if (response.zones?.length !== 1 || page?.zoneID?.zoneName !== zoneID.zoneName
      || (zoneID.ownerRecordName && page.zoneID.ownerRecordName !== zoneID.ownerRecordName)) throw incomplete()
    if (page.errors?.length) throw page.errors[0]
    if (page.serverErrorCode) throw page
    if (!Array.isArray(page.records) || typeof page.syncToken !== 'string' || !page.syncToken) throw incomplete()
    for (const record of page.records) {
      if (!record.recordName || record.serverErrorCode || (!record.deleted && !record.recordType)) throw incomplete()
    }
    if (page.moreComing !== false && (page.moreComing !== true || cursors.has(page.syncToken))) throw incomplete()
    yield { records: page.records, syncToken: page.syncToken }
    if (!page.moreComing) return
    cursors.add(page.syncToken)
    syncToken = page.syncToken
  }
}

export async function opaqueKey(...parts: string[]) {
  const bytes = new TextEncoder().encode(JSON.stringify(parts))
  const digest = await crypto.subtle.digest('SHA-256', bytes)
  return Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('')
}
