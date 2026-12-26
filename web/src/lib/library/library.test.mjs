import assert from 'node:assert/strict'
import { registerHooks } from 'node:module'
import test from 'node:test'

registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier.startsWith('./') && !specifier.endsWith('.ts') && context.parentURL?.includes('/library/')) {
      return nextResolve(specifier + '.ts', context)
    }
    return nextResolve(specifier, context)
  },
})

const { CatalogCache, completeMusicSections, replaceSection } = await import('./cache.ts')
const { PlexAccount, PlexError, PlexServer, selectAddress } = await import('./plex.ts')
const { PreferenceProjection } = await import('./preferences.ts')
const { Catalog, serverUnreachable } = await import('./catalog.ts')
const { bindCloudOwner, legacySessionKey, readSessions, removeSession, restoreCloudOwner, sessionsKey, setSession, writeSessions } =
  await import('./session.ts')

test('a library switched off in the apps is off on the web', () => {
  const rules = ({ settings }) => ({ ...settings.local, ...settings.remote })
  const projection = new PreferenceProjection(rules, {
    hiddenMutations: [], libraryFlags: [{ key: 'account:server:1', isEnabled: false }],
  })
  assert.equal(projection.isEnabled('plex:account:server:1'), false)
  assert.equal(projection.isEnabled('plex:account:server:2'), true)
})

test('Plex stream selection normalizes string bitrate before falling back to the media bitrate', async () => {
  const origin = 'https://home.plex.direct'
  const server = new PlexServer(new PlexAccount('browser'), {
    clientIdentifier: 'server', connections: [{ uri: origin }],
  }, 'fixture', new AbortController().signal)
  server.origin = origin
  const audio = { id: 1, streamType: 2, bitrate: '128' }
  const item = { ratingKey: '1', Media: [{ bitrate: 400, Part: [{ key: '/library/parts/1/file', Stream: [audio] }] }] }
  assert.equal(new URL((await server.stream(item, 'low')).direct.url).pathname, '/library/parts/1/file')
  audio.bitrate = 'unknown'
  const fallback = await server.stream(item, 'low')
  assert.equal(fallback.direct, undefined)
  assert.equal(new URL(fallback.hls.url).searchParams.get('musicBitrate'), '128')
})

test('a truncated track page leaves the entire previous section in the cache', async () => {
  const source = { key: 'plex:account:server:1', serverID: 'server', server: 'Music', library: 'Library' }
  const old = { ...source, artists: [], albums: [], tracks: [{ key: '/library/metadata/3', ratingKey: '3' }], genres: [] }
  const cache = new Map([[source.key, old]])
  let problem = 'truncated'
  const server = {
    async container(path, query) {
      if (query.type !== '10') return { offset: 0, size: 0, totalSize: 0 }
      const offset = Number(query['X-Plex-Container-Start'])
      if (offset === 0) return {
        offset, size: 1, totalSize: 2, Metadata: [{ key: '/library/metadata/4', ratingKey: '4' }],
      }
      return problem === 'truncated' ? { offset, size: 0, totalSize: 2 } : {
        offset, size: 1, totalSize: 2, Metadata: [{ key: '/library/metadata/5', ratingKey: '5',
          librarySectionID: problem === 'wrong section' ? 2 : 1 }],
      }
    },
  }
  const commit = async section => { cache.set(section.key, section) }
  await assert.rejects(replaceSection(server, source, '1', commit), /incomplete/)
  assert.equal(cache.get(source.key), old)
  problem = 'wrong section'
  await assert.rejects(replaceSection(server, source, '1', commit), /inconsistent/)
  assert.equal(cache.get(source.key), old)
  problem = ''
  await replaceSection(server, source, '1', commit)
  assert.deepEqual(cache.get(source.key).tracks.map(track => track.ratingKey), ['4', '5'])
})

test('starts every eligible route together and prefers a better reply within the grace period', async () => {
  const home = 'https://home.plex.direct'
  const remote = 'https://remote.plex.direct'
  const relay = 'https://relay.plex.direct'
  const addresses = [
    { uri: home, local: true }, { uri: remote, local: false }, { uri: relay, relay: true },
    { uri: 'http://home.plex.direct', local: true }, { uri: 'https://remote.plex.direct.example', local: true },
    { uri: 'https://name@home.plex.direct', local: true },
  ]
  const probes = new Map()
  const chosen = selectAddress(addresses, origin => new Promise(resolve => probes.set(origin, resolve)), 100)
  await Promise.resolve()
  assert.deepEqual([...probes.keys()], [home, remote, relay])
  probes.get(relay)({ playable: true })
  probes.get(remote)({ playable: true })
  probes.get(home)({ playable: true })
  assert.equal(await chosen, home)
})

