import assert from 'node:assert/strict'
import { registerHooks } from 'node:module'
import test from 'node:test'

registerHooks({
  resolve(specifier, context, nextResolve) {
    return nextResolve(['./plex', './source', './streamingQuality'].includes(specifier) ? specifier + '.ts' : specifier, context)
  },
})
const { homeShelves, readHubs } = await import('./hubs.ts')

const album = (id, addedAt) => ({ ratingKey: id, key: `/library/metadata/${id}`, title: id, type: 'album', addedAt })
const hub = (hubIdentifier, title, Metadata) => ({ hubIdentifier, title, Metadata, size: Metadata.length })

test('Home merges activity but scopes recommendations to the Plex account and server', () => {
  const a = { key: 'plex:a:server:1', server: 'Home', enabled: true }
  const b = { key: 'plex:b:server:1', server: 'Home', enabled: true }
  const c = { key: 'plex:b:other:1', server: 'Other', enabled: false }
  const feed = (section, rows) => readHubs({ size: 2, Hub: [
    hub(`music.recent.added.${section}`, 'New', rows),
    hub('music.related', 'Recommended', rows),
  ] })
  const saved = new Map([
    [a.key, feed(1, [album('duplicate', 2), album('hidden', 9), album('first', 1)])],
    [b.key, feed(1, [album('duplicate', 4), album('newest', 5)])],
    [c.key, feed(1, [album('disabled', 10)])],
  ])
  const shelves = homeShelves([a, b, c], saved, (kind, id) =>
    id.endsWith('||hidden') ? undefined : { kind, row: { id } })
  assert.deepEqual(shelves.map(({ title, items }) => [title, items.map(({ row }) => row.id)]), [
    ['Recently Added', [b.key + '||newest', b.key + '||duplicate', a.key + '||first']],
    ['Recommended', [a.key + '||duplicate', a.key + '||first']],
    ['Recommended', [b.key + '||duplicate', b.key + '||newest']],
  ])
})

test('missing, partial and malformed hub responses cannot replace the last good snapshot', () => {
  const valid = hub('music.recent.added', 'Recently Added', [album('1', 1)])
  assert.throws(() => readHubs({ size: 0 }), /incomplete/)
  assert.throws(() => readHubs({ size: 1, totalSize: 2, Hub: [valid] }), /incomplete/)
  assert.throws(() => readHubs({ size: 1, Hub: [{ ...valid, size: 2 }] }), /incomplete/)
  assert.throws(() => readHubs({ size: 1, Hub: [{ ...valid, more: true }] }), /incomplete/)
  assert.throws(() => readHubs({ size: 1, Hub: [{ ...valid, Metadata: [null] }] }), /incomplete/)
  assert.deepEqual(readHubs({ size: 0, Hub: [] }), [])
})
