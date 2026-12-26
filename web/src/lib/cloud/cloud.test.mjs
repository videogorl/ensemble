import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { registerHooks } from 'node:module'
import test from 'node:test'
import '../player/ts-resolve.mjs'

registerHooks({
  load(url, context, nextLoad) {
    if (url.endsWith('/lib/cloud/index.ts')) {
      const source = readFileSync(new URL(url), 'utf8').replace('import.meta.env', JSON.stringify({
        VITE_CLOUDKIT_API_TOKEN: 'test',
        VITE_CLOUDKIT_CONTAINER: 'iCloud.test',
      }))
      return { ...nextLoad(url, context), source }
    }
    return nextLoad(url, context)
  },
})

const { SettingsSync, names } = await import('./settings.ts')
const { PlaylistSync } = await import('./playlists.ts')
const { accountCache } = await import('./cache.ts')
const { listeningHistory } = await import('./listening.ts')
const { StatsTotals } = await import('../library/stats.ts')
const { opaqueKey } = await import('./transport.ts')

const record = (name, payload, tag, additional = {}) => ({
  recordName: name, recordType: 'SyncedSetting', recordChangeTag: tag,
  fields: { payload: { value: payload }, modifiedAt: { value: 50 }, ...additional },
})
const page = (zoneID, records, syncToken, moreComing = false) => ({
  zones: [{ zoneID, records, syncToken, moreComing }],
})
const settingsCache = () => ({ values: {}, pending: {} })
const noop = () => {}
const confirm = async () => {}

test('listening totals decode native NSData payloads and skip a whole corrupt day', async () => {
  const [day, payload] = readFileSync(new URL('./fixtures/native-listening.txt', import.meta.url), 'utf8').trim().split('\n')
  const { deflateRawSync, inflateRawSync } = await import('node:zlib')
  const native = JSON.parse(inflateRawSync(Buffer.from(payload, 'base64')))
  const validRow = { ...native.rows[0], id: 'review:other' }
  const badDay = deflateRawSync(JSON.stringify({ version: 1, rows: [validRow, { ...validRow, id: 'wrong' }] })).toString('base64')
  const listeningDay = (day, value) => ({
    recordName: 'review.' + day, recordType: 'ListeningDay',
    fields: { day: { value: day }, deviceID: { value: 'review' }, payload: { value } },
  })
  const database = {
    async fetchRecordZoneChanges({ zoneID, syncToken }) {
      return syncToken ? page(zoneID, [listeningDay(day + '~1', badDay)], 'end')
        : page(zoneID, [listeningDay(day, payload)], 'next', true)
    },
  }
  const period = { range: 'allTime', offset: 0 }
  const load = async (readCutoff = async () => undefined, check = confirm) => {
    const history = await listeningHistory(check, database, readCutoff)
    const totals = new StatsTotals(period, true)
    history.listens.forEach(listen => totals.add(listen))
    return { ...totals.snapshot(true), unreadable: history.unreadable }
  }
  const result = await load()
  assert.equal(result.seconds, 61.5)
  assert.equal(result.plays, 1)
  assert.equal(result.unreadable.length, 1)
  const cutoff = native.rows[0].startedAt + 978307200
  assert.equal((await load(async () => cutoff)).plays, 0)
  let reads = 0
  await assert.rejects(load(async () => ++reads === 1 ? undefined : cutoff), /history changed/)
  await assert.rejects(load(undefined, async () => { throw Error('Account changed') }), /Account changed/)
})

test('missing and partial settings fetches preserve the cache; a complete explicit empty value applies', async () => {
  const cached = settingsCache()
  let mode = 'initial'
  const flags = JSON.stringify([{ key: 'one', isEnabled: false }])
  const database = {
    async fetchRecordZoneChanges({ zoneID, syncToken }) {
      if (mode === 'initial') return page(zoneID, [record(names.flags, flags, 'a')], 'first')
      if (mode === 'missing') return page(zoneID, [], 'second')
      if (mode === 'partial' && syncToken === 'second') {
        return page(zoneID, [record(names.flags, '[]', 'b')], 'unfinished', true)
      }
      if (mode === 'partial') return { errors: [{ serverErrorCode: 'NETWORK_ERROR' }] }
      return page(zoneID, [record(names.flags, '[]', 'b')], 'third')
    },
  }
  const client = new SettingsSync(database, cached, async changes => changes.map(({ server }) =>
    server ? { value: server, write: false, libraryFlags: JSON.parse(server.payload) } : null), confirm, noop)
  await client.fetch()
  mode = 'missing'
  await client.fetch()
  assert.equal((await client.projection()).preferences.confirmed.libraryFlags.length, 1)
  mode = 'partial'
  await assert.rejects(client.fetch())
  assert.equal(cached.syncToken, 'second')
  assert.equal(cached.values[names.flags].payload, flags)
  mode = 'empty'
  await client.fetch()
  assert.deepEqual((await client.projection()).preferences.confirmed.libraryFlags, [])
  await client.flush()
})

