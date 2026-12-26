import type { TrackRow } from '../contract'
import { trackRecordingID } from '../library/source'
import { currentEntry, filterQueue, type IDGenerator, type QueueState } from './queue'

const defaultLookahead = 5
const historyLimit = 50

export function autoplaySeed(state: QueueState) {
  return state.entries.findLast(entry => entry.source === undefined) ?? currentEntry(state)
}

export function autoplaySlots(state: QueueState, limit = defaultLookahead) {
  const future = state.entries.slice(state.index + 1)
  return Math.max(0, limit - future.filter(entry => entry.source !== 'upNext').length)
}

export function appendAutoplay(state: QueueState, tracks: TrackRow[], nextID: IDGenerator, limit?: number): QueueState {
  const seen = new Set(state.entries.map(entry => trackRecordingID(entry.track.id)))
  const added = []
  const slots = autoplaySlots(state, limit)
  for (const track of tracks) {
    if (added.length === slots) break
    const recording = trackRecordingID(track.id)
    if (seen.has(recording) || track.unplayableReason || track.rating === 'disliked') continue
    seen.add(recording)
    added.push({ entryID: nextID(), track, source: 'autoplay' as const })
  }
  if (!added.length) return state
  return { ...state, entries: [...state.entries, ...added], originalOrder: [...state.originalOrder, ...added] }
}

export function pruneAutoplay(state: QueueState, enabled: boolean, limit = defaultLookahead): QueueState {
  const current = currentEntry(state)
  if (!enabled) return filterQueue(state, entry => entry.source !== 'autoplay' || entry === current)
  const history = state.entries.slice(0, state.index).filter(entry => entry.source === 'autoplay')
  const expired = new Set(history.slice(0, Math.max(0, history.length - historyLimit)))
  const queued = new Set(state.entries.filter(entry => entry.source !== 'autoplay').map(entry => trackRecordingID(entry.track.id)))
  let upcoming = 0
  for (const entry of state.entries.slice(state.index + 1)) {
    if (entry.source !== 'autoplay') continue
    const recording = trackRecordingID(entry.track.id)
    if (queued.has(recording) || upcoming >= limit) {
      expired.add(entry)
    } else {
      queued.add(recording)
      upcoming += 1
    }
  }
  return expired.size ? filterQueue(state, entry => !expired.has(entry)) : state
}
