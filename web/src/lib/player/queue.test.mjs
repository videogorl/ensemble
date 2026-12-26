import './ts-resolve.mjs'
import assert from 'node:assert/strict'
import { describe, it } from 'node:test'

const {
  PREVIOUS_RESTART_SECONDS,
  advanceIndex,
  appendLast,
  clearUpcomingEntries,
  emptyQueueState,
  insertNext,
  jumpToEntry,
  moveEntry,
  peekNextEntry,
  removeEntry,
  replaceQueue,
  restoreQueueState,
  retreatIndex,
  setRepeatMode,
  setShuffleMode,
} = await import('./queue.ts')

const { appendAutoplay, autoplaySeed, pruneAutoplay } = await import('./autoplay.ts')

function makeTrack(id) {
  return {
    id,
    title: `Track ${id}`,
    discNumber: 1,
    trackNumber: Number(id.replace(/\D/g, '')) || 1,
    durationSeconds: 180,
    favorite: false,
    playCount: 0,
  }
}

function sequentialIDs() {
  let count = 0
  return () => `e${++count}`
}

function trackIDs(state) {
  return state.entries.map(entry => entry.track.id)
}

describe('queue rules', () => {
  it('replaces queue, shuffles keeping startAt first, and restores original order', () => {
    const nextID = sequentialIDs()
    const tracks = ['a', 'b', 'c', 'd'].map(makeTrack)
    const initial = replaceQueue(emptyQueueState(), tracks, { startAt: 2 }, nextID)

    assert.deepEqual(trackIDs(initial), ['a', 'b', 'c', 'd'])
    assert.equal(initial.index, 2)
    assert.equal(initial.shuffled, false)

    const shuffled = setShuffleMode(initial, true, () => 0)
    assert.equal(shuffled.shuffled, true)
    assert.equal(shuffled.index, 2)
    assert.equal(shuffled.entries[shuffled.index].track.id, 'c')
    assert.deepEqual([...trackIDs(shuffled)].sort(), ['a', 'b', 'c', 'd'])

    const movedToSecond = { ...shuffled, index: 2 }
    const activeID = movedToSecond.entries[2].track.id
    const unshuffled = setShuffleMode(movedToSecond, false)
    assert.equal(unshuffled.shuffled, false)
    assert.deepEqual(trackIDs(unshuffled), ['a', 'b', 'c', 'd'])
    assert.equal(unshuffled.entries[unshuffled.index].track.id, activeID)
  })

  it('keeps playNext, playLast, remove, and clearUpcoming consistent across un-shuffle', () => {
    const nextID = sequentialIDs()
    const base = replaceQueue(
      emptyQueueState(),
      ['a', 'b', 'c', 'd'].map(makeTrack),
      { startAt: 1, shuffle: true },
      nextID,
      () => 0,
    )
    assert.equal(base.entries[0].track.id, 'b')

    const withNext = insertNext(base, [makeTrack('x')], nextID)
    assert.equal(withNext.entries[1].track.id, 'x')

    const withLast = appendLast(withNext, [makeTrack('z')], nextID)
    assert.equal(withLast.entries.at(-1).track.id, 'z')

    const removedID = withLast.entries.find(entry => entry.track.id === 'a').entryID
    const afterRemove = removeEntry(withLast, removedID)
    assert.equal(afterRemove.removedCurrent, false)
    assert.equal(afterRemove.changed, true)

    const restored = setShuffleMode(afterRemove.state, false)
    assert.deepEqual(trackIDs(restored), ['b', 'x', 'c', 'd', 'z'])
    assert.equal(restored.entries[restored.index].track.id, 'b')

    const cleared = clearUpcomingEntries(afterRemove.state)
    assert.deepEqual(trackIDs(cleared), ['b'])
    const clearedRestored = setShuffleMode(cleared, false)
    assert.deepEqual(trackIDs(clearedRestored), ['b'])
  })

  it('tracks current index accurately across move and remove', () => {
    const nextID = sequentialIDs()
    let state = replaceQueue(emptyQueueState(), ['a', 'b', 'c', 'd'].map(makeTrack), { startAt: 1 }, nextID)

    state = moveEntry(state, state.entries[3].entryID, 0)
    assert.deepEqual(trackIDs(state), ['d', 'a', 'b', 'c'])
    assert.equal(state.index, 2)
    assert.equal(state.entries[state.index].track.id, 'b')

    state = moveEntry(state, state.entries[2].entryID, 0)
    assert.deepEqual(trackIDs(state), ['b', 'd', 'a', 'c'])
    assert.equal(state.index, 0)

    const removedCurrent = removeEntry(state, state.entries[0].entryID)
    assert.equal(removedCurrent.removedCurrent, true)
    assert.deepEqual(trackIDs(removedCurrent.state), ['d', 'a', 'c'])
    assert.equal(removedCurrent.state.index, 0)
  })

  it('handles repeat off, all, one and previous 3-second restart rule', () => {
    const nextID = sequentialIDs()
    const base = replaceQueue(emptyQueueState(), ['a', 'b'].map(makeTrack), { startAt: 1 }, nextID)

    assert.equal(advanceIndex(base, 'ended').action, 'stop')
    assert.equal(peekNextEntry(base), undefined)

    const repeatAll = setRepeatMode(base, 'all')
    const wrapped = advanceIndex(repeatAll, 'ended')
    assert.equal(wrapped.action, 'play')
    assert.equal(wrapped.state.index, 0)
    assert.equal(peekNextEntry(repeatAll)?.track.id, 'a')

    const repeatOne = setRepeatMode(base, 'one')
    assert.equal(advanceIndex(repeatOne, 'ended').action, 'restart')
    assert.equal(peekNextEntry(repeatOne), undefined)
    assert.equal(peekNextEntry(repeatOne, 'manual')?.track.id, 'a')

    assert.equal(retreatIndex(base, PREVIOUS_RESTART_SECONDS + 0.1).action, 'restart')
    assert.equal(advanceIndex(repeatOne, 'manual').state.index, 0)
    const back = retreatIndex(base, PREVIOUS_RESTART_SECONDS - 0.1)
    assert.equal(back.action, 'play')
    assert.equal(back.state.index, 0)

    const atStartRepeatAll = retreatIndex(setRepeatMode({ ...base, index: 0 }, 'all'), 1)
    assert.equal(atStartRepeatAll.action, 'restart')

    const atStartRepeatOff = retreatIndex({ ...base, index: 0 }, 1)
    assert.equal(atStartRepeatOff.action, 'restart')

    const jumped = jumpToEntry(base, base.entries[0].entryID)
    assert.equal(jumped.found, true)
    assert.equal(jumped.state.index, 0)

    const restored = restoreQueueState({
      entries: base.entries,
      index: 99,
      repeat: 'all',
      shuffled: false,
    })
    assert.equal(restored.index, 1)
  })
})