test('a write conflict looks up the latest tag and passes both values to the merge rules', async () => {
  const cached = settingsCache()
  const local = { payload: JSON.stringify([{ key: 'local', isEnabled: false }]), modifiedAt: 100 }
  const serverOnly = { key: 'server', isEnabled: false, futureField: 'keep' }
  let server = record(names.flags, '[]', 'first', { newerOptionalField: { value: 'retain' } })
  const updates = []
  const database = {
    async fetchRecords() { return { records: [server] } },
    newRecordsBatch() {
      return {
        update(update) {
          updates.push(update)
          return this
        },
        async commit() {
          if (updates.length === 1) {
            server = record(names.flags, JSON.stringify([serverOnly]), 'second', server.fields)
            server.fields.payload = { value: JSON.stringify([serverOnly]) }
            return { errors: [{ serverErrorCode: 'CONFLICT' }] }
          }
          return { records: [{ ...updates.at(-1), recordChangeTag: 'third' }] }
        },
      }
    },
  }
  const calls = []
  const resolve = async changes => changes.map(change => {
    calls.push(change)
    const entries = [...JSON.parse(change.local.payload), ...JSON.parse(change.server?.payload ?? '[]')]
      .map(({ key, isEnabled }) => ({ key, isEnabled }))
    return { value: { payload: JSON.stringify(entries), modifiedAt: 100 }, write: true }
  })
  const client = new SettingsSync(database, cached, resolve, confirm, noop)
  cached.pending.edit = { name: names.flags, value: local }
  await client.flush()
  assert.deepEqual(updates.map(update => update.recordChangeTag), ['first', 'second'])
  assert.deepEqual(JSON.parse(calls[1].server.payload), [serverOnly])
  assert.equal(calls[1].local, local)
  assert.deepEqual(JSON.parse(updates[1].fields.payload.value), [JSON.parse(local.payload)[0], serverOnly])
  assert.deepEqual(Object.keys(updates[1].fields).sort(), ['modifiedAt', 'payload'])
  assert.deepEqual(cached.pending, {})
})

test('an in-flight edit cannot write after account confirmation changes', async () => {
  const cached = settingsCache()
  const otherAccount = settingsCache()
  let active = 'first'
  const database = {
    async fetchRecords(name) {
      active = 'second'
      return { records: [record(name, 'purple', 'a')] }
    },
    newRecordsBatch() { assert.fail('write reached another account') },
  }
  const client = new SettingsSync(database, cached, async changes =>
    changes.map(({ local }) => ({ value: local, write: true })), async () => {
    if (active !== 'first') throw new Error('Account changed')
  }, noop)
  cached.pending.edit = { name: names.accent, value: { payload: 'blue', modifiedAt: 100 } }
  await assert.rejects(client.flush(), /Account changed|waiting to sync/)
  assert.equal(cached.pending.edit.value.payload, 'blue')
  assert.deepEqual(otherAccount, settingsCache())
})

test('incomplete zone records keep all shown playlists; a complete listing can remove an absent zone', async () => {
  const zone = { zoneName: 'CloudPlaylist-00000000-0000-0000-0000-000000000001' }
  const another = { zoneName: 'CloudPlaylist-00000000-0000-0000-0000-000000000002' }
  let mode = 'initial'
  const root = { recordName: 'playlist', recordType: 'CloudPlaylist',
    fields: { title: { value: 'Playlist' }, schemaVersion: { value: 1 }, createdAt: { value: 1 } } }
  const privateCloudDatabase = {
    async fetchAllRecordZones() {
      return { zones: (mode === 'initial' ? [zone, another] : [zone]).map(zoneID => ({ zoneID })) }
    },
    async fetchRecordZoneChanges({ zoneID, syncToken }) {
      if (mode === 'partial' && syncToken) return { errors: [{ serverErrorCode: 'NETWORK_ERROR' }] }
      return page(zoneID, [root], 'next', mode === 'partial')
    },
  }
  const sharedCloudDatabase = { async fetchAllRecordZones() { return { zones: [] } } }
  const cached = {}
  const client = new PlaylistSync({ privateCloudDatabase, sharedCloudDatabase }, 'owner', cached, confirm, noop)
  await client.refresh()
  assert.equal(Object.keys(cached).length, 2)
  mode = 'partial'
  assert.equal((await client.refresh()).complete, false)
  assert.equal(Object.keys(cached).length, 2)
  mode = 'complete'
  assert.equal((await client.refresh()).complete, true)
  assert.equal(Object.keys(cached).length, 1)
})