test('returns the responsive remote route after a short grace period and aborts the remaining probe', async () => {
  const home = 'https://home.plex.direct'
  const remote = 'https://remote.plex.direct'
  let canceled = false
  const chosen = await selectAddress([{ uri: home, local: true }, { uri: remote, local: false }], (origin, signal) => {
    if (origin === remote) return Promise.resolve({ playable: true })
    return new Promise((_, reject) => {
      signal.addEventListener('abort', () => { canceled = true; reject(signal.reason) }, { once: true })
    })
  }, 5)
  assert.equal(chosen, remote)
  assert.equal(canceled, true)
})

test('waits for a route the page can play from and settles for a data-only route when none can', async () => {
  const home = 'https://home.plex.direct'
  const remote = 'https://remote.plex.direct'
  const addresses = [{ uri: home, local: true }, { uri: remote, local: false }]
  const reply = remotePlays => async origin => {
    if (origin === remote) await new Promise(resolve => setTimeout(resolve, 20))
    return { playable: origin === remote && remotePlays }
  }
  assert.equal(await selectAddress(addresses, reply(true), 5), remote)
  assert.equal(await selectAddress(addresses, reply(false), 5), home)
  const stalled = origin => origin === home ? Promise.resolve({ playable: false }) : new Promise(() => {})
  assert.equal(await selectAddress(addresses, stalled, 5, 10), home)
})

test('only a complete section listing can prove that a music library was removed', async () => {
  const music = { key: '1', type: 'artist', title: 'Music' }
  const movies = { key: '2', type: 'movie', title: 'Movies' }
  const list = reply => completeMusicSections({ container: async () => reply })
  assert.deepEqual(await list({ size: 2, Directory: [music, movies] }), { sections: [music], complete: true })
  assert.deepEqual(await list({ size: 0 }), { sections: [], complete: false })
  assert.deepEqual(await list({ size: 0, totalSize: 0 }), { sections: [], complete: true })
  for (const reply of [
    { size: 1, Metadata: [movies] },
    { size: 2, Directory: [movies] },
    { size: 1, totalSize: 2, Directory: [movies] },
    { size: 2, Directory: [movies, null] },
    { size: 2, Directory: [movies, { key: '1', title: 'Music' }] },
    { size: 2, Directory: [movies, { ...music, key: '2' }] },
  ]) await assert.rejects(list(reply), /incomplete/)
})


test('imports legacy Plex storage and reconciles old-tab sign-in and sign-out with new-tab writes', () => {
  const values = new Map()
  const storage = {
    getItem: key => values.get(key) ?? null,
    setItem: (key, value) => values.set(key, value),
    removeItem: key => values.delete(key),
  }
  const session = (id, token = id) => ({ account: { id, name: id }, token, clientID: id + '-client' })
  const original = session('first')
  const { clientID, ...legacy } = original
  storage.setItem('ensemble.plex.client', JSON.stringify(clientID))
  storage.setItem(legacySessionKey, JSON.stringify(legacy))
  const edit = change => writeSessions(storage, change(readSessions(storage)))
  const ids = () => readSessions(storage).accounts.map(({ account }) => account.id)
  edit(current => bindCloudOwner(current, 'owner-a'))
  assert.deepEqual(readSessions(storage).accounts, [original])

  edit(current => setSession(current, session('second')))
  edit(current => setSession(current, session('third')))
  edit(current => setSession(current, session('second', 'renewed')))
  assert.deepEqual(ids(), ['first', 'second', 'third'])
  assert.equal(readSessions(storage).accounts[1].token, 'renewed')
  assert.equal(storage.getItem(legacySessionKey), JSON.stringify(legacy))

  storage.removeItem(legacySessionKey)
  edit(current => current)
  assert.deepEqual(ids(), ['second', 'third'])
  assert.equal(storage.getItem(legacySessionKey), null)

  storage.setItem(legacySessionKey, JSON.stringify({ ...legacy, token: 'old-tab-login' }))
  edit(current => current)
  assert.deepEqual(ids(), ['second', 'third', 'first'])
  assert.equal(readSessions(storage).accounts[2].token, 'old-tab-login')
  edit(current => removeSession(current, 'second'))
  assert.deepEqual(ids(), ['third', 'first'])
  edit(current => bindCloudOwner(current, 'owner-b'))
  assert.deepEqual(ids(), [])
  assert.equal(storage.getItem(legacySessionKey), null)
  assert.equal(JSON.parse(storage.getItem(sessionsKey)).epoch, 1)
})

