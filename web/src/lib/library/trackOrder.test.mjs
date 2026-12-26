import assert from 'node:assert/strict'
import test from 'node:test'
import { tracksByAlbum } from './trackOrder.ts'

test('album sort reverses album groups while preserving disc and track order', () => {
  const row = (id, album, albumID, discNumber, trackNumber) => ({ id, album, albumID, discNumber, trackNumber })
  const rows = [row('a-2-1', 'A', 'a', 2, 1), row('b-1-2', 'B', 'b', 1, 2),
    row('a-1-2', 'A', 'a', 1, 2), row('b-1-1', 'B', 'b', 1, 1), row('a-1-1', 'A', 'a', 1, 1),
    row('other-a', 'A', 'a2', 1, 1)]
  const compare = new Intl.Collator('en').compare
  const ids = descending => [...rows].sort((a, b) => tracksByAlbum(a, b, compare, descending)).map(row => row.id)
  assert.deepEqual(ids(false), ['a-1-1', 'a-1-2', 'a-2-1', 'other-a', 'b-1-1', 'b-1-2'])
  assert.deepEqual(ids(true), ['b-1-1', 'b-1-2', 'other-a', 'a-1-1', 'a-1-2', 'a-2-1'])
})