const zoneID = { zoneName: 'CloudPlaylist-00000000-0000-0000-0000-000000000001' }
const root = { recordName: 'playlist', recordType: 'CloudPlaylist',
  fields: { title: { value: 'Playlist' }, schemaVersion: { value: 1 }, createdAt: { value: 1 } } }
const noZones = { async fetchAllRecordZones() { return { zones: [] } } }

test('an unfinished empty zone is ignored, but an emptied known playlist is kept', async () => {
  const unfinished = { zoneName: 'CloudPlaylist-00000000-0000-0000-0000-000000000009' }
  let records = [root]
  const privateCloudDatabase = {
    async fetchAllRecordZones() { return { zones: [{ zoneID }, { zoneID: unfinished }] } },
    async fetchRecordZoneChanges({ zoneID: requested }) {
      return page(requested, requested.zoneName === unfinished.zoneName ? [] : records, 'next')
    },
  }
  const cached = {}
  const client = new PlaylistSync({ privateCloudDatabase, sharedCloudDatabase: noZones }, 'owner', cached, confirm, noop)
  assert.equal((await client.refresh()).complete, true)
  assert.equal(Object.keys(cached).length, 1)
  records = []
  assert.equal((await client.refresh()).complete, false)
  assert.equal(Object.keys(cached).length, 1)
})

test('an account switch during a CloudKit read leaves settings and playlists untouched', async () => {
  let owner = 'first'
  const confirmOwner = async () => {
    if (owner !== 'first') throw new Error('Account changed')
  }
  const cachedSettings = settingsCache()
  const cachedPlaylists = {}
  let changes = 0
  const changed = () => { changes++ }
  const database = {
    async fetchAllRecordZones() { return { zones: [{ zoneID }] } },
    async fetchRecordZoneChanges({ zoneID: requestedZone }) {
      owner = 'second'
      const records = requestedZone.zoneName === 'EnsembleSettings' ? [record(names.accent, 'purple', 'tag')] : [root]
      return page(requestedZone, records, 'other-account-token')
    },
  }
  const settings = new SettingsSync(database, cachedSettings, async edits =>
    edits.map(({ server }) => ({ value: server })), confirmOwner, changed)
  const playlists = new PlaylistSync({ privateCloudDatabase: database, sharedCloudDatabase: noZones },
    owner, cachedPlaylists, confirmOwner, changed)
  await assert.rejects(settings.fetch(), /Account changed/)
  owner = 'first'
  await assert.rejects(playlists.refresh(), /Account changed/)
  assert.deepEqual(cachedSettings, settingsCache())
  assert.deepEqual(cachedPlaylists, {})
  assert.equal(changes, 0)
})

function installGlobals(t, globals) {
  for (const [key, value] of Object.entries(globals)) {
    Object.defineProperty(globalThis, key, { value, configurable: true })
    t.after(() => { delete globalThis[key] })
  }
}

function installLocalStorage(t, entries) {
  const saved = new Map(entries)
  installGlobals(t, { localStorage: {
    getItem: key => saved.get(key) ?? null,
    setItem: (key, value) => saved.set(key, value),
    removeItem: key => saved.delete(key),
  } })
}

async function publishCloudOwner(_scope, owner) {
  const key = 'ensemble.icloud.owner.iCloud.test.development'
  if (owner === null) localStorage.removeItem(key)
  else if (owner !== undefined) localStorage.setItem(key, owner)
}

function installBrowser(t, container) {
  const node = () => ({ setAttribute() {}, append() {}, addEventListener() {}, showModal() {}, close() {}, querySelector() {} })
  installGlobals(t, {
    window: Object.assign(new EventTarget(), {
      CloudKit: { configure() {}, getDefaultContainer: () => container },
      setInterval(run) { window.addEventListener('test:interval', run) },
      setTimeout: () => 0,
      clearTimeout() {},
    }),
    document: Object.assign(new EventTarget(), { createElement: node, body: node() }),
  })
}