test('session reconciliation waits for the revision and the iCloud owner to become visible', async () => {
  const { visibleSessions } = await import('./sessionRevision.ts')
  const expected = { accounts: [accountSession('alice')], cloudOwner: 'owner', epoch: 1, revision: 5 }
  let snapshot = JSON.stringify({ ...expected, accounts: [], revision: 4 })
  let owner = null
  const storage = { getItem: key => key === sessionsKey ? snapshot : owner }
  const events = new EventTarget()
  const waiting = visibleSessions(storage, 5, 'icloud.owner', events)
  snapshot = JSON.stringify(expected)
  events.dispatchEvent(new Event('storage'))
  owner = 'owner'
  events.dispatchEvent(new Event('storage'))
  assert.deepEqual(await waiting, expected)
})

test('publishes the legacy session before the versioned list', () => {
  const keys = []
  const storage = { getItem: () => null, setItem: key => keys.push(key), removeItem() {} }
  const first = setSession({ accounts: [], epoch: 0, revision: 1 }, accountSession('alice'))
  writeSessions(storage, first)
  assert.deepEqual(keys, [legacySessionKey, sessionsKey])
})

test('confirmed iCloud binding uses the revision owner over a stale legacy owner key', () => {
  const accounts = [accountSession('alice')]
  const sessions = { accounts, cloudOwner: 'current', revision: 3, epoch: 0 }
  assert.equal(bindCloudOwner(sessions, 'current', 'older'), sessions)
  assert.deepEqual(bindCloudOwner({ accounts, epoch: 0 }, 'current', 'older').accounts, [])
})

test('accounts sharing a Plex server keep their own playlist copies, artwork, and reachability', () => {
  const item = (ratingKey, title) => ({ key: '/library/metadata/' + ratingKey, ratingKey, title, thumb: '/thumb/' + ratingKey })
  const sections = ['alice', 'bob'].map(account => ({
    key: `plex:${account}:server:1`, serverID: 'server', server: 'Home', library: 'Music',
    tracks: [item('1', account)], artists: [], albums: [], genres: [],
  }))
  const playlists = sections.map(({ key, serverID, tracks }) => ({
    key: key.slice(0, -2), serverID, lists: [{ item: item('2', 'Playlist'), entries: tracks }],
  }))
  const rules = ({ names, project }) => {
    if (names) return names.titles.map(({ title }) => title ?? 'Unknown')
    assert.deepEqual(project.reachableServers, ['plex:bob:server'])
    assert.deepEqual(project.playlistTracks, [])
    const copyID = ({ sourceCompositeKey, id }) => sourceCompositeKey + '||' + id
    return {
      tracks: project.tracks.map(track => [copyID(track)]),
      playlists: project.playlists.map(copyID), playlistTracks: [], artists: [], albums: [], genres: [],
      hiddenArtists: [], hiddenAlbums: [], hiddenTracks: [], favorites: [], folded: {},
    }
  }
  const catalog = new Catalog(sections, playlists, {}, rules, 'en', sections.map(({ key }) => key),
    new Set(['plex:alice:server']), [])
  const alice = catalog.playlist('plex:alice:server||2').entries[0].track
  const bob = catalog.playlist('plex:bob:server||2').entries[0].track
  assert.equal(alice.title, 'alice')
  assert.equal(bob.title, 'bob')
  assert.equal(alice.unplayableReason, serverUnreachable)
  assert.equal(bob.unplayableReason, undefined)
  assert.equal(JSON.parse(alice.artwork)[0], 'plex:alice:server')
  assert.equal(JSON.parse(bob.artwork)[0], 'plex:bob:server')
  assert.equal(catalog.sharedSong(bob.id).plexServerID, 'server')
})


test('rollback sign-out drops all Plex sessions after a recorded iCloud owner disappears', () => {
  const accounts = ['alice', 'bob'].map(accountSession)
  const ownerKey = 'ensemble.icloud.owner.test'
  const saved = { accounts, epoch: 0 }
  const owned = bindCloudOwner(saved, 'owner')
  assert.equal(restoreCloudOwner(owned, { getItem: () => 'owner' }, ownerKey), owned)
  assert.equal(restoreCloudOwner(saved, { getItem: () => null }, ownerKey), saved)
  assert.throws(() => restoreCloudOwner(owned, { getItem() { throw Error('Storage unavailable') } }, ownerKey))
  const restored = restoreCloudOwner(owned, { getItem: () => null }, ownerKey)
  assert.deepEqual(restored.accounts, [])
  assert.equal(restored.epoch, 1)
})

