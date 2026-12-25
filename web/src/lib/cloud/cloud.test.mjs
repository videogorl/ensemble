import assert from 'node:assert/strict'
import { registerHooks } from 'node:module'
import test from 'node:test'

registerHooks({
  resolve(specifier, context, nextResolve) {
    if (context.parentURL?.includes('/lib/cloud/') && specifier === './transport') {
      return nextResolve('./transport.ts', context)
    }
    return nextResolve(specifier, context)
  },
})

const { SettingsSync, names } = await import('./settings.ts')
const { PlaylistSync } = await import('./playlists.ts')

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
  cached.pending[names.flags] = local
  await client.flush()
  assert.deepEqual(updates.map(update => update.recordChangeTag), ['first', 'second'])
  assert.deepEqual(JSON.parse(calls[1].server.payload), [serverOnly])
  assert.equal(calls[1].local, local)
  assert.deepEqual(JSON.parse(updates[1].fields.payload.value), [JSON.parse(local.payload)[0], serverOnly])
  assert.deepEqual(Object.keys(updates[1].fields).sort(), ['modifiedAt', 'payload'])
  assert.equal(cached.pending[names.flags], undefined)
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
  cached.pending[names.accent] = { payload: 'blue', modifiedAt: 100 }
  await assert.rejects(client.flush(), /waiting to sync/)
  assert.equal(cached.pending[names.accent].payload, 'blue')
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