test('a second iCloud owner replaces the first and its late projection failure is ignored', async t => {
  const { createCloud } = await import('./index.ts')
  const first = Promise.withResolvers()
  const projecting = Promise.withResolvers()
  let signing = Promise.withResolvers()
  const never = new Promise(() => {})
  let owner = 'first'
  const container = {
    async setUpAuth() { return { userRecordName: 'first' } },
    async fetchCurrentUserIdentity() { return { userRecordName: owner } },
    whenUserSignsIn() { return signing.promise },
    whenUserSignsOut() { return never },
    privateCloudDatabase: noZones,
    sharedCloudDatabase: noZones,
  }
  installBrowser(t, container)
  let projections = 0
  const owners = []
  const cloud = createCloud({ cloud: {
    subscribeEdits() {},
    async activate(scope, key) { if (key) owners.push(key) },
    async apply() {},
    async settings() {
      if (++projections === 1) {
        projecting.resolve()
        return first.promise
      }
      return []
    },
  } })
  const signedIn = cloud.signIn()
  await projecting.promise
  const event = signing
  signing = Promise.withResolvers()
  owner = 'second'
  event.resolve({ userRecordName: owner })
  await signedIn
  first.reject(new Error('A late failure'))
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(cloud.state.phase, 'signedIn')
  assert.deepEqual(owners, await Promise.all(
    ['first', 'second'].map(owner => opaqueKey('iCloud.test', 'development', owner)),
  ))
})

test('restoring an older iCloud owner leaves the current owner and Plex alone', async t => {
  const { createCloud } = await import('./index.ts')
  const never = new Promise(() => {})
  let disconnected = 0
  const ownerKey = 'ensemble.icloud.owner.iCloud.test.development'
  const current = await opaqueKey('iCloud.test', 'development', 'current')
  installLocalStorage(t, [[ownerKey, current]])
  installBrowser(t, {
    async setUpAuth() { return { userRecordName: 'older' } },
    async fetchCurrentUserIdentity() { return { userRecordName: 'current' } },
    whenUserSignsIn: () => never,
    whenUserSignsOut: () => never,
    privateCloudDatabase: noZones,
    sharedCloudDatabase: noZones,
  })
  const cloud = createCloud({ async signOut() { disconnected++ }, cloud: {
    subscribeEdits() {}, async activate() {}, async apply() {}, async settings() { return [] },
  } })
  await new Promise(resolve => cloud.subscribe(state => { if (state.phase === 'signedIn') resolve() }))
  assert.equal(disconnected, 0)
  assert.equal(localStorage.getItem(ownerKey), current)
})

test('retrying a partially saved add reuses the IDs from the batch with a lost reply', async () => {
  const stored = new Map()
  const batches = []
  let failed = false
  let offline = false
  const database = {
    async fetchAllRecordZones() { return { zones: [{ zoneID }] } },
    async fetchRecordZoneChanges() {
      if (offline) throw new Error('Offline')
      return page(zoneID, [root, ...stored.values()], 'cursor')
    },
    newRecordsBatch() {
      const records = []
      return {
        create(record) { records.push(record) },
        async commit() {
          batches.push(records.map(record => record.recordName))
          for (const record of records) stored.set(record.recordName, record)
          if (!failed && batches.length === 2) {
            failed = offline = true
            throw new Error('Reply lost')
          }
          return { records }
        },
      }
    },
  }
  const container = { privateCloudDatabase: database, sharedCloudDatabase: noZones }
  const playlists = {}
  const additions = {}
  const client = new PlaylistSync(container, 'owner', playlists, confirm, noop, additions)
  const { loaded: [playlist] } = await client.refresh()
  const tracks = Array.from({ length: 202 }, (_, index) => 'Song ' + index)
  await assert.rejects(client.add(playlist.id, tracks, async () => tracks.map(title => ({ title }))),
    /100 added.*hasn’t confirmed 100.*2 still to add/)
  assert.equal(stored.size, 200)
  offline = false
  const reopened = new PlaylistSync(container, 'owner', structuredClone(playlists), confirm, noop, structuredClone(additions))
  await reopened.add(playlist.id, tracks, () => assert.fail('Retry should use the saved operation'))
  assert.equal(stored.size, 202)
  assert.deepEqual(batches.map(batch => batch.length), [100, 100, 2])
})

