import assert from 'node:assert/strict'
import { registerHooks } from 'node:module'
import test from 'node:test'

registerHooks({
  resolve(specifier, context, nextResolve) {
    const local = context.parentURL?.includes('/library/') && specifier.startsWith('./') && !specifier.endsWith('.ts')
    return nextResolve(local ? specifier + '.ts' : specifier, context)
  },
})

const { collectChanges, liveTargets, retryDelay } = await import('./live.ts')
const { updateLiveSection } = await import('./liveRefresh.ts')
const timeline = (...TimelineEntry) => JSON.stringify({ NotificationContainer: { type: 'timeline', TimelineEntry } })

test('live hints coalesce by item and account-scoped section, ignoring unrelated and malformed events', () => {
  const sources = [
    { key: 'plex:a:host:1', enabled: true }, { key: 'plex:a:host:2', enabled: false },
    { key: 'plex:b:host:3', enabled: true },
  ]
  const targets = liveTargets(sources, key => key)
  assert.deepEqual([...targets].map(([key, value]) => [key, [...value.sections]]),
    [['plex:a:host', ['1']], ['plex:b:host', ['3']]])
  const changes = { sections: new Map(), playlists: new Set() }
  const section = targets.get('plex:a:host').sections
  collectChanges(timeline(
    { sectionID: '1', itemID: '7', type: 10, state: 5 },
    { sectionID: '1', itemID: '7', type: 10, state: 9 },
    { sectionID: '3', itemID: '8', type: 10, state: 5 },
    { sectionID: '1', itemID: '8', type: 10, state: 3 },
    { itemID: '8', type: 15, state: 5 },
    { itemID: '9', sectionID: '1', type: '__proto__', state: 5 },
  ), changes, section)
  collectChanges('{', changes, section)
  assert.deepEqual([...changes.sections], [['1', new Map([['tracks:7', { id: '7', kind: 'tracks', deleted: true }]])]])
  assert.deepEqual([...changes.playlists], ['8'])
  assert.deepEqual([0, 1, 2, 8, 99].map(retryDelay), [1000, 2000, 4000, 60000, 60000])
})

test('an update reads one item and an unconfirmed removal cannot replace a cached section', async () => {
  const track = { key: '/library/metadata/7', ratingKey: '7', title: 'Old', type: 'track' }
  const known = { key: 'plex:a:host:1', serverID: 'host', server: 'Host', library: 'Music', tracks: [track], artists: [], albums: [], genres: [] }
  const changes = new Map([['tracks:7', { id: '7', kind: 'tracks', deleted: false }]])
  const calls = []
  const reader = { container: async path => {
    calls.push(path)
    return { size: 1, totalSize: 1, Metadata: [{ ...track, title: 'New' }] }
  } }
  let saved = known
  const commit = async section => { saved = section }
  await updateLiveSection(reader, known, '1', changes, commit)
  assert.deepEqual(calls, ['/library/metadata/7'])
  assert.equal(saved.tracks[0].title, 'New')
  assert.equal(known.tracks[0].title, 'Old')
  changes.get('tracks:7').deleted = true
  reader.container = async () => ({ size: 0 })
  await assert.rejects(updateLiveSection(reader, saved, '1', changes, commit), /incomplete/)
  assert.equal(saved.tracks[0].title, 'New')
})

test('playlist notifications require proof of completeness before dropping cached playlists', async () => {
  const { updateLivePlaylists } = await import('./liveRefresh.ts')
  const known = { key: 'plex:a:host', serverID: 'host', lists: [
    { item: { key: '/playlists/7', ratingKey: '7', title: 'Keep' }, entries: [] },
  ] }
  const reader = { container: async () => ({ size: 0 }) }
  assert.deepEqual(await updateLivePlaylists(reader, known, new Set(['7'])), known)
  reader.container = async () => ({ size: 0, totalSize: 0 })
  assert.deepEqual((await updateLivePlaylists(reader, known, new Set(['7']))).lists, [])
})
