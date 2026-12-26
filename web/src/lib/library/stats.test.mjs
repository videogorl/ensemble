import assert from 'node:assert/strict'
import { registerHooks } from 'node:module'
import test from 'node:test'

registerHooks({
  resolve(specifier, context, nextResolve) {
    return nextResolve(/^\.\/\w+$/.test(specifier) ? specifier + '.ts' : specifier, context)
  },
})

const { StatsTotals, plexStatsWithCutoff, statsInterval } = await import('./stats.ts')
const { readPlexHistory } = await import('./plexHistory.ts')

test('period totals keep Plex plays separate from measured time and retain partial listens', () => {
  const now = new Date(2026, 11, 25, 12)
  const period = { range: 'week', offset: 0 }
  const [start, end] = statsInterval(period, now)
  const plex = new StatsTotals(period, false, 'en', now)
  const recorded = new StatsTotals(period, true, 'en', now)
  const first = { at: start, title: 'Héroes', artist: 'Bowie', album: 'Heroes', source: 'plex:a:server:1', plays: 1 }
  plex.add(first)
  plex.add({ ...first, at: start + 1, title: 'Heroes', source: 'plex:b:server:4' })
  plex.add({ ...first, at: end })
  recorded.add({ ...first, plays: 0, seconds: 150 })
  recorded.add({ ...first, title: 'Warszawa', seconds: 62 })
  const plays = plex.snapshot(true)
  assert.equal(plays.plays, 2)
  assert.equal(plays.seconds, undefined)
  assert.equal(plays.songCount, 1)
  assert.equal(plays.buckets.length, 7)
  const time = recorded.snapshot(true)
  assert.equal(time.seconds, 212)
  assert.equal(time.rankings.songs[0].title, 'Warszawa')
  assert.equal(time.byTime.songs[0].title, 'Héroes')
})

test('Plex history validates paging and keeps the owner and shared account histories separate', async () => {
  const item = (accountID, historyKey) => ({ type: 'track', accountID, historyKey, viewedAt: 120, ratingKey: 'track' })
  const page = (rows, offset = 0) => ({ size: rows.length, totalSize: 2, offset, Metadata: rows })
  const replies = [page([item(1, 'a')]), page([item(7, 'b')], 1)]
  const taken = []
  const server = {
    resource: { owned: true },
    container: async (_path, query) => {
      assert.equal(query.accountID, '1')
      return replies.shift()
    },
  }
  assert.equal(await readPlexHistory(server, 'plex:owner:host:1', '1', 100, 200, row => taken.push(row)), 1)
  assert.deepEqual(taken.map(row => row.source), ['plex:owner:host:1'])
  server.resource.owned = false
  server.container = () => assert.fail('Unbound shared history should not be requested')
  await assert.rejects(readPlexHistory(server, 'plex:shared:host:1', '1', 100, 200, () => {}), /identify/)
  server.container = async () => page([item(5, 'a'), item(7, 'b')])
  await assert.rejects(readPlexHistory(server, 'plex:shared:host:1', '1', 100, 200, () => {}, 5), /another account/)
  server.container = async () => page([item(7, 'a'), item(7, 'a')])
  await assert.rejects(readPlexHistory(server, 'plex:shared:host:1', '1', 100, 200, () => {}, 7), /inconsistent/)
})

test('a clear marker that advances during a Plex stats read invalidates the result', async () => {
  let cutoff = 100
  const cloud = { state: { phase: 'opening' }, listeningClearedAt: async () => cutoff }
  const library = {
    async plexStats(_periods, _source, clearedAt) {
      assert.equal(clearedAt, 100)
      cutoff = 150
      return [{ plays: 1 }]
    },
  }
  await assert.rejects(plexStatsWithCutoff(cloud, library, [{ range: 'allTime', offset: 0 }]), /history changed/)
})