test('songs link to the playlist before and after sharing, and a rejected add keeps nothing to retry', async () => {
  const sent = []
  let current = root
  let errors
  let failure
  const database = {
    async fetchAllRecordZones() { return { zones: [{ zoneID }] } },
    async fetchRecordZoneChanges() { return page(zoneID, [current], 'cursor') },
    newRecordsBatch() {
      const records = []
      return {
        create(record) { records.push(record) },
        async commit() {
          sent.push(...records.map(record => record.parent?.recordName))
          if (failure) throw failure
          return errors ? { records: [], errors } : { records }
        },
      }
    },
  }
  const additions = {}
  const container = { privateCloudDatabase: database, sharedCloudDatabase: noZones }
  const client = new PlaylistSync(container, 'owner', {}, confirm, noop, additions)
  const { loaded: [playlist] } = await client.refresh()
  const add = title => client.add(playlist.id, [title], async () => [{ title }])
  await add('Before sharing')
  current = { ...root, share: { recordName: 'share' } }
  await add('After sharing')
  assert.deepEqual(sent, ['playlist', 'playlist'])
  errors = [Object.assign(new Error('could not encrypt bytes'), { serverErrorCode: 'DO_NOT_RETRY' })]
  await assert.rejects(add('Rejected'), /couldn’t add the selected songs/)
  assert.deepEqual(additions, {})
  errors = undefined
  const lost = client.add.bind(client, playlist.id, ['Lost'], async () => [{ title: 'Lost' }])
  failure = new Error('Reply lost')
  await assert.rejects(lost(), /hasn’t confirmed 1/)
  const [{ records: [{ recordName }] }] = Object.values(additions)
  failure = undefined
  errors = [{ serverErrorCode: 'EXISTS' }]
  await assert.rejects(lost(), /hasn’t confirmed 1/)
  assert.equal(Object.values(additions)[0].records[0].recordName, recordName)
})

function sharedBrowserStorage() {
  const stores = { accounts: new Map(), pending: new Map() }
  const answer = result => {
    const request = { result }
    queueMicrotask(() => request.onsuccess?.())
    return request
  }
  const objectStore = name => ({
    get: key => answer(structuredClone(stores[name].get(JSON.stringify(key)))),
    getAll: ({ account }) => answer([...stores[name].values()].filter(row => row.account === account).map(row => structuredClone(row))),
    put: (value, key = [value.account, value.kind, value.id]) => stores[name].set(JSON.stringify(key), structuredClone(value)),
    delete: key => {
      if (!key.account) stores[name].delete(JSON.stringify(key))
      else for (const [id, row] of stores[name]) if (row.account === key.account && row.kind === key.kind) stores[name].delete(id)
    },
  })
  const transaction = () => {
    const active = { objectStore }
    setImmediate(() => active.oncomplete?.())
    return active
  }
  return {
    indexedDB: { open: () => answer({ transaction }) },
    IDBKeyRange: { bound: ([account, kind]) => ({ account, kind }) },
  }
}

test('the confirmed listening cutoff survives reload and account cache writes', async t => {
  installGlobals(t, sharedBrowserStorage())
  const cache = accountCache()
  const tab = await cache.open('first')
  assert.equal(await cache.listeningCutoff('first', 100), 100)
  await tab.save()
  const reopened = accountCache()
  assert.equal(await reopened.listeningCutoff('first'), 100)
  assert.equal(await reopened.listeningCutoff('first', 50), 100)
  assert.equal(await reopened.listeningCutoff('second'), undefined)
})

test('a tab saving its older snapshot keeps pending edits and retries another tab stored', async t => {
  installGlobals(t, sharedBrowserStorage())
  const resolve = async changes => changes.map(({ local, server }) => ({
    value: { payload: [server?.payload, local?.payload].filter(Boolean).join('+') },
  }))
  const openTab = async () => {
    const tab = await accountCache().open('account')
    return { ...tab, settings: new SettingsSync({}, tab.value.settings, resolve, confirm, tab.save) }
  }
  const first = await openTab()
  const second = await openTab()
  const retry = { records: [], saved: ['song'], uncertain: [] }
  first.value.additions.selection = retry
  await first.settings.addEdit({ [names.hidden]: { payload: 'first' } })
  await second.settings.addEdit({ [names.hidden]: { payload: 'second' } })
  second.value.settings.values[names.accent] = { payload: 'blue' }
  await second.save()

  const reopened = await openTab()
  const payloads = Object.values(reopened.value.settings.pending).map(edit => edit.value.payload)
  assert.deepEqual(payloads.sort(), ['first', 'second'])
  assert.deepEqual(reopened.value.additions, { selection: retry })
  assert.equal(reopened.value.settings.values[names.accent].payload, 'blue')

  await second.adoptPending()
  assert.equal(Object.keys(second.value.settings.pending).length, 2)
  second.value.settings.pending = {}
  await second.save()
  await first.adoptPending()
  assert.deepEqual(first.value.settings.pending, {})
  assert.deepEqual(first.value.additions, { selection: retry })
})

