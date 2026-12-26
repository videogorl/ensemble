import type { Playable } from '../contract'

export const SCROBBLE_COMPLETION_THRESHOLD = 0.9

const BASE_TIMELINE_INTERVAL_MS = 10_000
const BACKOFF_MEDIUM_INTERVAL_MS = 30_000
const BACKOFF_MAX_INTERVAL_MS = 60_000

export type PlayableCopy = Playable['copiesBestFirst'][number]

export interface PlaybackReporter {
  beginPlay(copy: PlayableCopy, seconds: number): void
  continuePlay(copy: PlayableCopy, event: 'playing' | 'paused', seconds: number): void
  resetPlay(seconds: number): void
  observePlaying(seconds: number, durationSeconds: number): void
  reportState(event: 'playing' | 'paused' | 'stopped', seconds: number): void
  finishPlay(seconds: number, durationSeconds: number, reachedEnd: boolean): void
  clear(): void
}

export function createPlaybackReporter(now: () => number = Date.now): PlaybackReporter {
  let activeCopy: PlayableCopy | undefined
  let hasScrobbled = false
  let lastTimelineAt = 0
  let consecutiveFailures = 0

  function timelineIntervalMs(): number {
    if (consecutiveFailures >= 4) return BACKOFF_MAX_INTERVAL_MS
    if (consecutiveFailures >= 2) return BACKOFF_MEDIUM_INTERVAL_MS
    return BASE_TIMELINE_INTERVAL_MS
  }

  function sendReport(copy: PlayableCopy, event: 'playing' | 'paused' | 'stopped', seconds: number): void {
    const safeSeconds = Number.isFinite(seconds) ? Math.max(0, seconds) : 0
    void copy.report(event, safeSeconds).then(
      () => {
        if (activeCopy === copy) consecutiveFailures = 0
      },
      () => {
        if (activeCopy === copy) consecutiveFailures += 1
      },
    )
  }

  function scrobbleIfEligible(copy: PlayableCopy, seconds: number, durationSeconds: number): void {
    if (hasScrobbled) return
    if (!Number.isFinite(durationSeconds) || durationSeconds <= 0) return
    if (!Number.isFinite(seconds) || seconds / durationSeconds < SCROBBLE_COMPLETION_THRESHOLD) return
    hasScrobbled = true
    void copy.scrobble().catch(() => undefined)
  }

  return {
    beginPlay(copy, seconds) {
      activeCopy = copy
      hasScrobbled = false
      consecutiveFailures = 0
      lastTimelineAt = now()
      sendReport(copy, 'playing', seconds)
    },
    continuePlay(copy, event, seconds) {
      if (activeCopy) {
        activeCopy = copy
        this.reportState(event, seconds)
      } else if (event === 'playing') {
        this.beginPlay(copy, seconds)
      }
    },
    resetPlay(seconds) {
      if (!activeCopy) return
      hasScrobbled = false
      lastTimelineAt = now()
      sendReport(activeCopy, 'playing', seconds)
    },
    observePlaying(seconds, durationSeconds) {
      if (!activeCopy) return
      scrobbleIfEligible(activeCopy, seconds, durationSeconds)
      const currentNow = now()
      if (currentNow - lastTimelineAt >= timelineIntervalMs()) {
        lastTimelineAt = currentNow
        sendReport(activeCopy, 'playing', seconds)
      }
    },
    reportState(event, seconds) {
      if (!activeCopy) return
      if (event === 'playing') {
        lastTimelineAt = now()
      }
      sendReport(activeCopy, event, seconds)
    },
    finishPlay(seconds, durationSeconds, reachedEnd) {
      if (!activeCopy) return
      const copy = activeCopy
      if (reachedEnd) {
        scrobbleIfEligible(copy, Math.max(seconds, durationSeconds), durationSeconds)
      }
      activeCopy = undefined
      hasScrobbled = false
      consecutiveFailures = 0
      sendReport(copy, 'stopped', seconds)
    },
    clear() {
      activeCopy = undefined
      hasScrobbled = false
      consecutiveFailures = 0
    },
  }
}