test('rollback to a different iCloud owner preserves only their legacy Plex account', () => {
  const ownerKey = 'owner'
  const alice = accountSession('alice')
  const bob = accountSession('bob')
  const chris = accountSession('chris')
  const previous = { accounts: [alice, bob], legacyID: 'alice', epoch: 1, cloudOwner: 'first' }
  const values = new Map([[ownerKey, 'second'], [legacySessionKey, JSON.stringify(chris)]])
  const storage = { getItem: key => values.get(key) ?? null }
  const current = readSessions(storage, previous)
  assert.deepEqual(current.accounts, [bob, chris])
  assert.deepEqual(restoreCloudOwner(current, storage, ownerKey), {
    accounts: [chris], legacyID: 'chris', epoch: 2, cloudOwner: 'second',
  })
})

function accountSession(id) {
  return { account: { id, name: id }, token: id, clientID: id + '-client' }
}

function workerRules({ names, project, settings }) {
  if (names) return names.titles.map(({ title }) => title ?? 'Unknown')
  const key = ({ kind, sourceCompositeKey, itemID }) => kind + '||' + sourceCompositeKey + '||' + itemID
  if (settings) {
    const stored = [...settings.local.hiddenMutations, ...(settings.remote?.hiddenMutations ?? [])]
    const modifiedAt = Math.max(0, ...stored.map(mutation => mutation.modifiedAt)) + 1
    const edits = (settings.identities ?? []).map(identity => ({ identity, isHidden: settings.isHidden, modifiedAt }))
    const hiddenMutations = [...new Map([...stored, ...edits].map(mutation => [key(mutation.identity), mutation])).values()]
    return { ...settings.local, ...settings.remote, hiddenMutations }
  }
  const copyID = ({ sourceCompositeKey, id }) => sourceCompositeKey + '||' + id
  const partition = (items, kind) => {
    const hidden = new Set(project.settings.hiddenMutations.filter(mutation => mutation.isHidden).map(mutation => key(mutation.identity)))
    const ids = items.map(copyID).sort()
    return [ids.filter(id => !hidden.has(kind + '||' + id)), ids.filter(id => hidden.has(kind + '||' + id))]
  }
  const [tracks, hiddenTracks] = partition(project.tracks, 'track')
  const [albums, hiddenAlbums] = partition(project.albums, 'album')
  const [artists, hiddenArtists] = partition(project.artists, 'artist')
  return {
    tracks: tracks.length ? [tracks] : [],
    favorites: [...project.tracks, ...project.albums].filter(item => item.rating >= 8).map(copyID),
    dislikes: [...project.tracks, ...project.albums].filter(item => item.rating >= 1 && item.rating <= 4).map(copyID),
    albums: albums.length ? [{ id: 'merged:album', copies: albums, art: albums[0], genres: [], tracks: [] }] : [],
    artists: artists.length ? [{ id: 'merged:artist', name: 'Artist', copies: artists, art: artists[0] }] : [],
    playlists: project.playlists.map(copyID), playlistTracks: [], genres: [], trackRating: 10, noRating: -1, dislikeRating: 2,
    hiddenArtists, hiddenAlbums, hiddenTracks, folded: {},
  }
}

async function workerFixture(t, { write, discover, hub, emit = () => {}, trackTitle = () => 'Same Song', playlistTitle } = {}) {
  const originalSelf = globalThis.self
  globalThis.self = {}
  const { LibraryWorker } = await import('./worker.ts')
  if (originalSelf === undefined) delete globalThis.self
  else globalThis.self = originalSelf
  const cache = new Map()
  const rateCalls = []
  t.mock.method(CatalogCache.prototype, 'read', async () => {})
  t.mock.method(CatalogCache.prototype, 'keepSections', async () => {})
  t.mock.method(CatalogCache.prototype, 'write', async (id, row) => {
    if (!row.section) return
    await write?.(id)
    cache.set(id, row.section)
  })
  t.mock.method(CatalogCache.prototype, 'clear', async id => { cache.delete(id) })
  t.mock.method(PlexAccount.prototype, 'servers', async id => {
    if (await discover?.(id) === false) return []
    return [{
      id: 'server', name: 'Shared Plex', origin: 'https://example.invalid',
      async container(path, query) {
        if (path === '/hubs/sections/1' && hub) return hub(id)
        if (path === '/library/sections') return { size: 1, Directory: [{ key: '1', title: 'Music', type: 'artist' }] }
        if (path === '/playlists' && playlistTitle) {
          const item = { ratingKey: 'playlist', key: '/playlists/playlist', title: playlistTitle() }
          return { size: 1, Metadata: [item] }
        }
        if (query?.type === '8' || query?.type === '9') {
          const item = { ratingKey: query.type, key: '/library/metadata/' + query.type, title: query.type === '8' ? 'Artist' : 'Album' }
          return { size: 1, totalSize: 1, offset: 0, Metadata: [item] }
        }
        if (query?.type === '10') {
          const track = { ratingKey: '1', key: '/library/metadata/1', title: trackTitle(id), userRating: id === 'bob' ? 10 : -1 }
          return { size: 1, totalSize: 1, offset: 0, Metadata: [track] }
        }
        return { size: 0, totalSize: 0, offset: 0 }
      },
      async request(path, params) { rateCalls.push([id, path, params.rating]) },
    }]
  })
  function worker() {
    const library = new LibraryWorker(emit)
    library.rules = workerRules
    library.preferenceProjection = new PreferenceProjection(workerRules)
    return library
  }
  return { worker, cache, rateCalls }
}