test('failed account checks keep unsent edits and signing out discards them', async t => {
  const { createCloud } = await import('./index.ts')
  installGlobals(t, sharedBrowserStorage())
  installLocalStorage(t)
  const never = new Promise(() => {})
  let identify = async () => { throw new Error('Offline') }
  let setUp = async () => ({ userRecordName: 'owner' })
  installBrowser(t, {
    setUpAuth: () => setUp(),
    fetchCurrentUserIdentity: () => identify(),
    whenUserSignsIn: () => never,
    whenUserSignsOut: () => never,
    signOut() {},
    privateCloudDatabase: noZones,
    sharedCloudDatabase: noZones,
  })
  const key = await opaqueKey('iCloud.test', 'development', 'owner')
  const snapshot = async () => (await accountCache().open(key)).value
  const stored = async () => (await snapshot()).settings.pending
  const seeded = await accountCache().open(key)
  const edit = { name: names.accent, value: { payload: 'pink', modifiedAt: 1 } }
  seeded.value.settings.pending.edit = edit
  await seeded.save()
  const library = { cloud: { subscribeEdits() {}, activate: publishCloudOwner, async apply() {}, settings: () => never } }

  await assert.rejects(createCloud(library).signIn())
  await new Promise(resolve => setTimeout(resolve, 10))
  assert.deepEqual(await stored(), { edit })

  const expired = async () => { throw { serverErrorCode: 'AUTHENTICATION_REQUIRED' } }
  identify = expired
  await assert.rejects(createCloud(library).signIn(), /session ended/)

  library.cloud.settings = async (scope, changes) => changes.map(({ local, server }) =>
    local || server ? { value: local ?? server, write: false } : null)
  const checking = Promise.withResolvers()
  const signedIn = async () => ({ userRecordName: 'owner' })
  identify = signedIn
  const expiring = createCloud(library)
  await expiring.signIn()
  identify = () => checking.promise
  const saving = assert.rejects(expiring.setAccent('green'), /waiting for iCloud/)
  await new Promise(resolve => setTimeout(resolve, 10))
  checking.reject({ serverErrorCode: 'AUTHENTICATION_REQUIRED' })
  await saving
  assert.equal(expiring.state.phase, 'paused')
  assert.equal(expiring.state.signInRequired, false)
  assert.equal(expiring.state.accent, 'green')
  const payloads = Object.values(await stored()).map(({ value }) => value.payload)
  assert.deepEqual(payloads.sort(), ['green', 'pink'])

  const working = setUp
  setUp = async () => { throw new Error('Offline') }
  await assert.rejects(expiring.signIn(), /couldn’t finish/)
  assert.equal(expiring.state.phase, 'paused')
  assert.equal(expiring.state.accent, 'green')

  setUp = working
  identify = signedIn
  await expiring.signIn()
  assert.equal(expiring.state.phase, 'signedIn')

  const cloud = createCloud(library)
  await cloud.signIn()
  const otherTab = await accountCache().open(key)
  otherTab.value.settings.pending.unseen = edit
  otherTab.value.additions.selection = { records: [], saved: [], uncertain: ['song'] }
  await otherTab.save()
  await cloud.signOut()
  assert.equal(cloud.state.signInRequired, true)
  await expiring.setAccent('red').catch(() => {})
  await new Promise(resolve => setTimeout(resolve, 10))
  const { settings, playlists, additions } = await snapshot()
  assert.deepEqual({ settings, playlists }, { settings: { values: {}, pending: {} }, playlists: {} })
  assert.deepEqual(additions.selection.uncertain, ['song'])
})

test('signing out in one tab signs out the others', async t => {
  const { createCloud } = await import('./index.ts')
  const never = new Promise(() => {})
  let setUp = async () => ({ userRecordName: 'owner' })
  const container = {
    setUpAuth: () => setUp(),
    async fetchCurrentUserIdentity() { return { userRecordName: 'owner' } },
    whenUserSignsIn: () => never,
    whenUserSignsOut: () => never,
    signOut() {},
    privateCloudDatabase: noZones,
    sharedCloudDatabase: noZones,
  }
  installBrowser(t, container)
  installLocalStorage(t)
  const library = { cloud: { subscribeEdits() {}, activate: publishCloudOwner, async apply() {}, async settings() { return [] } } }
  const tabs = [createCloud(library), createCloud(library)]
  await Promise.all(tabs.map(tab => tab.signIn()))
  const restored = Promise.withResolvers()
  setUp = () => restored.promise
  tabs.push(createCloud(library))
  await tabs[0].signOut()
  assert.equal(tabs[1].state.phase, 'signedIn')
  window.dispatchEvent(Object.assign(new Event('storage'), { key: null }))
  restored.resolve({ userRecordName: 'owner' })
  await new Promise(resolve => setTimeout(resolve, 10))
  for (const tab of tabs) {
    assert.equal(tab.state.phase, 'signedOut')
    assert.equal(tab.state.signInRequired, true)
  }
})