test('hiding a song keeps its artist and album ranked', () => {
  const now = new Date(2026, 11, 25, 12)
  const totals = new StatsTotals({ range: 'week', offset: 0 }, false, 'en', now)
  for (const track of ['hidden', 'visible']) {
    totals.add({ at: now.getTime() / 1000 - 60, source: 'plex:a:server:1', track, title: track, artist: 'Bowie', album: 'Heroes', plays: 1 })
  }
  const { rankings } = totals.snapshot(true, false, { hidden: (kind, copy) => kind === 'songs' && copy.track === 'hidden' })
  assert.deepEqual(rankings.songs.map(row => row.title), ['visible'])
  assert.deepEqual([rankings.artists[0].plays, rankings.albums[0].plays], [2, 2])
})

test('All Time includes empty years between the first play and the five-year minimum', () => {
  const totals = new StatsTotals({ range: 'allTime', offset: 0 }, false, 'en', new Date(2026, 11, 25, 12))
  assert.equal(totals.snapshot(true).buckets.length, 5)
  totals.add({ at: new Date(2017, 0, 2).getTime() / 1000, source: 'plex:owner:host:1', plays: 1 })
  assert.deepEqual(totals.snapshot(true).buckets.map(({ at, value }) => [new Date(at * 1000).getFullYear(), value]),
    [[2017, 1], ...Array.from({ length: 9 }, (_, index) => [2018 + index, 0])])
})

test('a comparison needs complete history that reaches back over the same stretch of the previous period', async () => {
  const at = (day, hour) => new Date(2026, 11, day, hour).getTime() / 1000
  const snapshot = (days, comparable) => {
    const totals = new StatsTotals({ range: 'week', offset: 0 }, false, 'en', new Date(2026, 11, 25, 12))
    for (const [day, hour, plays] of days) {
      totals.add({ at: at(day, hour), source: 'plex:owner:host:1', title: 'Heroes', artist: 'Bowie', plays })
    }
    return totals.snapshot(true, false, { comparable })
  }
  const listens = [[12, 1, 10], [18, 13, 50], [20, 1, 20]]
  assert.deepEqual(snapshot(listens).comparison, { change: 1, isPartial: true })
  assert.equal(snapshot([[13, 1, 10], [20, 1, 20]]).comparison, undefined)
  const withheld = snapshot(listens, false)
  assert.equal(withheld.comparison, undefined)
  assert.equal(withheld.movement, undefined)

  globalThis.self = {}
  const { LibraryWorker } = await import('./worker.ts')
  const library = new LibraryWorker(() => {})
  Object.defineProperty(library, 'ready', { value: Promise.resolve() })
  const today = Math.floor(Date.now() / 1000) - 60
  const history = Array.from({ length: 30 }, (_, day) => Array.from({ length: day < 7 ? 2 : 1 }, (_, play) => ({
    type: 'track', accountID: 1, historyKey: `${day}-${play}`, viewedAt: today - day * 86_400 - play, ratingKey: 'track',
  }))).flat().reverse()
  const addServer = (name, owned, container) => {
    const key = `plex:a:${name}:1`
    library.sources.set(key, { key, server: name, library: 'Music', enabled: true, status: 'ready' })
    library.servers.set(`plex:a:${name}`, { resource: { owned }, container })
  }
  const week = () => library.plexStats([{ range: 'week', offset: 0 }]).then(([result]) => result)
  addServer('mine', true, async (_path, query) => {
    const rows = history.filter(row => row.viewedAt > query['viewedAt>'] && row.viewedAt < query['viewedAt<'])
    const offset = query['X-Plex-Container-Start']
    const page = rows.slice(offset, offset + Number(query['X-Plex-Container-Size']))
    return { size: page.length, totalSize: rows.length, offset: Number(offset), Metadata: page }
  })
  addServer('friends', false, () => assert.fail('Shared history should not be requested'))
  const owned = await week()
  assert.deepEqual([owned.shared, owned.incomplete, owned.comparison?.change], [['friends'], false, 1])
  addServer('broken', true, async () => { throw new Error('refused') })
  const partial = await week()
  assert.deepEqual([partial.missing, partial.incomplete, partial.comparison], [['plex:a:broken:1'], true, undefined])
})