test('unchanged refreshes reuse the catalog, and changed sections and playlists each publish once', async t => {
  let changed = false
  const { worker } = await workerFixture(t, {
    trackTitle: () => changed ? 'Updated Song' : 'Same Song',
    playlistTitle: () => changed ? 'Updated Playlist' : 'Same Playlist',
  })
  const library = worker()
  await library.followSessions(1, [accountSession('alice')], [])
  await library.refresh()
  const initialRevision = library.state.revision

  await library.refresh()
  assert.equal(library.state.revision, initialRevision)
  assert.equal(library.state.sources[0].status, 'ready')

  changed = true
  await library.refresh()
  assert.equal(library.state.revision, initialRevision + 2)
  assert.equal((await library.tracks({ sort: 'title' }))[0].title, 'Updated Song')
  assert.equal((await library.listPlaylists())[0].title, 'Updated Playlist')
})

test('Plex history deduplicates sections within an account and leaves out shared servers', async t => {
  const { worker } = await workerFixture(t)
  const library = worker()
  await library.followSessions(1, [accountSession('alice'), accountSession('bob')], [])
  await library.refresh()
  const alice = library.servers.get('plex:alice:server')
  const bob = library.servers.get('plex:bob:server')
  const history = {
    size: 1, totalSize: 1, Metadata: [{
      type: 'track', historyKey: '/history/1', viewedAt: Math.floor(Date.now() / 1000), accountID: 1,
    }],
  }
  alice.resource = { owned: true }
  bob.resource = { owned: true }
  alice.container = bob.container = async () => history
  const first = library.sources.get('plex:alice:server:1')
  const key = 'plex:alice:server:2'
  library.sources.set(key, { ...first, key })
  const load = async () => (await library.plexStats([{ range: 'allTime', offset: 0 }]))[0]
  assert.equal((await load()).plays, 2)
  bob.resource.owned = false
  bob.container = () => assert.fail('Unbound shared history should not be requested')
  const result = await load()
  assert.equal(result.plays, 1)
  assert.equal(result.incomplete, false)
  assert.deepEqual(result.shared, ['Shared Plex'])
  const [shared] = await library.plexStats([{ range: 'allTime', offset: 0 }], 'plex:bob:server:1')
  assert.equal(shared.available, false)
  assert.deepEqual(shared.shared, ['Shared Plex'])
})

test('the following tab clears a removed account after its in-flight cache write finishes', async t => {
  const writing = Promise.withResolvers()
  const release = Promise.withResolvers()
  let delayed = false
  const { worker, cache } = await workerFixture(t, {
    trackTitle: id => id === 'alice' && delayed ? 'Updated Song' : 'Same Song',
    async write(id) {
      if (id !== 'alice' || !delayed) return
      writing.resolve()
      await release.promise
    },
  })
  const a = accountSession('alice')
  const b = accountSession('bob')
  const firstTab = worker()
  const secondTab = worker()
  await firstTab.followSessions(1, [a, b], [])
  await secondTab.followSessions(1, [a, b], [])
  await Promise.all([firstTab.refresh(), secondTab.refresh()])
  delayed = true
  const refreshing = secondTab.refresh()
  await writing.promise
  await firstTab.followSessions(2, [b], ['alice'])
  assert.equal(cache.has('alice'), false)
  const following = secondTab.followSessions(2, [b], [])
  release.resolve()
  await Promise.all([refreshing, following])
  assert.deepEqual([...cache.keys()], ['bob'])
})