test('a saved sign-in that failed to restore tries again when the network returns', async t => {
  const { createCloud } = await import('./index.ts')
  const never = new Promise(() => {})
  let offline = true
  installBrowser(t, {
    async setUpAuth() {
      if (offline) throw new Error('Offline')
      return { userRecordName: 'owner' }
    },
    async fetchCurrentUserIdentity() { return { userRecordName: 'owner' } },
    whenUserSignsIn: () => never,
    whenUserSignsOut: () => never,
    privateCloudDatabase: noZones,
    sharedCloudDatabase: noZones,
  })
  installLocalStorage(t, [['ensemble.icloud.restore.iCloud.test.development', 'yes']])
  const cloud = createCloud({ cloud: {
    subscribeEdits() {}, async activate() {}, async apply() {}, async settings() { return [] },
  } })
  const reached = phase => new Promise(resolve => cloud.subscribe(state => { if (state.phase === phase) resolve() }))
  await reached('signedOut')
  offline = false
  window.dispatchEvent(new Event('online'))
  await reached('signedIn')
  assert.equal(cloud.state.problem, undefined)
})

test('an open page keeps renewing its iCloud session without focus', async t => {
  const { createCloud } = await import('./index.ts')
  const never = new Promise(() => {})
  let checked
  installBrowser(t, {
    async setUpAuth() { return { userRecordName: 'owner' } },
    async fetchCurrentUserIdentity() {
      checked?.()
      return { userRecordName: 'owner' }
    },
    whenUserSignsIn: () => never,
    whenUserSignsOut: () => never,
    privateCloudDatabase: noZones,
    sharedCloudDatabase: noZones,
  })
  installLocalStorage(t, [['ensemble.icloud.restore.iCloud.test.development', 'yes']])
  const cloud = createCloud({ cloud: {
    subscribeEdits() {}, async activate() {}, async apply() {}, async settings() { return [] },
  } })
  await new Promise(resolve => cloud.subscribe(state => { if (state.phase === 'signedIn') resolve() }))
  const renewed = new Promise(resolve => { checked = resolve })
  window.dispatchEvent(new Event('test:interval'))
  await renewed
  assert.equal(cloud.state.phase, 'signedIn')
})

test('a share link is accepted only after iCloud identifies a playlist', async () => {
  const sharedZone = { ...zoneID, ownerRecordName: 'friend' }
  const link = 'https://www.icloud.com/share/token'
  let metadata
  let accepts = 0
  const sharedCloudDatabase = {
    async fetchAllRecordZones() { return { zones: [{ zoneID: sharedZone }] } },
    async fetchRecordZoneChanges() { return page(sharedZone, [root], 'cursor') },
    async fetchRecords() { return { records: [] } },
  }
  const client = new PlaylistSync({
    privateCloudDatabase: noZones, sharedCloudDatabase,
    async fetchRecordInfos() {
      if (!metadata) throw new Error('Offline')
      return { results: [metadata] }
    },
    async acceptShares() {
      accepts++
      throw new Error('Reply lost')
    },
  }, 'owner', {}, confirm, noop)
  const unidentified = [
    undefined,
    { serverErrorCode: 'INTERNAL_ERROR' },
    { record: { recordName: 'share', recordType: 'cloudkit.share' } },
    { zoneID: { zoneName: 'Notes', ownerRecordName: 'friend' } },
    { zoneID: sharedZone, rootRecord: { recordName: 'note', recordType: 'Note' } },
  ]
  for (metadata of unidentified) await assert.rejects(client.openShareLink(link), /Shared Playlist/)
  assert.equal(accepts, 0)
  metadata = { zoneID: sharedZone }
  assert.match(await client.openShareLink(link), /^shared:/)
  assert.equal(accepts, 1)
})

