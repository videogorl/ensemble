import assert from 'node:assert/strict'
import { registerHooks } from 'node:module'
import test from 'node:test'

registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier === './plex' && context.parentURL?.endsWith('/library/cache.ts')) {
      return nextResolve('./plex.ts', context)
    }
    return nextResolve(specifier, context)
  },
})

const { completeMusicSections, replaceSection } = await import('./cache.ts')
const { selectAddress } = await import('./plex.ts')
const { PreferenceProjection } = await import('./preferences.ts')

test('a library switched off in the apps is off on the web', () => {
  const rules = ({ settings }) => ({ ...settings.local, ...settings.remote })
  const projection = new PreferenceProjection(rules, {
    hiddenMutations: [], libraryFlags: [{ key: 'account:server:1', isEnabled: false }],
  })
  assert.equal(projection.isEnabled('plex:account:server:1'), false)
  assert.equal(projection.isEnabled('plex:account:server:2'), true)
})

test('a truncated track page leaves the entire previous section in the cache', async () => {
  const source = { key: 'plex:account:server:1', serverID: 'server', server: 'Music', library: 'Library' }
  const old = { ...source, artists: [], albums: [], tracks: [{ key: '/library/metadata/3', ratingKey: '3' }], genres: [] }
  const cache = new Map([[source.key, old]])
  let incomplete = true
  const server = {
    async container(path, query) {
      if (query.type !== '10') return { offset: 0, size: 0, totalSize: 0 }
      const offset = Number(query['X-Plex-Container-Start'])
      if (offset === 0) return {
        offset, size: 1, totalSize: 2, Metadata: [{ key: '/library/metadata/4', ratingKey: '4' }],
      }
      return incomplete ? { offset, size: 0, totalSize: 2 } : {
        offset, size: 1, totalSize: 2, Metadata: [{ key: '/library/metadata/5', ratingKey: '5' }],
      }
    },
  }
  const commit = async section => { cache.set(section.key, section) }
  await assert.rejects(replaceSection(server, source, '1', commit), /incomplete/)
  assert.equal(cache.get(source.key), old)
  incomplete = false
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
  assert.deepEqual(await list({ size: 2, Directory: [music, movies] }), [music])
  assert.deepEqual(await list({ size: 0 }), [])
  for (const reply of [
    { size: 1, Metadata: [movies] },
    { size: 2, Directory: [movies] },
    { size: 1, totalSize: 2, Directory: [movies] },
    { size: 2, Directory: [movies, null] },
    { size: 2, Directory: [movies, { key: '1', title: 'Music' }] },
    { size: 2, Directory: [movies, { ...music, key: '2' }] },
  ]) await assert.rejects(list(reply), /incomplete/)
})
