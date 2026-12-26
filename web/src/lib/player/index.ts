import type { Cloud, CloudState, Library, PlayOptions, Player, PlayerState, RepeatMode, StreamingQuality, TrackRow } from '../contract'
import type { BrowserLibrary, PlexPlayable, PlexSessionScope } from '../library/preferences'
import { isStreamingQuality } from '../library/streamingQuality'
import { sourceAccount, trackAccount, trackSource } from '../library/source'
import { isSharedPlaylistTrack } from '../library/shared'
import { appendAutoplay, autoplaySeed, autoplaySlots, pruneAutoplay } from './autoplay'
import { createAudioEngine, type AudioEngine, type AudioEngineOptions } from './engine'
import { createMediaSessionBridge } from './mediaSession'
import { createObservable } from './observable'
import {
  advanceIndex,
  appendLast,
  clearUpcomingEntries,
  currentEntry,
  emptyQueueState,
  filterQueue,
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
  type IDGenerator,
  type QueueState,
  type RandomSource,
} from './queue'
import { smartOrder } from './smartShuffle'
import { createPlaybackReporter } from './reporting'
import {
  clampVolume,
  readPlayerPreference,
  savePlayerPreference,
  defaultStorage,
  loadPersistedPosition,
  loadPersistedSession,
  loadPersistedVolume,
  migrateLegacyQueue,
  savePersistedPosition,
  savePersistedSession,
  savePersistedVolume,
  type StorageBackend,
} from './storage'

const MAX_CONSECUTIVE_FAILURES = 3
const POSITION_TICK_MS = 250
const POSITION_PERSIST_INTERVAL_MS = 2_000

export type PlayerLibrary = Pick<Library, 'artworkURL'> & Partial<Pick<Library, 'state' | 'subscribe' | 'trackRadio'>> & Partial<Pick<BrowserLibrary, 'nearestTracks'>> & { playable(trackID: string, quality?: StreamingQuality): Promise<PlexPlayable> }

type StreamCopy = PlexPlayable['copiesBestFirst'][number]

export interface CreatePlayerOptions extends AudioEngineOptions {
  engine?: AudioEngine
  storage?: StorageBackend
  random?: RandomSource
  nextEntryID?: IDGenerator
  now?: () => number
  plexSession?: PlexSessionScope
  cloud?: Pick<Cloud, 'state' | 'subscribe'>
}

function defaultEntryID(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID()
  }
  return `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`
}

function trackFailureMessage(track: TrackRow): string {
  if (track.unplayableReason) return track.unplayableReason
  return `Couldn’t play “${track.title}”.`
}