test('merged favorites rate the exact copy and stay pending through unrelated account changes', async t => {
  let discovering = Promise.withResolvers()
  let release = Promise.withResolvers()
  let delayed = false
  const { worker, rateCalls } = await workerFixture(t, {
    async discover(id) {
      if (id !== 'alice' || !delayed) return
      discovering.resolve()
      await release.promise
    },
  })
  const library = worker()
  const a = accountSession('alice')
  const b = accountSession('bob')
  const c = accountSession('chris')
  const alice = 'plex:alice:server:1||1'
  const bob = 'plex:bob:server:1||1'
  await library.followSessions(1, [a, b], [])
  await library.refresh()
  assert.deepEqual((await library.tracks({ sort: 'title' })).map(track => [track.id, track.favorite]), [[alice, false]])
  assert.deepEqual((await library.tracks({ sort: 'title', favoritesOnly: true })).map(track => track.id), [bob])

  delayed = true
  const refreshing = library.refresh()
  await discovering.promise
  const favoriting = library.setFavorite(alice, true)
  await Promise.resolve()
  await library.followSessions(2, [a, b, c], [])
  assert.deepEqual(rateCalls, [])
  release.resolve()
  await Promise.all([favoriting, refreshing])
  assert.deepEqual(rateCalls, [['alice', '/:/rate', '10']])
  assert.deepEqual((await library.tracks({ sort: 'title' })).map(track => track.favorite), [true])
  discovering = Promise.withResolvers()
  release = Promise.withResolvers()
  const refreshingAgain = library.refresh()
  await discovering.promise
  const disconnectedRating = library.setFavorite(alice, false)
  await Promise.resolve()
  await library.followSessions(3, [b, c], [])
  release.resolve()
  await assert.rejects(disconnectedRating, /Plex account changed/)
  await refreshingAgain
  assert.deepEqual(rateCalls, [['alice', '/:/rate', '10']])
})


test('disconnecting the last source with music leaves settled empty and denied accounts ready', async t => {
  const { worker } = await workerFixture(t, {
    discover: id => {
      if (id === 'denied') throw new PlexError(401)
      if (id === 'empty') return false
    },
  })
  const library = worker()
  const alice = accountSession('alice')
  const empty = accountSession('empty')
  const denied = accountSession('denied')
  await library.followSessions(1, [alice, empty, denied], [])
  await library.refresh()
  assert.equal((await library.tracks({ sort: 'title' })).length, 1)
  await library.followSessions(2, [empty, denied], [])
  assert.equal(library.state.phase, 'ready')
  assert.deepEqual(await library.tracks({ sort: 'title' }), [])
})

test('Undo and the Hidden page restore all copies of songs, albums and artists in the hide batch', async t => {
  const { worker } = await workerFixture(t)
  const accounts = ['alice', 'bob'].map(accountSession)
  const library = worker()
  await library.followSessions(1, accounts, [])
  await library.refresh()
  const ids = { track: 'plex:alice:server:1||1', album: 'merged:album', artist: 'merged:artist' }
  for (const [kind, id] of Object.entries(ids)) {
    const hiddenRows = async instance => (await instance.hidden())[kind === 'track' ? 'tracks' : kind + 's']
    await library.setHidden(kind, id, true)
    assert.equal((await hiddenRows(library)).length, 2)
    await library.setHidden(kind, id, false)
    assert.equal((await hiddenRows(library)).length, 0)

    await library.setHidden(kind, id, true)
    const restored = worker()
    restored.preferenceProjection = new PreferenceProjection(workerRules, library.preferenceProjection.value)
    await restored.followSessions(1, accounts, [])
    await restored.refresh()
    const rows = await hiddenRows(restored)
    assert.equal(rows.length, 2)
    await restored.setHidden(kind, rows[1].id, false)
    assert.equal((await hiddenRows(restored)).length, 0)
    await library.setHidden(kind, id, false)
  }
})