test('pin writes round-trip native dates and preserve unseen entries on a change-tag conflict', async () => {
  const visible = {
    id: '42', sourceCompositeKey: 'plex:account:server:1', type: 'album', title: 'Visible', pinnedDate: 150,
    futureField: { value: true },
  }
  const unavailable = { ...visible, id: '43', title: 'Unavailable' }
  const future = { id: '44', sourceCompositeKey: 'other:account', type: 'artist', title: 'Future', pinnedDate: 200, extraFutureField: 'keep' }
  const nativePayload = JSON.stringify([visible, unavailable, future])
  let server = record(names.pins, JSON.stringify([visible]), 'first')
  const saved = []
  const client = new SettingsSync({
    async fetchRecords() { return { records: [server] } },
    newRecordsBatch() {
      return {
        update(edit) { saved.push(edit); return this },
        async commit() {
          if (saved.length === 1) {
            server = record(names.pins, nativePayload, 'second')
            return { errors: [{ serverErrorCode: 'CONFLICT' }] }
          }
          return { records: [{ ...saved.at(-1), recordChangeTag: 'third' }] }
        },
      }
    },
  }, settingsCache(), async changes => changes.map(({ local, server }) => local || server
    ? { value: local ?? server, write: !!local } : null), confirm, noop)

  const target = { id: '45', sourceCompositeKey: '', type: 'playlist', title: 'Shared' }
  await client.editPins({ kind: 'pin', targets: [target] })
  assert.deepEqual(saved.map(edit => edit.recordChangeTag), ['first', 'second'])
  const savedPins = JSON.parse(saved.at(-1).fields.payload.value)
  assert.deepEqual(savedPins.slice(0, 3), [visible, unavailable, future])
  assert.ok(Math.abs(savedPins[3].pinnedDate + 978307200 - Date.now() / 1000) < 2)
  assert.deepEqual((await client.projection()).pins, [visible, unavailable, future, savedPins[3]])

  server = record(names.pins, JSON.stringify(savedPins), 'third')
  await client.editPins({ kind: 'reorder', ids: ['45', 'plex:account:server:1||42'] })
  assert.deepEqual(JSON.parse(saved.at(-1).fields.payload.value), [savedPins[3], unavailable, future, visible])
  server = record(names.pins, nativePayload, 'new-schema', { schemaVersion: { value: 2 } })
  await assert.rejects(client.editPins({ kind: 'unpin', ids: ['45'] }))
  assert.equal(saved.length, 3)
})

test('Now Playing edits swap visible buttons and preserve native-only, hidden and future data on retry', async () => {
  const native = { slots: ['info', 'favorite', 'addToLibrary', 'shareAudioFile', 'future'], extra: true }
  let server = record('ensemble.sync.nowPlayingActions', JSON.stringify(native), 'first')
  const saved = []
  const client = new SettingsSync({
    async fetchRecords() { return { records: [server] } },
    newRecordsBatch() {
      return {
        update(edit) { saved.push(edit); return this },
        async commit() {
          if (saved.length === 1) {
            native.slots[2] = 'newAction'
            server = record(names.actions, JSON.stringify(native), 'second')
            return { errors: [{ serverErrorCode: 'CONFLICT' }] }
          }
          server = { ...saved.at(-1), recordChangeTag: 'third' }
          return { records: [server] }
        },
      }
    },
  }, settingsCache(), async changes => changes.map(({ local, server }) => local || server
    ? { value: local ?? server, write: !!local } : null), confirm, noop)
  await client.editActions({ index: 0, action: 'favorite' })
  assert.deepEqual(JSON.parse(server.fields.payload.value), { ...native, slots: ['favorite', 'info', ...native.slots.slice(2)] })
  await client.editActions('reset')
  assert.deepEqual((await client.projection()).actions, ['airPlay', 'favorite', 'newAction'])
  await assert.rejects(client.editActions({ index: 2, action: null }))
  server = record(names.actions, '{"slots":[42]}', 'bad')
  await assert.rejects(client.editActions('reset'))
  assert.equal(saved.length, 3)
})

test('adding skips copies already in the Shared Playlist, repeated in the same add or added before a retry', async () => {
  const stored = []
  let lost = false
  const database = {
    async fetchAllRecordZones() { return { zones: [{ zoneID }] } },
    async fetchRecordZoneChanges() { return page(zoneID, [root, ...stored], 'cursor') },
    newRecordsBatch() {
      const records = []
      return {
        create(record) { records.push(record) },
        async commit() {
          if (lost) throw new Error('Reply lost')
          stored.push(...records)
          return { records }
        },
      }
    },
  }
  const additions = {}
  const container = { privateCloudDatabase: database, sharedCloudDatabase: noZones }
  const client = new PlaylistSync(container, 'owner', {}, confirm, noop, additions)
  const { loaded: [playlist] } = await client.refresh()
  const song = key => ({ title: 'Same title', plexServerID: 'home', plexRatingKey: key })
  const add = (...keys) => client.add(playlist.id, keys, async () => keys.map(song))
  await add('1')
  await add('1', '2', '2')
  assert.deepEqual(stored.map(record => record.fields.plexRatingKey.value), ['1', '2'])
  await assert.rejects(add('2', '1'), /already in this playlist/)
  assert.equal(stored.length, 2)
  assert.deepEqual(additions, {})
  lost = true
  await assert.rejects(add('3', '4'), /hasn’t confirmed 2/)
  lost = false
  await add('3')
  await add('3', '4')
  assert.deepEqual(stored.map(record => record.fields.plexRatingKey.value), ['1', '2', '3', '4'])
  assert.deepEqual(additions, {})
})