export function createPlayer(
  library: PlayerLibrary,
  options: CreatePlayerOptions = {},
): Player {
  const storage = 'storage' in options ? options.storage : defaultStorage()
  const random = options.random ?? Math.random
  const nextEntryID = options.nextEntryID ?? defaultEntryID
  const now = options.now ?? Date.now
  const engine = options.engine ?? createAudioEngine(options)
  const reporter = createPlaybackReporter(now)

  const initialVolume = loadPersistedVolume(storage)
  engine.setVolume(initialVolume)

  const { plexSession, cloud } = options
  const canPersist = () => !plexSession || plexSession.current
  const accountConnected = (id?: string) => !id || !plexSession || plexSession.accounts.has(id)
  const belongsToConnectedAccount = (track: TrackRow) => accountConnected(trackAccount(track.id))
  const sourceEnabled = (key?: string) => !key || !library.state?.sources?.some(source => source.key === key && !source.enabled)
  const copySource = (copy: StreamCopy) => copy.source ?? (copy.track && trackSource(copy.track.id))
  const copyAccount = (copy: StreamCopy) => copy.accountID ?? sourceAccount(copySource(copy) ?? '')
  const canStartCopy = (copy: StreamCopy) => accountConnected(copyAccount(copy)) && sourceEnabled(copySource(copy))
  const libraryEntry = ({ track }: { track: TrackRow }) => !isSharedPlaylistTrack(track)
  const hasSharedPlaylists = ({ phase }: Pick<CloudState, 'phase'>) => phase === 'signedIn' || phase === 'paused'
  const allowedTracks = (tracks: TrackRow[]) => tracks.filter(track =>
    belongsToConnectedAccount(track) && (!cloud || hasSharedPlaylists(cloud.state) || !isSharedPlaylistTrack(track)))
  migrateLegacyQueue(storage, plexSession?.legacyAccount)
  const persistedSession = canPersist() ? loadPersistedSession(storage) : undefined
  let queueState: QueueState = persistedSession
    ? restoreQueueState({
        entries: persistedSession.queue,
        index: persistedSession.index,
        repeat: persistedSession.repeat,
        shuffled: persistedSession.shuffled,
        originalOrder: persistedSession.originalOrder,
      })
    : emptyQueueState()

  queueState = filterQueue(queueState, ({ track }) => belongsToConnectedAccount(track))
  const restoredEntry = currentEntry(queueState)
  const restoredTrack = restoredEntry?.track
  const initialDuration = restoredTrack?.durationSeconds ?? 0
  const restoredPosition = restoredEntry
    ? loadPersistedPosition(storage, restoredEntry.entryID)
    : 0
  const initialPosition = initialDuration > 0 ? Math.min(restoredPosition, initialDuration) : restoredPosition

  let hasUserQueueEdits = !!queueState.entries.length && persistedSession?.hasUserQueueEdits === true
  let smartShuffle = readPlayerPreference(storage, 'smartShuffle') === 'true'
  let autoplay = readPlayerPreference(storage, 'autoplay') === 'true'
  const savedQuality = readPlayerPreference(storage, 'streamingQuality')
  let streamingQuality: StreamingQuality = isStreamingQuality(savedQuality) ? savedQuality : 'high'
  const stateStore = createObservable<PlayerState>({
    autoplay,
    streamingQuality,
    smartShuffle,
    hasUserQueueEdits,
    queue: queueState.entries,
    index: queueState.index,
    status: restoredTrack ? 'paused' : 'idle',
    durationSeconds: initialDuration,
    repeat: queueState.repeat,
    shuffled: queueState.shuffled,
    volume: initialVolume,
  })
  const positionStore = createObservable<number>(initialPosition)

  let loadGeneration = 0
  let startup: { generation: number; paused: boolean; hasCandidates: boolean } | undefined
  let consecutiveFailures = 0
  let activeEntryID: string | undefined
  let activeCopy: StreamCopy | undefined
  let pendingSeekSeconds: number | undefined = restoredTrack ? initialPosition : undefined
  let positionTimer: ReturnType<typeof setInterval> | undefined
  let lastPositionPersistAt = 0
  let refinement = 0
  let shouldRefine = false
  let stationRequest: { seedID: string; trackID: string; promise: Promise<void> } | undefined
  let resolvedStationSeed: { entryID: string; trackID: string } | undefined
  let stationAttempt: string | undefined
  let preloaded: { trackID: string; promise: Promise<PlexPlayable> } | undefined
  const autoplayLookahead = () => library.state?.autoplayLookahead

  function persistSessionNow(): void {
    if (!canPersist()) return
    lastPositionPersistAt = now()
    const generated = new Set(queueState.entries.slice(queueState.index + 1).filter(entry => entry.source === 'autoplay'))
    const saved = filterQueue(queueState, entry => libraryEntry(entry) && !generated.has(entry))
    savePersistedSession(storage, {
      queue: saved.entries,
      hasUserQueueEdits,
      index: saved.index,
      position: currentEntry(saved) === currentEntry(queueState) ? positionStore.state : 0,
      repeat: saved.repeat,
      shuffled: saved.shuffled,
      originalOrder: saved.originalOrder,
    })
  }

  function persistPositionThrottled(): void {
    const active = currentEntry(queueState)
    if (canPersist() && active && libraryEntry(active) && now() - lastPositionPersistAt >= POSITION_PERSIST_INTERVAL_MS) {
      lastPositionPersistAt = now()
      savePersistedPosition(storage, active.entryID, positionStore.state)
    }
  }

  function stopPositionTicker(): void {
    if (positionTimer !== undefined) {
      clearInterval(positionTimer)
      positionTimer = undefined
    }
  }

  function preloadNext(): void {
    const upcoming = peekNextEntry(queueState, 'manual')
    if (!upcoming || upcoming.track.id === currentEntry(queueState)?.track.id || !sourceEnabled(trackSource(upcoming.track.id))) {
      preloaded = undefined
      return
    }
    if (preloaded?.trackID === upcoming.track.id) return

    const trackID = upcoming.track.id
    const promise = library.playable(trackID, streamingQuality)
    preloaded = { trackID, promise }
    void promise.catch(() => {
      if (preloaded?.promise === promise) preloaded = undefined
    })
  }

  function refreshPreloadValidity(): void {
    if (stateStore.state.status === 'playing') {
      preloadNext()
    } else if (preloaded?.trackID !== peekNextEntry(queueState, 'manual')?.track.id) {
      preloaded = undefined
    }
  }

  function startPositionTicker(): void {
    stopPositionTicker()
    positionTimer = setInterval(() => {
      if (stateStore.state.status !== 'playing') {
        stopPositionTicker()
        return
      }
      const duration = engine.duration || stateStore.state.durationSeconds
      const current = engine.currentTime
      const clamped = duration > 0 ? Math.min(current, duration) : current
      positionStore.set(clamped)
      reporter.observePlaying(clamped, duration)
      persistPositionThrottled()
    }, POSITION_TICK_MS)
  }

  function emitState(patch: Partial<PlayerState>): void {
    const next: PlayerState = {
      ...stateStore.state,
      queue: queueState.entries,
      autoplay,
      hasUserQueueEdits,
      index: queueState.index,
      repeat: queueState.repeat,
      shuffled: queueState.shuffled,
      ...patch,
    }
    if (next.problem === undefined) {
      delete next.problem
    }
    stateStore.set(next)
  }

  function cancelRefinement() {
    shouldRefine = false
    refinement += 1
    if (stateStore.state.refiningShuffle) emitState({ refiningShuffle: false })
  }

  function refineShuffle() {
    if (!shouldRefine || !smartShuffle || !queueState.shuffled || !library.nearestTracks) return
    shouldRefine = false
    const revision = ++refinement
    const entries = queueState.entries
    const start = entries.findIndex((entry, index) => index > queueState.index + 1 && entry.source === undefined)
    if (start < 0) return
    let end = start
    while (end < entries.length && end < start + 47 && entries[end].source === undefined) end += 1
    if (end - start < 2) return
    const tracks = entries.slice(start - 1, end).map(entry => entry.track.id)
    emitState({ refiningShuffle: true })
    void library.nearestTracks([...new Set(tracks)]).then(neighbours => {
      if (refinement !== revision || !Object.keys(neighbours).length || queueState.index + 1 >= end - 1) return
      const first = Math.max(start, queueState.index + 2)
      const current = queueState.entries
      if (!entries.slice(first - 1, end).every((entry, offset) => current[first - 1 + offset] === entry)) return
      const ordered = smartOrder(neighbours)(current.slice(first, end), random, current[first - 1])
      if (!ordered.every((entry, offset) => entry === current[first + offset]) || ordered.length !== end - first) {
        queueState = { ...queueState, entries: [...current.slice(0, first), ...ordered, ...current.slice(end)] }
        emitState({})
        persistSessionNow()
      }
    }).catch(() => {}).finally(() => {
      if (refinement === revision) emitState({ refiningShuffle: false })
    })
  }

  function refreshAutoplay() {
    const current = currentEntry(queueState)
    const seed = autoplaySeed(queueState)
    if (!autoplay || queueState.repeat !== 'off' || !seed || !current || !autoplaySlots(queueState, autoplayLookahead()) || !library.trackRadio) return
    const trackID = resolvedStationSeed?.entryID === seed.entryID ? resolvedStationSeed.trackID : seed.track.id
    if (stationRequest?.seedID === seed.entryID && stationRequest.trackID === trackID) return stationRequest.promise
    const attempt = current.entryID + ':' + seed.entryID + ':' + trackID
    if (stationAttempt === attempt) return
    stationAttempt = attempt

    const valid = () => stationRequest === request && autoplay && queueState.repeat === 'off'
      && autoplaySeed(queueState)?.entryID === seed.entryID
    const promise = library.trackRadio(trackID).then(tracks => {
      if (!valid()) return
      queueState = appendAutoplay(queueState, allowedTracks(tracks), nextEntryID, autoplayLookahead())
      emitState({ autoplayNotice: tracks.length ? undefined : 'Plex has no sonic recommendations for this song. Check that sonic analysis is enabled on its server.' })
      refreshPreloadValidity()
    }).catch(() => {
      if (valid()) emitState({ autoplayNotice: 'Couldn’t load Autoplay from Plex.' })
    }).finally(() => {
      if (stationRequest === request) stationRequest = undefined
    })
    const request = { seedID: seed.entryID, trackID, promise }
    stationRequest = request
    return promise
  }

  function saveAutoplay(enabled: boolean) {
    autoplay = enabled
    savePlayerPreference(storage, 'autoplay', String(enabled))
  }

  function updateAutoplay(enabled: boolean) {
    if (autoplay === enabled) return
    saveAutoplay(enabled)
    stationRequest = undefined
    stationAttempt = undefined
    queueState = pruneAutoplay(queueState, enabled, autoplayLookahead())
    emitState({ autoplayNotice: undefined })
    refreshPreloadValidity()
    persistSessionNow()
    void refreshAutoplay()
  }

  const mediaSession = createMediaSessionBridge(
    (ref, pixels) => library.artworkURL(ref, pixels),
    {
      play() {
        if (stateStore.state.status !== 'playing') {
          resumeOrStartCurrent()
        }
      },
      pause() {
        pausePlayback()
      },
      next() {
        nextTrack()
      },
      previous() {
        previousTrack()
      },
      seek(seconds) {
        seekTo(seconds)
      },
      stop() {
        stopPlaybackToIdle()
      },
      currentPosition() {
        return positionStore.state
      },
    },
  )

  if (restoredTrack) {
    mediaSession.syncTrack(restoredTrack)
    mediaSession.syncPlayback('paused', initialPosition, initialDuration)
  }

  function finishActiveTrack(reachedEnd: boolean): void {
    const duration = engine.duration || stateStore.state.durationSeconds
    const seconds = reachedEnd ? Math.max(positionStore.state, duration) : positionStore.state
    reporter.finishPlay(seconds, duration, reachedEnd)
    activeCopy = undefined
  }

  function stopPlaybackToIdle(persist = true): void {
    loadGeneration += 1
    startup = undefined
    stopPositionTicker()
    finishActiveTrack(false)
    engine.stop()
    activeEntryID = undefined
    pendingSeekSeconds = undefined
    positionStore.set(0)
    emitState({
      status: 'idle',
      streamTrack: undefined,
      problem: undefined,
      durationSeconds: currentEntry(queueState)?.track.durationSeconds ?? 0,
    })
    mediaSession.syncPlayback('idle', 0, stateStore.state.durationSeconds)
    if (persist) persistSessionNow()
  }

  function pausePlayback(): void {
    const currentStatus = stateStore.state.status
    if (currentStatus === 'playing') {
      const currentPos = engine.currentTime
      stopPositionTicker()
      engine.pause()
      positionStore.set(currentPos)
      emitState({ status: 'paused' })
      reporter.reportState('paused', currentPos)
      mediaSession.syncPlayback('paused', currentPos, stateStore.state.durationSeconds)
      persistSessionNow()
      return
    }
    if (currentStatus === 'loading') {
      loadGeneration += 1
      startup = undefined
      stopPositionTicker()
      engine.stop()
      activeEntryID = undefined
      emitState({ status: 'paused' })
      reporter.reportState('paused', positionStore.state)
      mediaSession.syncPlayback('paused', positionStore.state, stateStore.state.durationSeconds)
      persistSessionNow()
    }
  }

  function handleTrackFailure(
    generation: number, track: TrackRow, offline: boolean, { paused = false, keepsPlace = false } = {},
  ): void {
    if (generation !== loadGeneration) return
    startup = undefined
    stopPositionTicker()
    engine.stop()
    activeEntryID = undefined
    activeCopy = undefined
    reporter.clear()

    const problem = offline ? 'Connection lost. Check your network and try again.' : trackFailureMessage(track)
    if (paused || offline || keepsPlace) {
      const status = paused ? 'paused' : 'failed'
      emitState({ status, problem })
      mediaSession.syncPlayback(status, positionStore.state, stateStore.state.durationSeconds)
      persistSessionNow()
      return
    }

    consecutiveFailures += 1

    if (consecutiveFailures >= MAX_CONSECUTIVE_FAILURES) {
      emitState({
        status: 'failed',
        problem: `Stopped after ${MAX_CONSECUTIVE_FAILURES} tracks failed to play. ${problem}`,
      })
      mediaSession.syncPlayback('failed', 0, stateStore.state.durationSeconds)
      persistSessionNow()
      return
    }

    const advanced = advanceIndex(queueState, 'skip')
    if (advanced.action === 'stop') {
      emitState({ status: 'failed', problem })
      mediaSession.syncPlayback('failed', 0, stateStore.state.durationSeconds)
      persistSessionNow()
      return
    }

    emitState({ status: 'failed', problem })
    queueState = advanced.state
    void loadCurrentTrack(0, problem)
  }

  function handleTrackEnded(generation: number): void {
    if (generation !== loadGeneration) return
    stopPositionTicker()
    finishActiveTrack(true)
    advancePlayback('ended')
  }

  function advancePlayback(reason: 'ended' | 'manual'): void {
    const paused = reason === 'manual' && stateStore.state.status === 'paused'
    const advance = () => {
      const next = advanceIndex(queueState, reason)
      if (next.action === 'stop') return false
      queueState = next.state
      if (paused) selectPaused()
      else void loadCurrentTrack(0, undefined)
      return true
    }

    if (advance()) return
    const request = refreshAutoplay()
    const waitingStatus = request && !paused ? 'loading' : 'paused'
    selectPaused(waitingStatus)
    const generation = loadGeneration
    void request?.then(() => {
      if (generation !== loadGeneration || stateStore.state.status !== waitingStatus) return
      if (!autoplay || queueState.repeat !== 'off' || !advance()) selectPaused()
    })
  }

  async function loadCurrentTrack(
    startPositionSeconds: number,
    carryProblem: string | undefined,
    { paused = false, qualityReload = false, playable: prepared, fallback }: {
      paused?: boolean; qualityReload?: boolean; playable?: PlexPlayable; fallback?: StreamCopy
    } = {},
  ): Promise<void> {
    queueState = pruneAutoplay(queueState, autoplay, autoplayLookahead())
    const entry = currentEntry(queueState)
    if (!entry) {
      stopPlaybackToIdle()
      return
    }

    const generation = ++loadGeneration
    const loading = { generation, paused, hasCandidates: false }
    const failure = { paused, keepsPlace: qualityReload }
    startup = loading
    stopPositionTicker()
    if (!qualityReload) finishActiveTrack(false)
    activeEntryID = undefined
    pendingSeekSeconds = startPositionSeconds > 0 ? startPositionSeconds : undefined

    const track = entry.track
    const initialDurationSeconds = track.durationSeconds
    positionStore.set(startPositionSeconds)
    emitState({
      status: 'loading',
      streamTrack: undefined,
      problem: carryProblem,
      durationSeconds: initialDurationSeconds,
      autoplayNotice: stationAttempt === undefined ? undefined : stateStore.state.autoplayNotice,
    })
    mediaSession.syncTrack(track)
    mediaSession.syncPlayback('loading', startPositionSeconds, initialDurationSeconds)
    persistSessionNow()

    const source = trackSource(track.id)
    let playable: PlexPlayable
    try {
      if (!sourceEnabled(source)) throw new Error('This track’s library is turned off.')
      if (prepared) {
        playable = prepared
      } else if (preloaded?.trackID === track.id) {
        const cachedPromise = preloaded.promise
        preloaded = undefined
        playable = await cachedPromise
      } else {
        playable = await library.playable(track.id, streamingQuality)
      }
    } catch {
      const offline = typeof navigator !== 'undefined' && navigator.onLine === false
      handleTrackFailure(generation, track, offline, failure)
      return
    }

    if (generation !== loadGeneration) return

    const effectiveTrack = playable.track ?? track
    const canStart = (copy: StreamCopy) => sourceEnabled(source) && canStartCopy(copy)
    const copies = [...playable.copiesBestFirst, ...(fallback ? [fallback] : [])].filter(canStart)
    if (!copies.length) {
      const offline = typeof navigator !== 'undefined' && navigator.onLine === false
      handleTrackFailure(generation, effectiveTrack, offline, failure)
      return
    }

    const seekTarget = pendingSeekSeconds ?? startPositionSeconds
    loading.hasCandidates = true
    const result = await engine.playCandidates(
      copies,
      seekTarget,
      () => generation !== loadGeneration,
      event => {
        if (generation !== loadGeneration) return
        if (event.type === 'ended') {
          handleTrackEnded(generation)
          return
        }
        if (event.type === 'duration') {
          if (Math.abs(event.durationSeconds - stateStore.state.durationSeconds) > 0.25) {
            emitState({ durationSeconds: event.durationSeconds })
            mediaSession.syncPlayback(
              stateStore.state.status,
              positionStore.state,
              event.durationSeconds,
            )
          }
          return
        }
        if (event.type === 'paused') {
          if (stateStore.state.status === 'playing') {
            const pos = engine.currentTime
            stopPositionTicker()
            positionStore.set(pos)
            emitState({ status: 'paused' })
            reporter.reportState('paused', pos)
            mediaSession.syncPlayback('paused', pos, stateStore.state.durationSeconds)
            persistSessionNow()
          }
          return
        }
        if (event.type === 'playing') {
          if (stateStore.state.status === 'paused') {
            emitState({ status: 'playing', problem: undefined })
            startPositionTicker()
            reporter.reportState('playing', engine.currentTime)
            mediaSession.syncPlayback('playing', engine.currentTime, stateStore.state.durationSeconds)
          }
          return
        }
        if (event.type === 'error') {
          const stoppedAt = engine.currentTime || positionStore.state
          stopPositionTicker()
          engine.stop()
          activeEntryID = undefined
          pendingSeekSeconds = stoppedAt
          positionStore.set(stoppedAt)
          reporter.reportState('paused', stoppedAt)
          const problem = event.network
            ? 'Playback stopped because the network connection was lost.'
            : trackFailureMessage(effectiveTrack)
          emitState({ status: 'failed', problem })
          mediaSession.syncPlayback('failed', stoppedAt, stateStore.state.durationSeconds)
          persistSessionNow()
        }
      },
      { paused, canPlay: canStart },
    )

    if (generation !== loadGeneration || result.status === 'cancelled') return

    if (result.status === 'failed') {
      handleTrackFailure(generation, effectiveTrack, result.offline, failure)
      return
    }

    startup = undefined
    const played: StreamCopy = result.copy
    if (!canStart(played)) {
      handleTrackFailure(generation, effectiveTrack, false, failure)
      return
    }
    activeCopy = played
    if (autoplaySeed(queueState) === entry) {
      const trackID = played.track?.id ?? track.id
      resolvedStationSeed = { entryID: entry.entryID, trackID }
      if (stationRequest?.seedID === entry.entryID && stationRequest.trackID !== trackID) stationRequest = undefined
    }
    activeEntryID = entry.entryID
    const resolvedDuration = engine.duration || effectiveTrack.durationSeconds || stateStore.state.durationSeconds
    const latestSeekTarget = pendingSeekSeconds ?? seekTarget
    if (latestSeekTarget !== seekTarget) engine.seek(latestSeekTarget)

    if (result.status !== 'playing') {
      pendingSeekSeconds = latestSeekTarget
      emitState({
        status: 'paused',
        streamTrack: played.track,
        problem: undefined,
        durationSeconds: resolvedDuration,
      })
      if (qualityReload) reporter.continuePlay(played, 'paused', latestSeekTarget)
      mediaSession.syncPlayback('paused', positionStore.state, resolvedDuration)
      persistSessionNow()
      return
    }

    pendingSeekSeconds = undefined

    consecutiveFailures = 0
    const startedAt = engine.currentTime || latestSeekTarget
    positionStore.set(startedAt)
    emitState({
      status: 'playing',
      streamTrack: played.track,
      problem: undefined,
      durationSeconds: resolvedDuration,
    })
    if (qualityReload) reporter.continuePlay(played, 'playing', startedAt)
    else reporter.beginPlay(played, startedAt)
    mediaSession.syncPlayback('playing', startedAt, resolvedDuration)
    startPositionTicker()
    preloadNext()
    void refreshAutoplay()
    refineShuffle()
    persistSessionNow()
  }

  function resumeOrStartCurrent(): void {
    const entry = currentEntry(queueState)
    if (!entry) return

    if (
      stateStore.state.status === 'paused'
      && engine.hasActiveSource()
      && activeEntryID === entry.entryID
      && activeCopy
      && sourceEnabled(trackSource(entry.track.id))
      && canStartCopy(activeCopy)
    ) {
      const copy = activeCopy
      if (pendingSeekSeconds !== undefined) {
        engine.seek(pendingSeekSeconds)
        pendingSeekSeconds = undefined
      }
      const generation = loadGeneration
      void engine.resume().then(outcome => {
        if (generation !== loadGeneration) return
        if (outcome === 'playing') {
          consecutiveFailures = 0
          const pos = engine.currentTime
          positionStore.set(pos)
          emitState({ status: 'playing', problem: undefined })
          reporter.continuePlay(copy, 'playing', pos)
          mediaSession.syncPlayback('playing', pos, stateStore.state.durationSeconds)
          startPositionTicker()
          preloadNext()
          void refreshAutoplay()
          refineShuffle()
          return
        }
        if (outcome === 'autoplayBlocked') {
          emitState({ status: 'paused', problem: undefined })
          mediaSession.syncPlayback('paused', positionStore.state, stateStore.state.durationSeconds)
          return
        }
        void loadCurrentTrack(positionStore.state, undefined)
      })
      return
    }

    engine.primeForAutoplay()
    consecutiveFailures = 0
    const startAt = stateStore.state.status === 'idle'
      ? 0
      : (pendingSeekSeconds ?? positionStore.state)
    void loadCurrentTrack(startAt, undefined)
  }

  function selectPaused(status: 'paused' | 'loading' = 'paused') {
    queueState = pruneAutoplay(queueState, autoplay, autoplayLookahead())
    stopPlaybackToIdle(false)
    const track = currentEntry(queueState)?.track
    if (!track) return
    emitState({ status })
    mediaSession.syncTrack(track)
    mediaSession.syncPlayback(status, 0, track.durationSeconds)
    persistSessionNow()
  }

  async function reloadStreamingQuality(quality: StreamingQuality): Promise<void> {
    const entry = currentEntry(queueState)
    const status = stateStore.state.status
    const generation = loadGeneration
    const loading = startup?.generation === generation ? startup : undefined
    if (!entry || (!loading && activeEntryID !== entry.entryID) || status === 'idle' || status === 'failed') return

    const reload = (playable?: PlexPlayable) => loadCurrentTrack(
      stateStore.state.status === 'playing' ? engine.currentTime : pendingSeekSeconds ?? positionStore.state,
      undefined,
      { paused: stateStore.state.status === 'paused' || !!loading?.paused, qualityReload: true, playable, fallback: activeEntryID === entry.entryID ? activeCopy : undefined },
    )
    if (loading && (!loading.hasCandidates || !engine.directURL)) {
      engine.stop()
      await reload()
      return
    }

    const playable = await library.playable(entry.track.id, quality).catch(() => undefined)
    if (!playable || generation !== loadGeneration || quality !== streamingQuality) return
    if (engine.directURL && playable.copiesBestFirst.some(copy => canStartCopy(copy) && copy.direct?.url === engine.directURL)) return
    await reload(playable)
  }

  function nextTrack(): void {
    if (queueState.entries.length === 0) return
    consecutiveFailures = 0
    if (stateStore.state.status !== 'paused') engine.primeForAutoplay()
    advancePlayback('manual')
  }

  function previousTrack(): void {
    if (queueState.entries.length === 0) return
    consecutiveFailures = 0
    const currentPos = stateStore.state.status === 'playing'
      ? engine.currentTime
      : positionStore.state
    const retreated = retreatIndex(queueState, currentPos)
    if (retreated.action === 'none') return
    if (retreated.action === 'restart') {
      const entry = currentEntry(queueState)
      if (
        entry
        && activeEntryID === entry.entryID
        && engine.hasActiveSource()
        && (stateStore.state.status === 'playing' || stateStore.state.status === 'paused')
      ) {
        engine.seek(0)
        positionStore.set(0)
        if (stateStore.state.status === 'playing') {
          reporter.resetPlay(0)
        } else {
          reporter.reportState('paused', 0)
        }
        mediaSession.syncPlayback(stateStore.state.status, 0, stateStore.state.durationSeconds)
        persistSessionNow()
        return
      }
      engine.primeForAutoplay()
      void loadCurrentTrack(0, undefined)
      return
    }
    queueState = retreated.state
    if (stateStore.state.status === 'paused') {
      selectPaused()
      return
    }
    engine.primeForAutoplay()
    void loadCurrentTrack(0, undefined)
  }

  function seekTo(seconds: number): void {
    if (!Number.isFinite(seconds)) return
    const hasCurrentSource = engine.hasActiveSource() && activeEntryID === currentEntry(queueState)?.entryID
    const duration = (hasCurrentSource ? engine.duration : 0) || stateStore.state.durationSeconds
    const clamped = duration > 0
      ? Math.min(Math.max(0, seconds), duration)
      : Math.max(0, seconds)

    if (hasCurrentSource) {
      engine.seek(clamped)
      pendingSeekSeconds = undefined
    } else {
      pendingSeekSeconds = clamped
    }
    positionStore.set(clamped)
    if (stateStore.state.status === 'playing') {
      reporter.reportState('playing', clamped)
    } else if (stateStore.state.status === 'paused') {
      reporter.reportState('paused', clamped)
    }
    mediaSession.syncPlayback(stateStore.state.status, clamped, duration)
    persistSessionNow()
  }

  function playTracks(tracks: TrackRow[], playOptions?: PlayOptions): void {
    tracks = allowedTracks(tracks)
    cancelRefinement()
    hasUserQueueEdits = false
    consecutiveFailures = 0
    preloaded = undefined
    stationRequest = undefined
    stationAttempt = undefined
    resolvedStationSeed = undefined
    if (tracks.length === 0) {
      queueState = replaceQueue(queueState, [], playOptions, nextEntryID, random)
      stopPlaybackToIdle()
      mediaSession.clear()
      return
    }
    engine.primeForAutoplay()
    if (playOptions?.autoplay) saveAutoplay(true)
    queueState = replaceQueue(queueState, tracks, playOptions, nextEntryID, random, smartShuffle ? smartOrder() : undefined)
    shouldRefine = queueState.shuffled && smartShuffle
    void loadCurrentTrack(0, undefined)
  }

  if (typeof globalThis.addEventListener === 'function') {
    globalThis.addEventListener('pagehide', () => {
      persistSessionNow()
    })
  }
  if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'hidden') {
        persistSessionNow()
      }
    })
  }

  function pruneQueue(next: QueueState, stop = false) {
    if (next === queueState && !stop) return
    const removedCurrent = currentEntry(next) !== currentEntry(queueState)
    queueState = next
    if (removedCurrent || stop) {
      preloaded = undefined
      stopPlaybackToIdle()
      mediaSession.clear()
    } else {
      emitState({})
      refreshPreloadValidity()
      persistSessionNow()
    }
  }

  plexSession?.subscribe(() => {
    cancelRefinement()
    stationRequest = undefined
    stationAttempt = undefined
    if (resolvedStationSeed && !accountConnected(trackAccount(resolvedStationSeed.trackID))) resolvedStationSeed = undefined
    preloaded = undefined
    pruneQueue(filterQueue(queueState, ({ track }) => belongsToConnectedAccount(track)), !!activeCopy && !accountConnected(copyAccount(activeCopy)))
  })
  library.subscribe?.(() => {
    if (preloaded && !sourceEnabled(trackSource(preloaded.trackID))) preloaded = undefined
  })
  cloud?.subscribe(state => {
    if (!hasSharedPlaylists(state)) pruneQueue(filterQueue(queueState, libraryEntry))
  })

  return {
    get state() {
      return stateStore.state
    },
    subscribe(listener) {
      return stateStore.subscribe(listener)
    },
    position: {
      get state() {
        return positionStore.state
      },
      subscribe(listener) {
        return positionStore.subscribe(listener)
      },
    },
    showPlaybackTargets: engine.showPlaybackTargets,
    prepare() {
      if (stateStore.state.status !== 'playing' && stateStore.state.status !== 'loading') engine.primeForAutoplay()
    },
    play: playTracks,
    playNext(tracks) {
      tracks = allowedTracks(tracks)
      if (tracks.length === 0) return
      if (!currentEntry(queueState)) {
        playTracks(tracks)
        return
      }
      cancelRefinement()
      queueState = pruneAutoplay(insertNext(queueState, tracks, nextEntryID), autoplay, autoplayLookahead())
      hasUserQueueEdits = true
      emitState({})
      refreshPreloadValidity()
      persistSessionNow()
    },
    playLast(tracks) {
      tracks = allowedTracks(tracks)
      if (tracks.length === 0) return
      if (!currentEntry(queueState)) {
        playTracks(tracks)
        return
      }
      cancelRefinement()
      queueState = pruneAutoplay(appendLast(queueState, tracks, nextEntryID), autoplay, autoplayLookahead())
      hasUserQueueEdits = true
      emitState({})
      refreshPreloadValidity()
      persistSessionNow()
      if (stateStore.state.status === 'playing') void refreshAutoplay()
    },
    toggle() {
      if (stateStore.state.status === 'playing' || stateStore.state.status === 'loading') {
        pausePlayback()
      } else {
        resumeOrStartCurrent()
      }
    },
    next: nextTrack,
    previous: previousTrack,
    seek: seekTo,
    jump(entryID) {
      const jumped = jumpToEntry(queueState, entryID)
      if (!jumped.found) return
      consecutiveFailures = 0
      engine.primeForAutoplay()
      queueState = jumped.state
      void loadCurrentTrack(0, undefined)
    },
    move(entryID, toIndex) {
      const nextQueue = moveEntry(queueState, entryID, toIndex)
      if (nextQueue === queueState) return
      cancelRefinement()
      queueState = pruneAutoplay(nextQueue, autoplay, autoplayLookahead())
      hasUserQueueEdits = true
      emitState({})
      refreshPreloadValidity()
      persistSessionNow()
      if (stateStore.state.status === 'playing') void refreshAutoplay()
    },
    remove(entryID) {
      const removed = removeEntry(queueState, entryID)
      if (!removed.changed) return
      cancelRefinement()
      queueState = removed.state
      hasUserQueueEdits = true
      if (!removed.removedCurrent) {
        emitState({})
        refreshPreloadValidity()
        persistSessionNow()
        return
      }
      const wasActive = stateStore.state.status === 'playing' || stateStore.state.status === 'loading'
      loadGeneration += 1
      startup = undefined
      stopPositionTicker()
      finishActiveTrack(false)
      engine.stop()
      activeEntryID = undefined
      pendingSeekSeconds = undefined

      const nextActive = currentEntry(queueState)
      if (!nextActive) {
        positionStore.set(0)
        emitState({ status: 'idle', streamTrack: undefined, problem: undefined, durationSeconds: 0 })
        mediaSession.clear()
        persistSessionNow()
        return
      }
      if (wasActive) {
        engine.primeForAutoplay()
        consecutiveFailures = 0
        void loadCurrentTrack(0, undefined)
        return
      }
      positionStore.set(0)
      emitState({
        status: 'paused',
        problem: undefined,
        durationSeconds: nextActive.track.durationSeconds,
        streamTrack: undefined,
      })
      mediaSession.syncTrack(nextActive.track)
      mediaSession.syncPlayback('paused', 0, nextActive.track.durationSeconds)
      persistSessionNow()
    },
    clearUpcoming() {
      const nextQueue = clearUpcomingEntries(queueState)
      if (nextQueue === queueState && !hasUserQueueEdits && !stationAttempt) return
      cancelRefinement()
      queueState = nextQueue
      stationRequest = undefined
      stationAttempt = undefined
      hasUserQueueEdits = false
      emitState({})
      refreshPreloadValidity()
      persistSessionNow()
    },
    setStreamingQuality(quality) {
      if (streamingQuality === quality) return
      streamingQuality = quality
      savePlayerPreference(storage, 'streamingQuality', quality)
      preloaded = undefined
      emitState({ streamingQuality })
      refreshPreloadValidity()
      void reloadStreamingQuality(quality)
    },
    setAutoplay: updateAutoplay,
    setRepeat(mode: RepeatMode) {
      const nextQueue = setRepeatMode(queueState, mode)
      if (nextQueue === queueState) return
      queueState = nextQueue
      if (mode === 'off') stationAttempt = undefined
      emitState({})
      refreshPreloadValidity()
      persistSessionNow()
      void refreshAutoplay()
    },
    setSmartShuffle(enabled) {
      if (smartShuffle === enabled) return
      smartShuffle = enabled
      savePlayerPreference(storage, 'smartShuffle', String(enabled))
      if (!enabled) cancelRefinement()
      emitState({ smartShuffle })
    },
    setShuffled(shuffled: boolean) {
      const nextQueue = setShuffleMode(queueState, shuffled, random, smartShuffle ? smartOrder() : undefined)
      if (nextQueue === queueState) return
      cancelRefinement()
      queueState = pruneAutoplay(nextQueue, autoplay, autoplayLookahead())
      emitState({})
      refreshPreloadValidity()
      persistSessionNow()
      shouldRefine = shuffled && smartShuffle
      if (stateStore.state.status === 'playing') refineShuffle()
    },
    setVolume(volume: number) {
      const clamped = clampVolume(volume)
      engine.setVolume(clamped)
      emitState({ volume: clamped })
      savePersistedVolume(storage, clamped)
    },
  }
}