it('fills five continuation slots, keeps explicit additions first, and removes generated songs when turned off', () => {
  const nextID = sequentialIDs()
  const tracks = ['seed', 'album-end', 'manual', 'a', 'b', 'c', 'd', 'e'].map(makeTrack)
  const base = replaceQueue(emptyQueueState(), tracks.slice(0, 2), undefined, nextID)
  const next = insertNext(base, [tracks[2]], nextID)
  const filled = appendAutoplay(next, [tracks[0], ...tracks.slice(3), tracks[3]], nextID)
  assert.deepEqual(trackIDs(filled), ['seed', 'manual', 'album-end', 'a', 'b', 'c', 'd'])
  assert.equal(autoplaySeed(filled).track.id, 'album-end')

  const edited = pruneAutoplay(appendLast(filled, [tracks[4]], nextID), true)
  assert.deepEqual(trackIDs(edited), ['seed', 'manual', 'album-end', 'b', 'a', 'c', 'd'])
  const disabled = pruneAutoplay({ ...edited, index: 4 }, false)
  assert.deepEqual(trackIDs(disabled), ['seed', 'manual', 'album-end', 'b', 'a'])
  assert.equal(disabled.index, 4)
})

it('smart shuffle leaves out disliked songs and favours a sonic neighbour without repeating an album', async () => {
  const { smartOrder } = await import('./smartShuffle.ts')
  const makeEntry = (id, album, rating) => ({ entryID: id, track: { ...makeTrack(id), album, rating } })
  const lead = makeEntry('lead', 'album')
  const sameAlbum = makeEntry('same', 'album')
  const neighbour = makeEntry('near', 'another')
  const other = makeEntry('other', 'third')
  const disliked = makeEntry('disliked', 'fourth', 'disliked')
  const order = smartOrder({ lead: { near: 0, same: 0 } })
  assert.equal(order([sameAlbum, neighbour, other, disliked], () => 0, lead)[0], neighbour)
  assert.deepEqual(order([disliked], () => 0, lead), [disliked])
})

it('restores Smart Shuffle omissions unless upcoming songs were cleared', () => {
  const base = replaceQueue(emptyQueueState(), ['a', 'b', 'c'].map(makeTrack), {}, sequentialIDs())
  const order = entries => entries.filter(entry => entry.track.id !== 'b')
  const shuffled = setShuffleMode(base, true, () => 0, order)
  const restored = restoreQueueState(shuffled)
  assert.deepEqual(trackIDs(setShuffleMode(restored, false)), ['a', 'b', 'c'])
  assert.deepEqual(trackIDs(setShuffleMode(clearUpcomingEntries(restored), false)), ['a'])
  assert.deepEqual(trackIDs(setShuffleMode(clearUpcomingEntries({ ...restored, index: 1 }), false)), ['a', 'c'])
})

it('deduplicates recordings across accounts and caps upcoming Autoplay after rewinding', () => {
  const nextID = sequentialIDs()
  const seed = makeTrack('plex:alice:home:1||1')
  const sameRecording = makeTrack('plex:bob:home:2||1')
  const otherServer = makeTrack('plex:bob:other:1||1')
  const base = replaceQueue(emptyQueueState(), [seed], {}, nextID)
  const first = appendAutoplay(base, [sameRecording, otherServer, ...['2', '3', '4', '5'].map(makeTrack)], nextID)
  assert.deepEqual(trackIDs(first), [seed.id, otherServer.id, '2', '3', '4', '5'])
  const later = appendAutoplay({ ...first, index: 3 }, ['6', '7', '8'].map(makeTrack), nextID)
  const rewound = pruneAutoplay({ ...later, index: 1 }, true)
  assert.deepEqual(trackIDs(rewound), [seed.id, otherServer.id, '2', '3', '4', '5', '6'])
  assert.deepEqual(rewound.originalOrder, rewound.entries)
})
