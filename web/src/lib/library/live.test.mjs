import assert from 'node:assert/strict'
import { once } from 'node:events'
import { createServer } from 'node:http'
import { registerHooks } from 'node:module'
import test from 'node:test'
import { setTimeout as delay } from 'node:timers/promises'

registerHooks({
  resolve(specifier, context, nextResolve) {
    const local = context.parentURL?.includes('/library/') && specifier.startsWith('./') && !specifier.endsWith('.ts')
    return nextResolve(local ? specifier + '.ts' : specifier, context)
  },
})

const { collectChanges, LiveUpdates, liveTargets, retryDelay } = await import('./live.ts')
const { updateLiveSection } = await import('./liveRefresh.ts')
const { PlexAccount, PlexServer } = await import('./plex.ts')
const timeline = (...TimelineEntry) => JSON.stringify({ NotificationContainer: { type: 'timeline', TimelineEntry } })

test('live hints coalesce by item and account-scoped section, ignoring unrelated and malformed events', () => {
  const sources = [
    { key: 'plex:a:host:1', enabled: true }, { key: 'plex:a:host:2', enabled: false },
    { key: 'plex:b:host:3', enabled: true },
  ]
  const targets = liveTargets(sources, key => ({ origin: key }))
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
  collectChanges(JSON.stringify({ TimelineEntry: { sectionID: '-1', itemID: '9', type: 15, state: 5 } }), changes, section, 'timeline')
  assert.deepEqual([...changes.sections], [['1', new Map([['tracks:7', { id: '7', kind: 'tracks', deleted: true }]])]])
  assert.deepEqual([...changes.playlists], ['8', '9'])
  assert.deepEqual([0, 1, 2, 8, 99].map(retryDelay), [1000, 2000, 4000, 60000, 60000])
})

