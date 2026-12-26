import type { QueueEntry, RepeatMode, TrackRow } from '../contract'

export function firstFutureAutoplay(entries: readonly QueueEntry[], current: number) {
  const index = entries.findIndex((entry, index) => index > current && entry.source === 'autoplay')
  return index < 0 ? entries.length : index
}

function insertBeforeAutoplay(entries: QueueEntry[], current: number, added: QueueEntry[]) {
  const index = firstFutureAutoplay(entries, current)
  return [...entries.slice(0, index), ...added, ...entries.slice(index)]
}

export const PREVIOUS_RESTART_SECONDS = 3

export interface QueueState {
  readonly entries: QueueEntry[]
  readonly index: number
  readonly repeat: RepeatMode
  readonly shuffled: boolean
  readonly originalOrder: QueueEntry[]
}

export type IDGenerator = () => string
export type RandomSource = () => number
export type OrderTracks = (entries: QueueEntry[], random: RandomSource, lead?: QueueEntry) => QueueEntry[]

export function emptyQueueState(repeat: RepeatMode = 'off', shuffled = false): QueueState {
  return {
    entries: [],
    index: -1,
    repeat,
    shuffled,
    originalOrder: [],
  }
}

export function currentEntry(state: QueueState): QueueEntry | undefined {
  if (state.index < 0 || state.index >= state.entries.length) return undefined
  return state.entries[state.index]
}

function clampIndex(index: number, length: number): number {
  if (length <= 0) return -1
  return Math.min(Math.max(0, Math.trunc(index)), length - 1)
}

function fisherYates<T>(items: readonly T[], random: RandomSource): T[] {
  const result = [...items]
  for (let i = result.length - 1; i > 0; i--) {
    const j = Math.floor(random() * (i + 1))
    const temp = result[i]
    result[i] = result[j]
    result[j] = temp
  }
  return result
}

function makeEntries(tracks: readonly TrackRow[], nextID: IDGenerator): QueueEntry[] {
  return tracks.map(track => ({ entryID: nextID(), track }))
}

export function replaceQueue(
  state: QueueState,
  tracks: readonly TrackRow[],
  options: { startAt?: number; shuffle?: boolean } | undefined,
  nextID: IDGenerator,
  random: RandomSource = Math.random,
  order: OrderTracks = fisherYates,
): QueueState {
  const shuffled = options?.shuffle ?? state.shuffled
  if (tracks.length === 0) {
    return emptyQueueState(state.repeat, shuffled)
  }

  const originalOrder = makeEntries(tracks, nextID)
  if (!shuffled) {
    return {
      entries: originalOrder,
      index: clampIndex(options?.startAt ?? 0, originalOrder.length),
      repeat: state.repeat,
      shuffled: false,
      originalOrder,
    }
  }

  if (options?.startAt !== undefined) {
    const chosenIndex = clampIndex(options.startAt, originalOrder.length)
    const chosen = originalOrder[chosenIndex]
    const remaining = originalOrder.filter((_, idx) => idx !== chosenIndex)
    return {
      entries: [chosen, ...order(remaining, random, chosen)],
      index: 0,
      repeat: state.repeat,
      shuffled: true,
      originalOrder,
    }
  }

  return {
    entries: order(originalOrder, random),
    index: 0,
    repeat: state.repeat,
    shuffled: true,
    originalOrder,
  }
}

export function insertNext(
  state: QueueState,
  tracks: readonly TrackRow[],
  nextID: IDGenerator,
): QueueState {
  if (tracks.length === 0) return state
  const added = tracks.map(track => ({ entryID: nextID(), track, source: 'upNext' as const }))

  if (state.entries.length === 0) {
    return {
      ...state,
      entries: added,
      index: 0,
      originalOrder: added,
    }
  }

  const firstUpcoming = state.index + 1
  const lastUpNext = state.entries.findLastIndex((entry, index) => index >= firstUpcoming && entry.source === 'upNext')
  const insertAt = Math.max(firstUpcoming, lastUpNext + 1)
  const entries = [
    ...state.entries.slice(0, insertAt),
    ...added,
    ...state.entries.slice(insertAt),
  ]

  let originalOrder = entries
  if (state.shuffled) {
    const activeID = currentEntry(state)?.entryID
    const originalIndex = activeID
      ? state.originalOrder.findIndex(entry => entry.entryID === activeID)
      : -1
    const originalInsertAt = originalIndex >= 0 ? originalIndex + 1 : state.originalOrder.length
    originalOrder = [
      ...state.originalOrder.slice(0, originalInsertAt),
      ...added,
      ...state.originalOrder.slice(originalInsertAt),
    ]
  }

  return {
    ...state,
    entries,
    originalOrder,
  }
}