test('playlist writes run in order and preserve stable item IDs across a Plex conflict', async () => {
  const { PlaylistTasks, editPlexPlaylist, playlistOwner } = await import('./playlistEdits.ts')
  const playlist = { key: '/playlists/7/items', ratingKey: '7', title: 'Queue', smart: false, leafCount: 2 }
  const entry = (ratingKey, playlistItemID) => ({ key: '/library/metadata/' + ratingKey, ratingKey, playlistItemID })
  let entries = [entry('110', 10), entry('120', 20)]
  const writes = []
  const snapshots = []
  const server = {
    id: 'server',
    async container(path) {
      const items = path === '/playlists' ? [playlist] : entries
      return { size: items.length, Metadata: items }
    },
    async request(path, query, options) {
      writes.push([path, query, options])
      if (path.endsWith('/move')) {
        entries = [entry('130', 30), entry('120', 20)]
        throw new PlexError(409)
      }
      entries = entries.filter(item => item.playlistItemID !== 20)
      playlist.leafCount = entries.length
      return new Response()
    },
  }
  const publish = async (_id, data) => { snapshots.push(data.entries.map(item => item.playlistItemID)) }
  const tasks = new PlaylistTasks()
  const owner = playlistOwner('plex:bob:server||7')
  assert.deepEqual(owner, { key: 'plex:bob:server', ratingKey: '7' })
  assert.equal(playlistOwner('plex:bob:server:1||7'), undefined)
  const move = tasks.run(owner.key, () => editPlexPlaylist(server, owner.ratingKey,
    { kind: 'move', itemID: '10', afterID: '20' }, [], publish))
  const remove = tasks.run(owner.key, () => editPlexPlaylist(server, owner.ratingKey,
    { kind: 'remove', itemID: '20' }, [], publish))
  await assert.rejects(move, /playlist changed/)
  await remove
  assert.deepEqual(writes, [
    ['/playlists/7/items/10/move', { after: '20' }, { method: 'PUT', retry: false }],
    ['/playlists/7/items/20', {}, { method: 'DELETE', retry: false }],
  ])
  assert.deepEqual(snapshots, [[30, 20], [30]])
  await assert.rejects(editPlexPlaylist(server, owner.ratingKey, { kind: 'remove', itemID: '10' }, [], publish), /playlist changed/)
  for (const state of [{ smart: true }, { smart: false, owned: false }]) {
    Object.assign(playlist, state)
    await assert.rejects(editPlexPlaylist(server, owner.ratingKey, { kind: 'delete' }, [], publish), /read-only/)
  }
  assert.equal(writes.length, 2)
})

test('an unconfirmed Plex create never adopts another playlist, and a confirmed one survives a failed readback', async () => {
  const { createPlexPlaylist } = await import('./playlistEdits.ts')
  let reply = () => { throw new PlexError(0) }
  let online = true
  const published = []
  const server = {
    id: 'server',
    async container(_path, _query, options) {
      if (options?.method === 'POST') return reply()
      if (!online) throw new PlexError(0)
      return { size: 1, Metadata: [{ ratingKey: '901', key: '/playlists/901', title: 'Mix' }] }
    },
  }
  const create = () => createPlexPlaylist(server, 'Mix', ['1'], async id => { published.push(id) })
  await assert.rejects(create(), /didn’t confirm/)
  reply = () => ({ size: 1, Metadata: [{ ratingKey: '902', key: '/playlists/902', title: 'Mix' }] })
  online = false
  assert.deepEqual(await create(), { id: '902', listed: false })
  assert.deepEqual(published, [])
})

test('an empty playlist is made with one song that is removed only when it is the sole entry', async () => {
  const { createPlexPlaylist } = await import('./playlistEdits.ts')
  const header = { ratingKey: '901', key: '/playlists/901', title: 'Mix', type: 'playlist', playlistType: 'audio' }
  let entries = []
  const deleted = []
  const server = {
    id: 'server',
    async container(path, query, options) {
      if (options?.method === 'POST') {
        assert.match(query.uri, /\/metadata\/7$/)
        return { size: 1, Metadata: [{ ...header, leafCount: 1 }] }
      }
      return path.endsWith('/items') ? { size: entries.length, totalSize: entries.length, Metadata: entries }
        : { size: 1, totalSize: 1, Metadata: [{ ...header, leafCount: entries.length }] }
    },
    async request(path) {
      deleted.push(path)
      entries = []
    },
  }
  const published = []
  const create = () => createPlexPlaylist(server, 'Mix', [], async (_id, value) => { published.push(value.entries.length) }, '7')
  entries = [{ ratingKey: '7', key: '/library/metadata/7', title: 'Seed', type: 'track', playlistItemID: 41 }]
  assert.deepEqual(await create(), { id: '901', listed: true })
  assert.deepEqual(deleted, ['/playlists/901/items/41'])
  assert.deepEqual(published, [0])
  entries = [{ ratingKey: '8', key: '/library/metadata/8', title: 'Someone else’s', type: 'track', playlistItemID: 42 }]
  await assert.rejects(create(), /left one song in it/)
  assert.equal(deleted.length, 1)
})

test('a rating waits for a playlist edit on the same server', async t => {
  const { worker, rateCalls } = await workerFixture(t)
  const library = worker()
  await library.followSessions(1, [accountSession('alice')], [])
  await library.refresh()
  const editing = Promise.withResolvers()
  const edit = library.playlistTasks.run('plex:alice:server', () => editing.promise)
  const rating = library.setRating((await library.tracks({ sort: 'title' }))[0].id, 'favorite')
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(rateCalls.length, 0)
  editing.resolve()
  await Promise.all([edit, rating])
  assert.equal(rateCalls.length, 1)
})