test('successive 41-item hints read batches of metadata without rescanning 19,000 tracks', async () => {
  const tracks = Array.from({ length: 19_000 }, (_, index) => ({
    ratingKey: String(index + 1), key: '/library/metadata/' + (index + 1), type: 'track', title: 'Old',
  }))
  let saved = { key: 'plex:a:host:1', serverID: 'host', server: 'Host', library: 'Music', tracks, artists: [], albums: [], genres: [] }
  const calls = []
  const reader = { container: async path => {
    assert.match(path, /^\/library\/metadata\//)
    calls.push(path)
    const Metadata = path.split('/').at(-1).split(',').map(id => ({ ...tracks[Number(id) - 1], title: 'New', librarySectionID: 1 }))
    return { size: Metadata.length, Metadata }
  } }
  for (const start of [1, 42]) {
    const changes = { sections: new Map(), playlists: new Set() }
    collectChanges(timeline(...Array.from({ length: 41 }, (_, index) => ({
      sectionID: '1', itemID: String(start + index), type: 10, state: 5,
    }))), changes, new Set(['1']))
    await updateLiveSection(reader, saved, '1', changes.sections.get('1'), async updated => { saved = updated })
  }
  assert.equal(calls.length, 2)
  assert.equal(saved.tracks.filter(track => track.title === 'New').length, 82)
})

test('Plex streams use header auth, coalesce catch-up, and release hidden connections', { timeout: 10_000 }, async t => {
  const requests = []
  const sockets = []
  const token = 'test-only'
  let opens = 0
  const server = createServer((request, response) => {
    const mode = request.headers['x-plex-client-identifier']
    requests.push({ url: request.url, mode, auth: request.headers['x-plex-token'], method: request.method })
    if (mode === 'denied' || mode === 'unsupported') {
      response.writeHead(mode === 'denied' ? 401 : 500).end()
      return
    }
    response.writeHead(200, { 'Content-Type': 'text/event-stream; charset=utf-8' })
    response.flushHeaders()
    sockets.push(response)
    const open = ++opens
    if (open === 1) {
      response.write('event: ti')
      setImmediate(() => {
        response.write('meline\r')
        setImmediate(() => {
          response.write('\ndata: {"TimelineEntry":[\r\ndata: {"itemID":"7","type":15,"state":5}]}\r\n\r\n')
          response.write('event: timeline\ndata: {"NotificationContainer":{"TimelineEntry":[{"itemID":"8","type":15,"state":5}]}}\n\n')
        })
      })
    }
  })
  server.listen(0, '127.0.0.1')
  t.after(() => { server.close(); server.closeAllConnections() })
  await once(server, 'listening')
  const makeServer = mode => {
    const plex = new PlexServer(new PlexAccount(mode, async () => false), { connections: [] },
      token, new AbortController().signal)
    plex.origin = 'http://127.0.0.1:' + server.address().port
    return plex
  }
  const following = new Map(['ok', 'denied', 'unsupported'].map(mode => {
    const server = makeServer(mode)
    return [mode, { server, origin: server.origin, sections: new Set(['1']) }]
  }))
  const attempts = []
  const first = Promise.withResolvers()
  const retry = Promise.withResolvers()
  const reconnected = Promise.withResolvers()
  const resumed = Promise.withResolvers()
  const live = new LiveUpdates(async (_key, changes) => {
    attempts.push({ sections: [...changes.sections], playlists: [...changes.playlists] })
    if (attempts.length === 1) {
      first.resolve()
      return
    }
    changes.sections.clear()
    changes.playlists.clear()
    if (attempts.length === 2) retry.resolve()
    else if (attempts.length === 3) reconnected.resolve()
    else resumed.resolve()
  })
  t.after(() => live.follow(new Map()))
  live.follow(following)
  await first.promise
  await retry.promise
  assert.deepEqual(attempts, [{ sections: [], playlists: ['7', '8'] }, { sections: [], playlists: ['7', '8'] }])
  sockets[0].destroy()
  await reconnected.promise
  assert.deepEqual(attempts[2], { sections: [['1', null]], playlists: ['*'] })
  const closedOnHide = once(sockets[1], 'close')
  live.follow(following, false)
  await closedOnHide
  await delay(50)
  assert.equal(opens, 2)
  live.follow(following, true)
  await resumed.promise
  assert.deepEqual(attempts[3], { sections: [['1', null]], playlists: ['*'] })
  const failures = requests.filter(({ mode }) => mode === 'unsupported').length
  assert.ok(failures >= 2)
  assert.equal(requests.filter(({ mode }) => mode === 'denied').length, 1)
  assert.ok(requests.every(request => request.url === '/:/eventsource/notifications' && request.auth === token && request.method === 'GET'))
  assert.equal(opens, 3)
  const closedOnRemoval = once(sockets[2], 'close')
  live.follow(new Map())
  await closedOnRemoval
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

test('playlist refreshes trust the item total and need proof of completeness before dropping cached playlists', async () => {
  const { refreshPlaylists } = await import('./cache.ts')
  const playlist = { key: '/playlists/7/items', ratingKey: '7', title: 'Keep', type: 'playlist' }
  const track = { key: '/library/metadata/7', ratingKey: '7', title: 'Keep this too', type: 'track' }
  const known = { key: 'plex:a:host', serverID: 'host', lists: [{ item: playlist, entries: [track] }] }
  const reader = { container: async () => ({ size: 0 }) }
  const empty = { ...known, lists: [] }
  assert.deepEqual(await refreshPlaylists(reader, empty, new Set(['7'])), { data: empty, confirmed: false })
  for (const touched of [undefined, new Set(['7'])]) {
    assert.deepEqual(await refreshPlaylists(reader, known, touched), { data: known, confirmed: false })
    reader.container = async path => path === '/playlists'
      ? { size: 1, totalSize: 1, Metadata: [playlist] } : { size: 0 }
    assert.deepEqual(await refreshPlaylists(reader, known, touched), { data: known, confirmed: false })
    const other = { ...playlist, key: '/playlists/8/items', ratingKey: '8', title: 'New', leafCount: 3 }
    reader.container = async path => path === '/playlists' ? { size: 2, totalSize: 2, Metadata: [playlist, other] }
      : path.includes('/8/') ? { size: 1, totalSize: 1, Metadata: [track] } : { size: 0 }
    assert.deepEqual(await refreshPlaylists(reader, known, touched), {
      data: { ...known, lists: [...known.lists, { item: other, entries: [track] }] }, confirmed: false,
    })
    reader.container = async () => ({ size: 1, totalSize: 1, Metadata: [track] })
    await assert.rejects(refreshPlaylists(reader, known, touched), /inconsistent/)
    reader.container = async path => path === '/playlists'
      ? { size: 1, Metadata: [{ ...playlist, leafCount: 0 }] } : { size: 0 }
    assert.deepEqual((await refreshPlaylists(reader, known, touched)).data.lists[0].entries, [])
    reader.container = async () => ({ size: 0, totalSize: 0 })
    assert.deepEqual((await refreshPlaylists(reader, known, touched)).data.lists, [])
    reader.container = async () => ({ size: 0 })
  }
})