export function appendLast(
  state: QueueState,
  tracks: readonly TrackRow[],
  nextID: IDGenerator,
): QueueState {
  if (tracks.length === 0) return state
  const added = makeEntries(tracks, nextID)

  if (state.entries.length === 0) {
    return {
      ...state,
      entries: added,
      index: 0,
      originalOrder: added,
    }
  }

  const entries = insertBeforeAutoplay(state.entries, state.index, added)
  const originalIndex = state.originalOrder.indexOf(currentEntry(state)!)
  const originalOrder = state.shuffled ? insertBeforeAutoplay(state.originalOrder, originalIndex, added) : entries
  return {
    ...state,
    entries,
    originalOrder,
  }
}

export function moveEntry(state: QueueState, entryID: string, toIndex: number): QueueState {
  const fromIndex = state.entries.findIndex(entry => entry.entryID === entryID)
  if (fromIndex < 0) return state
  const boundary = firstFutureAutoplay(state.entries, state.index)
  if (state.entries[fromIndex].source === 'autoplay' && fromIndex > state.index) return state
  const targetIndex = clampIndex(Math.min(toIndex, boundary - 1), state.entries.length)
  if (targetIndex === fromIndex) return state

  const entries = [...state.entries]
  const [moved] = entries.splice(fromIndex, 1)
  entries.splice(targetIndex, 0, moved)

  let index = state.index
  if (state.index === fromIndex) {
    index = targetIndex
  } else if (fromIndex < state.index && targetIndex >= state.index) {
    index = state.index - 1
  } else if (fromIndex > state.index && targetIndex <= state.index) {
    index = state.index + 1
  }

  return {
    ...state,
    entries,
    index,
    originalOrder: state.shuffled ? carryMove(state.originalOrder, entries, targetIndex) : entries,
  }
}

function carryMove(original: QueueEntry[], entries: QueueEntry[], index: number) {
  const moved = entries[index]
  const reordered = original.filter(entry => entry !== moved)
  const before = reordered.indexOf(entries[index - 1])
  const after = reordered.indexOf(entries[index + 1])
  const target = before >= 0 ? before + 1 : after >= 0 ? after : original.indexOf(moved)
  reordered.splice(Math.max(0, target), 0, moved)
  return reordered
}

export function removeEntry(
  state: QueueState,
  entryID: string,
): { state: QueueState; removedCurrent: boolean; changed: boolean } {
  const removeIndex = state.entries.findIndex(entry => entry.entryID === entryID)
  if (removeIndex < 0) {
    return { state, removedCurrent: false, changed: false }
  }

  const entries = state.entries.filter((_, idx) => idx !== removeIndex)
  const originalOrder = state.shuffled
    ? state.originalOrder.filter(entry => entry.entryID !== entryID)
    : entries
  const removedCurrent = removeIndex === state.index

  let index: number
  if (entries.length === 0) {
    index = -1
  } else if (removeIndex < state.index) {
    index = state.index - 1
  } else if (removedCurrent) {
    index = Math.min(removeIndex, entries.length - 1)
  } else {
    index = state.index
  }

  return {
    state: {
      ...state,
      entries,
      index,
      originalOrder,
    },
    removedCurrent,
    changed: true,
  }
}

export function filterQueue(state: QueueState, keep: (entry: QueueEntry) => boolean): QueueState {
  const entries = state.entries.filter(keep)
  if (entries.length === state.entries.length) return state
  const index = clampIndex(state.entries.slice(0, state.index).filter(keep).length, entries.length)
  return { ...state, entries, index, originalOrder: state.originalOrder.filter(keep) }
}

export function clearUpcomingEntries(state: QueueState): QueueState {
  if (state.entries.length === 0 || state.index < 0 || state.index >= state.entries.length - 1) {
    return state
  }

  const droppedIDs = new Set(state.entries.slice(state.index + 1).map(entry => entry.entryID))
  const entries = state.entries.slice(0, state.index + 1)
  const originalOrder = state.shuffled
    ? state.originalOrder.filter(entry => !droppedIDs.has(entry.entryID))
    : entries

  return {
    ...state,
    entries,
    originalOrder,
  }
}

