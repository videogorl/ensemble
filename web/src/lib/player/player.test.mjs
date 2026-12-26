import './ts-resolve.mjs'
import assert from 'node:assert/strict'
import { describe, it } from 'node:test'

const { createPlayer } = await import('./index.ts')
const { buildCandidateSources, createAudioEngine } = await import('./engine.ts')

function makeTrack(id, durationSeconds = 100) {
  return {
    id,
    title: `Song ${id}`,
    artist: 'Artist',
    album: 'Album',
    discNumber: 1,
    trackNumber: Number(id.replace(/\D/g, '')) || 1,
    durationSeconds,
    favorite: false,
    playCount: 0,
  }
}

function deferred() {
  let resolve
  let reject
  const promise = new Promise((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

function memoryStorage() {
  const map = new Map()
  return {
    getItem(key) {
      return map.has(key) ? map.get(key) : null
    },
    setItem(key, value) {
      map.set(key, value)
    },
    removeItem(key) {
      map.delete(key)
    },
  }
}

function createFakeEngine(behavior = {}) {
  let currentTime = 0
  let duration = 0
  let volume = 1
  let active = false
  let onEvent
  const calls = []

  return {
    calls,
    get volume() {
      return volume
    },
    get currentTime() {
      return currentTime
    },
    set currentTime(value) {
      currentTime = value
    },
    get duration() {
      return duration
    },
    set duration(value) {
      duration = value
    },
    emit(event) {
      onEvent?.(event)
    },
    setVolume(value) {
      volume = value
    },
    primeForAutoplay() {
      calls.push({ type: 'prime' })
    },
    hasActiveSource() {
      return active
    },
    async resume() {
      calls.push({ type: 'resume' })
      if (behavior.resumeResult) return behavior.resumeResult()
      return 'playing'
    },
    pause() {
      calls.push({ type: 'pause' })
    },
    seek(seconds) {
      calls.push({ type: 'seek', seconds })
      currentTime = seconds
    },
    stop() {
      calls.push({ type: 'stop' })
      active = false
      onEvent = undefined
    },
    async playCandidates(copies, startPositionSeconds, isCancelled, handler, options) {
      calls.push({ type: 'playCandidates', copies, startPositionSeconds })
      if (behavior.playCandidates) {
        const result = await behavior.playCandidates(copies, startPositionSeconds, isCancelled, handler, options)
        if (result.status === 'playing' || result.status === 'autoplayBlocked' || result.status === 'paused') {
          active = true
          onEvent = handler
          currentTime = startPositionSeconds
        }
        return result
      }
      if (isCancelled()) return { status: 'cancelled' }
      active = true
      onEvent = handler
      currentTime = startPositionSeconds
      return { status: 'playing', copy: copies[0] }
    },
  }
}

function makeCopy(id, overrides = {}) {
  const reports = []
  let scrobbles = 0
  return {
    id,
    reports,
    get scrobbles() {
      return scrobbles
    },
    direct: overrides.direct ?? { url: `https://plex.example/${id}.mp3`, contentType: 'audio/mpeg' },
    hls: overrides.hls ?? { url: `https://plex.example/${id}.m3u8`, headers: { 'X-Plex-Token': 'secret' }, nativeURL: `https://plex.example/${id}.m3u8?token=secret` },
    async report(event, seconds) {
      reports.push({ event, seconds })
      if (overrides.failReport) throw new Error('report failed')
    },
    async scrobble() {
      scrobbles += 1
      if (overrides.failScrobble) throw new Error('scrobble failed')
    },
  }
}

async function flushMicrotasks() {
  await Promise.resolve()
  await Promise.resolve()
  await new Promise(resolve => setTimeout(resolve, 10))
}

describe('player coordination', () => {
  it('ignores late playable replies after rapid next, previous, and jump', async () => {
    const tracks = ['t1', 't2', 't3', 't4'].map(id => makeTrack(id))
    const pending = new Map(tracks.map(track => [track.id, deferred()]))
    const startedIDs = []
    const engine = createFakeEngine({
      async playCandidates(copies, _start, isCancelled) {
        if (isCancelled()) return { status: 'cancelled' }
        startedIDs.push(copies[0].id)
        return { status: 'playing', copy: copies[0] }
      },
    })

    const player = createPlayer(
      {
        artworkURL: () => undefined,
        playable: id => pending.get(id).promise,
      },
      { engine, storage: memoryStorage() },
    )

    player.play(tracks)
    player.next()
    player.next()
    const targetEntryID = player.state.queue[3].entryID
    player.jump(targetEntryID)
    player.previous()
    assert.equal(player.state.index, 2)

    pending.get('t1').resolve({ track: tracks[0], copiesBestFirst: [makeCopy('t1')] })
    pending.get('t2').reject(new Error('old track failed'))
    pending.get('t4').resolve({ track: tracks[3], copiesBestFirst: [makeCopy('t4')] })
    await flushMicrotasks()

    assert.deepEqual(startedIDs, [])
    assert.equal(player.state.index, 2)
    assert.equal(player.state.status, 'loading')
    assert.equal(player.state.problem, undefined)

    pending.get('t3').resolve({ track: tracks[2], copiesBestFirst: [makeCopy('t3')] })
    await flushMicrotasks()

    assert.deepEqual(startedIDs, ['t3'])
    assert.equal(player.state.index, 2)
    assert.equal(player.state.status, 'playing')
    player.toggle()
  })

  it('orders direct before HLS per copy and skips unsupported direct types', () => {
    const copy1 = makeCopy('c1', { direct: { url: 'https://a.example/1.flac', contentType: 'audio/flac' } })
    const copy2 = makeCopy('c2', { direct: { url: 'https://b.example/2.mp3', contentType: 'audio/mpeg' } })
    const audio = {
      canPlayType(type) {
        return type === 'audio/mpeg' ? 'probably' : ''
      },
    }

    const candidates = buildCandidateSources([copy1, copy2], audio)
    assert.deepEqual(
      candidates.map(item => `${item.copy.id}:${item.kind}`),
      ['c1:hls', 'c2:direct', 'c2:hls'],
    )
  })

  it('keeps the next source attached when the previous startup is cancelled', async t => {
    const firstPlay = deferred()
    const first = makeCopy('first')
    const next = makeCopy('next')
    const audio = Object.assign(new EventTarget(), {
      src: '',
      canPlayType: () => 'probably',
      play() {
        return this.src === first.direct.url ? firstPlay.promise : Promise.resolve()
      },
      pause() {},
      load() {},
      removeAttribute() { this.src = '' },
    })
    const engine = createAudioEngine({ audio, isSafari: () => false })
    t.after(() => engine.stop())
    let cancelled = false
    const firstStart = engine.playCandidates([first], 0, () => cancelled, () => {})
    assert.equal(audio.src, first.direct.url)

    cancelled = true
    const nextStart = engine.playCandidates([next], 0, () => false, () => {})
    firstPlay.resolve()

    assert.equal((await firstStart).status, 'cancelled')
    assert.equal((await nextStart).status, 'playing')
    assert.equal(audio.src, next.direct.url)
    assert.equal(engine.hasActiveSource(), true)
  })

  it('applies the latest seek when startup finishes', async t => {
    const track = makeTrack('t1')
    const copy = makeCopy('t1')
    const startup = deferred()
    const engine = createFakeEngine({ playCandidates: () => startup.promise })
    const player = createPlayer(
      { artworkURL: () => undefined, playable: async () => ({ track, copiesBestFirst: [copy] }) },
      { engine, storage: memoryStorage() },
    )
    t.after(() => player.toggle())

    player.play([track])
    await flushMicrotasks()
    assert.equal(engine.calls.find(call => call.type === 'playCandidates').startPositionSeconds, 0)
    player.seek(28)
    player.seek(46)
    startup.resolve({ status: 'playing', copy })
    await flushMicrotasks()

    assert.equal(player.state.status, 'playing')
    assert.equal(engine.currentTime, 46)
    assert.equal(player.position.state, 46)
    assert.deepEqual(copy.reports[0], { event: 'playing', seconds: 46 })
  })

  it('skips broken tracks with a plain problem, stops after 3 consecutive failures, and never skips on mid-song network loss', async () => {
    const tracks = ['b1', 'b2', 'b3', 'g4'].map(id => makeTrack(id))
    const problems = []
    const engine = createFakeEngine({
      async playCandidates() {
        return { status: 'failed', offline: false }
      },
    })

    const player = createPlayer(
      {
        artworkURL: () => undefined,
        playable: async id => ({ track: tracks.find(t => t.id === id), copiesBestFirst: [makeCopy(id)] }),
      },
      { engine, storage: memoryStorage() },
    )
    player.subscribe(state => {
      if (state.problem) problems.push(state.problem)
    })

    player.play(tracks)
    await flushMicrotasks()

    assert.equal(player.state.status, 'failed')
    assert.equal(player.state.index, 2)
    assert.ok(player.state.problem?.includes('Stopped after 3 tracks failed'))
    assert.ok(problems.length >= 3)

    const liveTracks = ['ok1', 'ok2'].map(id => makeTrack(id, 120))
    const liveEngine = createFakeEngine()
    const livePlayer = createPlayer(
      {
        artworkURL: () => undefined,
        playable: async id => ({ track: liveTracks.find(t => t.id === id), copiesBestFirst: [makeCopy(id)] }),
      },
      { engine: liveEngine, storage: memoryStorage() },
    )

    livePlayer.play(liveTracks)
    await flushMicrotasks()
    assert.equal(livePlayer.state.status, 'playing')
    assert.equal(livePlayer.state.index, 0)

    liveEngine.currentTime = 42
    liveEngine.emit({ type: 'error', network: true })
    await flushMicrotasks()

    assert.equal(livePlayer.state.status, 'failed')
    assert.equal(livePlayer.state.index, 0)
    assert.equal(livePlayer.position.state, 42)
    assert.ok(livePlayer.state.problem?.toLowerCase().includes('network'))
  })

  it('leaves player paused on blocked autoplay and resumes on toggle', async () => {
    const track = makeTrack('t1')
    const copy = makeCopy('t1')
    const engine = createFakeEngine({
      async playCandidates() {
        return { status: 'autoplayBlocked', copy }
      },
      resumeResult: () => 'playing',
    })

    const player = createPlayer(
      {
        artworkURL: () => undefined,
        playable: async () => ({ track, copiesBestFirst: [copy] }),
      },
      { engine, storage: memoryStorage() },
    )

    player.play([track])
    await flushMicrotasks()

    assert.equal(player.state.status, 'paused')
    assert.equal(player.state.problem, undefined)

    player.toggle()
    await flushMicrotasks()
    assert.equal(player.state.status, 'playing')
    player.toggle()
  })

  it('reports playing, paused, stopped, periodic updates, and scrobbles once at 90% even when reporting fails', async () => {
    let clock = 1_000
    const track = makeTrack('t1', 100)
    const copy = makeCopy('t1', { failReport: true, failScrobble: true })
    const engine = createFakeEngine()
    engine.duration = 100

    const player = createPlayer(
      {
        artworkURL: () => undefined,
        playable: async () => ({ track, copiesBestFirst: [copy] }),
      },
      { engine, storage: memoryStorage(), now: () => clock },
    )

    player.play([track])
    await flushMicrotasks()
    assert.equal(copy.reports.length, 1)
    assert.equal(copy.reports[0].event, 'playing')

    engine.currentTime = 91
    clock += 11_000
    await new Promise(resolve => setTimeout(resolve, 300))
    assert.equal(copy.scrobbles, 1)
    assert.equal(player.state.status, 'playing')

    engine.currentTime = 95
    await new Promise(resolve => setTimeout(resolve, 300))
    assert.equal(copy.scrobbles, 1)

    player.toggle()
    assert.equal(player.state.status, 'paused')
    assert.equal(copy.reports.at(-1).event, 'paused')

    engine.emit({ type: 'ended' })
    await flushMicrotasks()
  })

  it('persists volume, queue, index, and position across reload restored paused', async () => {
    const storage = memoryStorage()
    const tracks = ['t1', 't2', 't3'].map(id => makeTrack(id, 200))
    const engine1 = createFakeEngine()
    engine1.duration = 200

    const first = createPlayer(
      {
        artworkURL: () => undefined,
        playable: async id => ({ track: tracks.find(t => t.id === id), copiesBestFirst: [makeCopy(id)] }),
      },
      { engine: engine1, storage },
    )

    first.setVolume(0.45)
    first.play(tracks, { startAt: 1 })
    await flushMicrotasks()
    first.seek(73)
    first.toggle()

    const engine2 = createFakeEngine()
    const restored = createPlayer(
      {
        artworkURL: () => undefined,
        playable: async id => ({ track: tracks.find(t => t.id === id), copiesBestFirst: [makeCopy(id)] }),
      },
      { engine: engine2, storage },
    )

    assert.equal(restored.state.status, 'paused')
    assert.equal(restored.state.volume, 0.45)
    assert.equal(restored.state.index, 1)
    assert.equal(restored.position.state, 73)
    assert.deepEqual(restored.state.queue.map(e => e.track.id), ['t1', 't2', 't3'])
    assert.equal(engine2.volume, 0.45)

    restored.toggle()
    await flushMicrotasks()
    assert.equal(restored.state.status, 'playing')
    assert.equal(engine2.calls.find(c => c.type === 'playCandidates').startPositionSeconds, 73)
    restored.toggle()
  })

  it('restores position only for the saved current queue entry', { timeout: 2_000 }, async t => {
    const storage = memoryStorage()
    const track = makeTrack('t1')
    const library = {
      artworkURL: () => undefined,
      playable: async () => ({ track, copiesBestFirst: [makeCopy(track.id)] }),
    }
    const engine = createFakeEngine()
    const options = { storage }
    let clock = 0
    const first = createPlayer(library, { ...options, engine, now: () => clock, nextEntryID: () => 'first' })
    const second = createPlayer(library, { ...options, engine: createFakeEngine(), nextEntryID: () => 'second' })
    const restore = () => createPlayer(library, { ...options, engine: createFakeEngine() })

    first.play([track])
    await flushMicrotasks()
    t.after(() => first.toggle())
    second.play([track])
    await flushMicrotasks()
    second.seek(23)
    second.toggle()
    assert.equal(restore().position.state, 23)

    const firstTick = deferred()
    const unsubscribe = first.position.subscribe(seconds => {
      if (seconds === 61) firstTick.resolve()
    })
    t.after(unsubscribe)
    clock = 2_000
    engine.currentTime = 61
    await firstTick.promise

    const restored = restore()
    assert.equal(restored.state.queue[restored.state.index].entryID, 'second')
    assert.equal(restored.position.state, 0)

    storage.setItem('ensemble.player.position', '61')
    assert.equal(restore().position.state, 0)
  })

  it('preloads the next track as soon as playback starts without duplicate playable lookups', async () => {
    const tracks = ['t1', 't2'].map(id => makeTrack(id, 100))
    const requested = []
    const engine = createFakeEngine()
    engine.duration = 100

    const player = createPlayer(
      {
        artworkURL: () => undefined,
        playable: async id => {
          requested.push(id)
          return { track: tracks.find(t => t.id === id), copiesBestFirst: [makeCopy(id)] }
        },
      },
      { engine, storage: memoryStorage() },
    )

    player.play(tracks)
    await flushMicrotasks()
    assert.deepEqual(requested, ['t1', 't2'])

    engine.emit({ type: 'ended' })
    await flushMicrotasks()
    assert.equal(player.state.index, 1)
    assert.equal(player.state.status, 'playing')
    assert.deepEqual(requested, ['t1', 't2'])
    player.toggle()
  })

  it('sends HLS copy headers only to the copy origin and loads hls.js lazily', async () => {
    let hlsLoads = 0
    let capturedConfig
    class FakeHls {
      static Events = { ERROR: 'hlsError', MANIFEST_PARSED: 'hlsManifestParsed' }
      static ErrorTypes = { NETWORK_ERROR: 'networkError', MEDIA_ERROR: 'mediaError' }
      static isSupported() {
        return true
      }
      constructor(config) {
        capturedConfig = config
        this.handlers = new Map()
      }
      on(event, handler) {
        this.handlers.set(event, handler)
      }
      loadSource() {}
      attachMedia() {
        this.handlers.get('hlsManifestParsed')?.()
      }
      destroy() {}
    }

    const fakeAudio = {
      src: '',
      volume: 1,
      currentTime: 0,
      duration: 10,
      paused: true,
      ended: false,
      readyState: 4,
      error: null,
      canPlayType: () => '',
      async play() {},
      pause() {},
      load() {},
      removeAttribute() {},
      addEventListener() {},
    }

    const engine = createAudioEngine({
      audio: fakeAudio,
      isSafari: () => false,
      isOnline: () => true,
      loadHls: async () => {
        hlsLoads += 1
        return FakeHls
      },
    })

    assert.equal(hlsLoads, 0)
    const copy = makeCopy('h1', {
      direct: { url: 'https://server-a.plex.direct:32400/file.flac', contentType: 'audio/flac' },
      hls: {
        url: 'https://server-a.plex.direct:32400/music/start.m3u8',
        headers: { 'X-Plex-Token': 'secret-a' },
      },
    })

    const result = await engine.playCandidates([copy], 0, () => false, () => {})
    assert.equal(result.status, 'playing')
    assert.equal(hlsLoads, 1)

    const sameOriginHeaders = new Map()
    capturedConfig.xhrSetup(
      { readyState: 1, open() {}, setRequestHeader: (k, v) => sameOriginHeaders.set(k, v) },
      'https://server-a.plex.direct:32400/music/seg0.ts',
    )
    assert.equal(sameOriginHeaders.get('X-Plex-Token'), 'secret-a')

    const otherOriginHeaders = new Map()
    capturedConfig.xhrSetup(
      { readyState: 1, open() {}, setRequestHeader: (k, v) => otherOriginHeaders.set(k, v) },
      'https://other-host.example/music/seg0.ts',
    )
    assert.equal(otherOriginHeaders.size, 0)
    engine.stop()
  })
})

it('copies the legacy queue, keeps playback when accounts are added, and removes only disconnected tracks', async () => {
  const storage = memoryStorage()
  const first = makeTrack('plex:first:server:1||1')
  const second = makeTrack('plex:second:server:1||2')
  const library = {
    artworkURL: () => undefined,
    playable: async id => ({ track: id === first.id ? first : second, copiesBestFirst: [makeCopy(id)] }),
  }
  const accounts = new Set(['first'])
  const accountListeners = new Set()
  const cloudListeners = new Set()
  const plexSession = {
    current: true,
    accounts,
    legacyAccount: 'first',
    subscribe(listener) { accountListeners.add(listener) },
  }
  const cloud = { state: { phase: 'signedIn' }, subscribe(listener) { cloudListeners.add(listener) } }
  const options = { engine: createFakeEngine(), storage, plexSession, cloud }
  const legacyQueue = JSON.stringify({ queue: [{ track: first, entryID: 'old' }], index: 0, repeat: 'all' })
  const legacyPosition = JSON.stringify({ entryID: 'old', position: 8 })
  storage.setItem('ensemble.player.session.first', legacyQueue)
  storage.setItem('ensemble.player.position.first', legacyPosition)
  const player = createPlayer(library, options)
  assert.equal(player.position.state, 8)
  assert.equal(storage.getItem('ensemble.player.session.first'), legacyQueue)
  assert.equal(storage.getItem('ensemble.player.position.first'), legacyPosition)
  const ids = () => player.state.queue.map(entry => entry.track.id)
  assert.deepEqual(ids(), [first.id])

  player.toggle()
  await flushMicrotasks()
  accounts.add('second')
  for (const listener of accountListeners) listener()
  assert.equal(player.state.status, 'playing')
  assert.equal(player.position.state, 8)
  const shared = makeTrack(JSON.stringify(['shared:private-playlist', 'item']))
  player.playLast([second, shared])

  cloud.state = { phase: 'paused' }
  for (const listener of cloudListeners) listener(cloud.state)
  assert.deepEqual(ids(), [first.id, second.id, shared.id])
  cloud.state = { phase: 'signedOut' }
  for (const listener of cloudListeners) listener(cloud.state)
  assert.deepEqual(ids(), [first.id, second.id])
  assert.equal(player.state.status, 'playing')

  accounts.delete('first')
  for (const listener of accountListeners) listener()
  assert.deepEqual(ids(), [second.id])
  assert.equal(player.state.status, 'idle')
  assert.equal(createPlayer(library, options).state.queue[0].track.id, second.id)

  accounts.delete('second')
  for (const listener of accountListeners) listener()
  accounts.add('first')
  assert.equal(createPlayer(library, options).state.queue.length, 0)
})


it('persists queue protection and resets it on clear, play, and shuffle play', async () => {
  const storage = memoryStorage()
  const tracks = ['one', 'two', 'three'].map(id => makeTrack(id))
  const library = {
    artworkURL: () => undefined,
    playable: async id => ({ track: tracks.find(track => track.id === id), copiesBestFirst: [makeCopy(id)] }),
  }
  const create = () => createPlayer(library, { engine: createFakeEngine(), storage })
  const player = create()
  player.play(tracks)
  await flushMicrotasks()
  player.toggle()
  assert.equal(player.state.hasUserQueueEdits, false)
  player.playNext([tracks[1]])
  assert.equal(player.state.hasUserQueueEdits, true)
  assert.equal(create().state.hasUserQueueEdits, true)
  player.clearUpcoming()
  assert.equal(player.state.hasUserQueueEdits, false)

  player.playLast(tracks.slice(1))
  assert.equal(player.state.hasUserQueueEdits, true)
  player.play(tracks, { shuffle: true })
  await flushMicrotasks()
  player.toggle()
  assert.equal(player.state.hasUserQueueEdits, false)

  const movable = player.state.queue.at(-1)
  player.move(movable.entryID, 0)
  assert.equal(player.state.hasUserQueueEdits, true)
  player.play(tracks, { shuffle: false })
  await flushMicrotasks()
  player.toggle()
  assert.equal(player.state.hasUserQueueEdits, false)
  player.remove(player.state.queue.at(-1).entryID)
  assert.equal(player.state.hasUserQueueEdits, true)
  assert.equal(create().state.hasUserQueueEdits, true)
})


it('discards an old station reply and puts fresh recommendations after songs added while loading', async () => {
  const tracks = ['old', 'seed', 'manual', 'next', 'extra'].map(id => makeTrack(id))
  const [old, seed, manual, next, extra] = tracks
  const first = deferred()
  const second = deferred()
  const third = deferred()
  const stations = new Map([[old.id, first], [seed.id, second], [next.id, third]])
  const engine = createFakeEngine()
  const player = createPlayer({
    artworkURL: () => undefined,
    playable: async id => ({ track: tracks.find(track => track.id === id), copiesBestFirst: [makeCopy(id)] }),
    trackRadio: id => stations.get(id)?.promise ?? Promise.resolve([]),
  }, { engine, storage: memoryStorage() })

  try {
    player.play([old], { autoplay: true })
    await flushMicrotasks()
    player.play([seed])
    await flushMicrotasks()
    player.playNext([manual])
    player.playLast([next])
    first.resolve([next])
    second.resolve([old])
    third.resolve([next, extra])
    await flushMicrotasks()

    assert.deepEqual(player.state.queue.map(entry => [entry.track.id, entry.source]), [
      [seed.id, undefined], [manual.id, 'upNext'], [next.id, undefined], [extra.id, 'autoplay'],
    ])
    engine.emit({ type: 'ended' })
    await flushMicrotasks()
    assert.equal(player.state.queue[player.state.index].track.id, manual.id)
  } finally {
    if (player.state.status === 'playing') player.toggle()
  }
})

it('continues Track Radio after Next and retries an attempt invalidated by Clear', async t => {
  const [seed, next, stale] = ['seed', 'next', 'stale'].map(id => makeTrack(id))
  const engine = createFakeEngine()
  const first = deferred()
  const second = deferred()
  const requests = [first, second]
  let calls = 0
  const player = createPlayer({
    artworkURL() {},
    playable: async id => ({ track: id === seed.id ? seed : next, copiesBestFirst: [makeCopy(id)] }),
    trackRadio: () => requests[calls++]?.promise ?? Promise.resolve([]),
  }, { engine, storage: memoryStorage() })
  t.after(() => { if (player.state.status === 'playing') player.toggle() })

  player.play([seed], { autoplay: true })
  await flushMicrotasks()
  player.playNext([stale])
  player.clearUpcoming()
  first.resolve([stale])
  player.next()
  player.next()
  assert.equal(calls, 2)
  second.resolve([next])
  await flushMicrotasks()
  assert.equal(player.state.queue[player.state.index].track, next)
  assert.equal(player.state.status, 'playing')
  assert.equal(player.state.queue.some(entry => entry.track === stale), false)
})

it('uses the played seed copy for station refills until its account disconnects', async t => {
  const seed = makeTrack('plex:alice:home:1||1')
  const fallback = makeTrack('plex:bob:home:1||1')
  const next = makeTrack('plex:alice:home:1||2')
  const accounts = new Set(['alice', 'bob'])
  let onSessionChange
  const plexSession = { accounts, current: true, subscribe(listener) { onSessionChange = listener } }
  const engine = createFakeEngine()
  const stationIDs = []
  const player = createPlayer({
    artworkURL() {},
    playable: async id => ({ track: id === seed.id ? seed : next, copiesBestFirst: [id === seed.id
      ? { ...makeCopy(id), track: fallback, accountID: 'bob' } : makeCopy(id)] }),
    async trackRadio(id) {
      stationIDs.push(id)
      return stationIDs.length === 1 ? [next] : []
    },
  }, { engine, plexSession, storage: memoryStorage() })
  t.after(() => { if (player.state.status === 'playing') player.toggle() })

  player.play([seed], { autoplay: true })
  await flushMicrotasks()
  engine.emit({ type: 'ended' })
  await flushMicrotasks()
  assert.deepEqual(stationIDs, [fallback.id, fallback.id])
  accounts.delete('bob')
  onSessionChange()
  engine.emit({ type: 'ended' })
  await flushMicrotasks()
  assert.deepEqual(stationIDs, [fallback.id, fallback.id, seed.id])
})

it('checks both the queued source and the exact preloaded copy without a second lookup', async t => {
  const [a, b, disabled] = ['plex:alice:home:1||1', 'plex:alice:home:1||2', 'plex:bob:home:2||3'].map(id => makeTrack(id))
  const alternate = makeTrack('plex:bob:home:2||2')
  const tracks = [a, b, disabled]
  const engine = createFakeEngine()
  const lookups = []
  let enabled = true
  const player = createPlayer({
    artworkURL() {},
    get state() { return { sources: [{ key: 'plex:bob:home:2', enabled }] } },
    async playable(id) {
      lookups.push(id)
      const track = tracks.find(candidate => candidate.id === id)
      const own = { ...makeCopy(id), track }
      return { track, copiesBestFirst: id === b.id ? [{ ...makeCopy(alternate.id), track: alternate }, own] : [own] }
    },
  }, { engine, storage: memoryStorage() })
  t.after(() => { if (player.state.status === 'playing') player.toggle() })

  player.play(tracks)
  await flushMicrotasks()
  enabled = false
  engine.emit({ type: 'ended' })
  await flushMicrotasks()
  assert.equal(player.state.streamTrack, b)
  assert.deepEqual(lookups, [a.id, b.id])
  engine.emit({ type: 'ended' })
  await flushMicrotasks()
  assert.equal(player.state.status, 'failed')
  assert.deepEqual(player.state.queue.map(entry => entry.track.id), tracks.map(track => track.id))
})

it('applies quality changes during startup and keeps position and play intent on reload', async t => {
  const track = makeTrack('quality')
  const startup = deferred()
  const engine = createFakeEngine({
    async playCandidates([copy], _position, cancelled, _handler, { paused } = {}) {
      return { status: cancelled() ? 'cancelled' : paused ? 'paused' : 'playing', copy }
    },
  })
  const player = createPlayer({
    artworkURL() {},
    playable: async (_id, quality) => quality === 'high' ? startup.promise : { track, copiesBestFirst: [makeCopy(quality)] },
  }, { engine, storage: memoryStorage() })
  t.after(() => { if (player.state.status === 'playing') player.toggle() })

  player.play([track])
  player.seek(12)
  player.setStreamingQuality('medium')
  await flushMicrotasks()
  startup.resolve({ track, copiesBestFirst: [makeCopy('high')] })
  await flushMicrotasks()
  engine.currentTime = 30
  player.setStreamingQuality('low')
  await flushMicrotasks()
  assert.equal(player.state.status, 'playing')
  player.toggle()
  player.setStreamingQuality('original')
  await flushMicrotasks()
  assert.equal(player.state.status, 'paused')
  assert.equal(player.position.state, 30)
  assert.deepEqual(engine.calls.filter(call => call.type === 'playCandidates')
    .map(call => [call.copies[0].id, call.startPositionSeconds]), [['medium', 12], ['low', 30], ['original', 30]])
})

it('keeps an unchanged direct stream and loads a new paused stream without playing it', async t => {
  const track = makeTrack('direct')
  const copy = makeCopy(track.id)
  const played = []
  const audio = Object.assign(new EventTarget(), {
    src: '', currentTime: 0, duration: 100,
    canPlayType: () => 'probably',
    async play() { played.push(this.src) },
    pause() {}, load() {}, removeAttribute() { this.src = '' },
  })
  const engine = createAudioEngine({ audio, isSafari: () => true })
  const player = createPlayer({
    artworkURL() {},
    playable: async (_id, quality) => ({ track, copiesBestFirst: [quality === 'low' ? { ...copy, direct: undefined } : copy] }),
  }, { engine, storage: memoryStorage() })
  t.after(() => { if (player.state.status === 'playing') player.toggle(); engine.stop() })

  player.play([track])
  await flushMicrotasks()
  const starts = played.length
  player.setStreamingQuality('medium')
  await flushMicrotasks()
  assert.equal(played.length, starts)
  assert.equal(audio.src, copy.direct.url)
  assert.equal(player.state.status, 'playing')

  audio.currentTime = 27
  player.toggle()
  player.setStreamingQuality('low')
  await flushMicrotasks()
  assert.equal(audio.src, copy.hls.nativeURL)
  audio.currentTime = 0
  audio.dispatchEvent(new Event('loadedmetadata'))
  await flushMicrotasks()
  assert.equal(audio.currentTime, 27)
  assert.equal(player.state.status, 'paused')
  assert.equal(played.length, starts)
  player.toggle()
  await flushMicrotasks()
  assert.equal(player.state.status, 'playing')
  assert.equal(played.at(-1), copy.hls.nativeURL)
})

it('keeps omitted Smart Shuffle entries across a reload and removes them through Clear', async t => {
  const [a, b, c] = ['a', 'b', 'c'].map(id => makeTrack(id))
  b.rating = 'disliked'
  const storage = memoryStorage()
  const library = {
    artworkURL() {},
    playable: async id => ({ track: [a, b, c].find(track => track.id === id), copiesBestFirst: [makeCopy(id)] }),
  }
  const create = () => createPlayer(library, { engine: createFakeEngine(), storage })
  const player = create()
  t.after(() => { if (player.state.status === 'playing') player.toggle() })
  player.play([a, b, c])
  await flushMicrotasks()
  player.setSmartShuffle(true)
  player.setShuffled(true)
  const restored = create()
  restored.setShuffled(false)
  assert.deepEqual(restored.state.queue.map(entry => entry.track.id), ['a', 'b', 'c'])
  restored.setShuffled(true)
  restored.clearUpcoming()
  assert.deepEqual(create().state.queue.map(entry => entry.track.id), ['a'])
  const cleared = create()
  cleared.setShuffled(false)
  assert.deepEqual(cleared.state.queue.map(entry => entry.track.id), ['a'])
})
