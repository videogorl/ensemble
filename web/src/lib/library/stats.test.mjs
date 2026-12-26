import assert from 'node:assert/strict'
import { registerHooks } from 'node:module'
import test from 'node:test'

registerHooks({
  resolve(specifier, context, nextResolve) {
    return nextResolve(/^\.\/\w+$/.test(specifier) ? specifier + '.ts' : specifier, context)
  },
})

const { StatsTotals, statsInterval } = await import('./stats.ts')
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
  server.container = async () => page([item(5, 'a'), item(7, 'b')])
  await assert.rejects(readPlexHistory(server, 'plex:shared:host:1', '1', 100, 200, () => {}), /another account/)
  server.container = async () => page([item(7, 'a'), item(7, 'a')])
  await assert.rejects(readPlexHistory(server, 'plex:shared:host:1', '1', 100, 200, () => {}), /inconsistent/)
})