test('playlist and rating writes leave invalidated live reads queued', async t => {
  const { worker } = await workerFixture(t, { playlistTitle: () => 'Old playlist' })
  const library = worker()
  await library.followSessions(1, [accountSession('alice')], [])
  await library.refresh()
  const key = 'plex:alice:server'
  const server = library.servers.get(key)
  const signal = new AbortController().signal
  const changes = {
    sections: new Map([['1', new Map([['tracks:1', { id: '1', kind: 'tracks', deleted: false }]])]]),
    playlists: new Set(['playlist']),
  }
  const started = Promise.withResolvers()
  const finish = Promise.withResolvers()
  const playlistStarted = Promise.withResolvers()
  const playlistFinish = Promise.withResolvers()
  const container = server.container.bind(server)
  let trackReads = 0
  let headerReads = 0
  server.container = async (path, query) => {
    if (path === '/library/metadata/1') {
      if (++trackReads === 1) { started.resolve(); await finish.promise }
      return { size: 1, Metadata: [{ key: path, ratingKey: '1', title: 'Updated track', type: 'track', userRating: 10 }] }
    }
    if (path === '/playlists') {
      if (++headerReads === 1) { playlistStarted.resolve(); await playlistFinish.promise }
      return { size: 1, totalSize: 1, Metadata: [{ key: '/playlists/playlist', ratingKey: 'playlist', title: 'Updated playlist' }] }
    }
    return container(path, query)
  }
  const reading = library.applyLive(key, changes, signal)
  await started.promise
  const [track] = await library.tracks({ sort: 'title' })
  await library.setFavorite(track.id, true)
  finish.resolve()
  await playlistStarted.promise
  await library.playlistTasks.run(key, async () => {})
  playlistFinish.resolve()
  await reading
  assert.equal(changes.sections.size, 1)
  assert.equal(changes.playlists.size, 1)
  await library.applyLive(key, changes, signal)
  assert.equal(changes.sections.size, 0)
  assert.equal(changes.playlists.size, 0)
  assert.equal((await library.tracks({ sort: 'title' }))[0].title, 'Updated track')
  assert.equal((await library.listPlaylists())[0].title, 'Updated playlist')
})

test('Home publishes available shelves and retains only the failed account’s last good contribution', async t => {
  const bob = Promise.withResolvers()
  const showingAlice = Promise.withResolvers()
  let renewed = false
  const response = (title, id) => ({ size: 1, Hub: [{
    hubIdentifier: 'music.related', title, size: 1,
    Metadata: [{ key: '/library/metadata/1', ratingKey: '1', type: 'track', title: id }],
  }] })
  const { worker } = await workerFixture(t, {
    async hub(id) {
      if (id === 'alice') return response(renewed ? 'Alice Updated' : 'Alice', id)
      if (renewed) return { size: 1, Hub: [] }
      return bob.promise
    },
    emit(event) {
      if (!event.state?.homeRevision) return
      void library.home().then(shelves => {
        if (shelves.some(shelf => shelf.title === 'Alice')) showingAlice.resolve(shelves)
      })
    },
  })
  const library = worker()
  await library.followSessions(1, [accountSession('alice'), accountSession('bob')], [])
  const refresh = library.refresh()
  assert.deepEqual((await showingAlice.promise).map(shelf => shelf.title), ['Alice'])
  bob.resolve(response('Bob', 'bob'))
  await refresh
  assert.deepEqual((await library.home()).map(shelf => shelf.title), ['Alice', 'Bob'])
  renewed = true
  await library.refresh()
  assert.deepEqual((await library.home()).map(shelf => shelf.title), ['Alice Updated', 'Bob'])
})

test('disliking and clearing an exact copy leave the other account’s rating intact', async t => {
  const { worker, rateCalls } = await workerFixture(t)
  const library = worker()
  const alice = 'plex:alice:server:1'
  const bob = 'plex:bob:server:1'
  await library.followSessions(1, [accountSession('alice'), accountSession('bob')], [])
  await library.refresh()
  await library.setRating(alice + '||1', 'disliked')
  assert.deepEqual((await library.tracks({ sort: 'rating', rated: 'disliked' })).map(row => row.id), [alice + '||1'])
  assert.deepEqual((await library.tracks({ sort: 'rating', rated: 'favorite' })).map(row => row.id), [bob + '||1'])
  await library.setRating(bob + '||9', 'disliked')
  assert.equal((await library.albums({ sort: 'title', rated: 'disliked' }))[0].ratingID, bob + '||9')
  await library.setRating(alice + '||1', 'unrated')
  assert.deepEqual(await library.tracks({ sort: 'title', rated: 'disliked' }), [])
  assert.deepEqual(rateCalls, [['alice', '/:/rate', '2'], ['bob', '/:/rate', '2'], ['alice', '/:/rate', '-1']])
})