export function jumpToEntry(
  state: QueueState,
  entryID: string,
): { state: QueueState; found: boolean } {
  const targetIndex = state.entries.findIndex(entry => entry.entryID === entryID)
  if (targetIndex < 0) return { state, found: false }
  return {
    state: {
      ...state,
      index: targetIndex,
    },
    found: true,
  }
}

export function setRepeatMode(state: QueueState, repeat: RepeatMode): QueueState {
  if (state.repeat === repeat) return state
  return { ...state, repeat }
}

export function setShuffleMode(
  state: QueueState,
  shuffled: boolean,
  random: RandomSource = Math.random,
  order: OrderTracks = fisherYates,
): QueueState {
  if (state.shuffled === shuffled) return state
  if (state.entries.length === 0) {
    return { ...state, shuffled }
  }

  if (shuffled) {
    const originalOrder = state.entries
    const active = currentEntry(state)
    if (!active) {
      return {
        ...state,
        entries: order(originalOrder, random),
        index: 0,
        shuffled: true,
        originalOrder,
      }
    }
    const past = originalOrder.slice(0, state.index + 1)
    const future = originalOrder.slice(state.index + 1)
    const next = future.filter(entry => entry.source === 'upNext')
    const rest = future.filter(entry => entry.source === undefined)
    const autoplay = future.filter(entry => entry.source === 'autoplay')
    return {
      ...state,
      entries: [...past, ...next, ...order(rest, random, next.at(-1) ?? active), ...autoplay],
      shuffled: true,
      originalOrder,
    }
  }

  const activeID = currentEntry(state)?.entryID
  const entries = state.originalOrder.length > 0 ? state.originalOrder : state.entries
  const restoredIndex = activeID
    ? entries.findIndex(entry => entry.entryID === activeID)
    : -1

  return {
    ...state,
    entries,
    index: restoredIndex >= 0 ? restoredIndex : clampIndex(state.index, entries.length),
    shuffled: false,
    originalOrder: entries,
  }
}

export function advanceIndex(
  state: QueueState,
  reason: 'ended' | 'manual' | 'skip',
): { state: QueueState; action: 'play' | 'restart' | 'stop' } {
  if (state.entries.length === 0) {
    return { state, action: 'stop' }
  }
  if (reason === 'ended' && state.repeat === 'one') {
    return { state, action: 'restart' }
  }
  if (state.index + 1 < state.entries.length) {
    return {
      state: { ...state, index: state.index + 1 },
      action: 'play',
    }
  }
  if (state.repeat === 'all' || (state.repeat === 'one' && reason === 'manual')) {
    if (reason === 'skip' && state.entries.length === 1) {
      return { state, action: 'stop' }
    }
    return {
      state: { ...state, index: 0 },
      action: 'play',
    }
  }
  return { state, action: 'stop' }
}

export function retreatIndex(
  state: QueueState,
  positionSeconds: number,
): { state: QueueState; action: 'play' | 'restart' | 'none' } {
  if (state.entries.length === 0) {
    return { state, action: 'none' }
  }
  if (positionSeconds > PREVIOUS_RESTART_SECONDS) {
    return { state, action: 'restart' }
  }
  if (state.index > 0) {
    return {
      state: { ...state, index: state.index - 1 },
      action: 'play',
    }
  }
  return { state, action: 'restart' }
}

export function peekNextEntry(state: QueueState): QueueEntry | undefined {
  if (state.entries.length === 0 || state.repeat === 'one') return undefined
  if (state.index + 1 < state.entries.length) {
    return state.entries[state.index + 1]
  }
  if (state.repeat === 'all' && state.entries.length > 1) {
    return state.entries[0]
  }
  return undefined
}

export function restoreQueueState(snapshot: {
  entries: QueueEntry[]
  index: number
  repeat: RepeatMode
  shuffled: boolean
  originalOrder?: QueueEntry[]
}): QueueState {
  if (snapshot.entries.length === 0) {
    return emptyQueueState(snapshot.repeat, snapshot.shuffled)
  }

  const entryIDs = new Set(snapshot.entries.map(entry => entry.entryID))
  const validOriginal =
    snapshot.originalOrder
    && snapshot.originalOrder.length === snapshot.entries.length
    && snapshot.originalOrder.every(entry => entryIDs.has(entry.entryID))

  return {
    entries: snapshot.entries,
    index: clampIndex(snapshot.index, snapshot.entries.length),
    repeat: snapshot.repeat,
    shuffled: snapshot.shuffled,
    originalOrder: validOriginal ? snapshot.originalOrder! : snapshot.entries,
  }
}
