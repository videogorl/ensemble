import type { Player, PlayerState, QueueEntry, RepeatMode, TrackRow } from '../contract'
import { Store } from './store'

const tickMilliseconds = 250
const idle: PlayerState = {
  queue: [], hasUserQueueEdits: false, index: -1, status: 'idle', durationSeconds: 0, repeat: 'off', shuffled: false, volume: 0.8,
}

const enqueue = (tracks: TrackRow[]): QueueEntry[] => tracks.map((track) => ({ entryID: crypto.randomUUID(), track }))

function shuffle<Item>(items: Item[]) {
  const result = [...items]
  for (let index = result.length - 1; index > 0; index--) {
    const other = Math.floor(Math.random() * (index + 1))
    ;[result[index], result[other]] = [result[other], result[index]]
  }
  return result
}

export class SamplePlayer extends Store<PlayerState> implements Player {
  readonly position = new Store(0)
  #timer?: ReturnType<typeof setInterval>
  #unshuffled?: QueueEntry[]

  constructor() {
    super(idle)
  }

  #update(change: Partial<PlayerState>) {
    this.set({ ...this.state, ...change })
  }

  #start(index: number) {
    clearInterval(this.#timer)
    this.position.set(0)
    const entry = this.state.queue[index]
    if (!entry) return this.#update({ status: 'paused' })
    const { durationSeconds, unplayableReason } = entry.track
    if (unplayableReason) return this.#update({ index, durationSeconds, status: 'failed', problem: unplayableReason })
    this.#update({ index, durationSeconds, status: 'loading', problem: undefined })
    setTimeout(() => {
      if (this.state.status === 'loading' && this.state.queue[this.state.index] === entry) this.#resume()
    }, 250)
  }

  #resume() {
    clearInterval(this.#timer)
    this.#update({ status: 'playing' })
    this.#timer = setInterval(() => {
      const position = this.position.state + tickMilliseconds / 1000
      if (position < this.state.durationSeconds) return this.position.set(position)
      if (this.state.repeat === 'one') return this.position.set(0)
      this.next()
    }, tickMilliseconds)
  }

  #pause() {
    clearInterval(this.#timer)
    this.#update({ status: 'paused' })
  }

  play(tracks: TrackRow[], options: { startAt?: number; shuffle?: boolean } = {}) {
    if (!tracks.length) {
      clearInterval(this.#timer)
      this.position.set(0)
      return this.set({ ...idle, volume: this.state.volume })
    }
    const ordered = enqueue(tracks)
    this.#unshuffled = options.shuffle ? ordered : undefined
    this.#update({ hasUserQueueEdits: false, queue: options.shuffle ? shuffle(ordered) : ordered, shuffled: options.shuffle ?? false })
    this.#start(options.startAt ?? 0)
  }

  playNext(tracks: TrackRow[]) {
    if (!tracks.length) return
    if (!this.state.queue[this.state.index]) return this.play(tracks)
    this.#update({ hasUserQueueEdits: true, queue: this.state.queue.toSpliced(this.state.index + 1, 0, ...enqueue(tracks)) })
  }

  playLast(tracks: TrackRow[]) {
    if (!tracks.length) return
    if (!this.state.queue[this.state.index]) return this.play(tracks)
    this.#update({ hasUserQueueEdits: true, queue: [...this.state.queue, ...enqueue(tracks)] })
  }

  toggle() {
    if (this.state.status === 'playing') this.#pause()
    else if (this.state.status === 'paused') this.#resume()
    else if (this.state.status === 'failed') this.#start(this.state.index)
  }

  next() {
    const following = this.state.index + 1
    this.#start(following < this.state.queue.length ? following : this.state.repeat === 'all' ? 0 : -1)
  }

  previous() {
    if (this.position.state > 3 || this.state.index === 0) this.seek(0)
    else this.#start(this.state.index - 1)
  }

  seek(seconds: number) {
    this.position.set(Math.max(0, Math.min(seconds, this.state.durationSeconds)))
  }

  jump(entryID: string) {
    this.#start(this.state.queue.findIndex((entry) => entry.entryID === entryID))
  }

  #rearrange(queue: QueueEntry[], hasUserQueueEdits = this.state.hasUserQueueEdits) {
    const current = this.state.queue[this.state.index]
    this.#update({ queue, hasUserQueueEdits, index: queue.indexOf(current) })
  }

  move(entryID: string, toIndex: number) {
    const from = this.state.queue.findIndex((entry) => entry.entryID === entryID)
    if (from < 0 || from === toIndex) return
    this.#rearrange(this.state.queue.toSpliced(from, 1).toSpliced(toIndex, 0, this.state.queue[from]), true)
  }

  remove(entryID: string) {
    const queue = this.state.queue.filter((entry) => entry.entryID !== entryID)
    if (queue.length !== this.state.queue.length) this.#rearrange(queue, true)
  }

  clearUpcoming() {
    this.#update({ hasUserQueueEdits: false, queue: this.state.queue.slice(0, this.state.index + 1) })
  }

  setRepeat(repeat: RepeatMode) {
    this.#update({ repeat })
  }

  setShuffled(shuffled: boolean) {
    const { queue, index } = this.state
    if (shuffled) {
      this.#unshuffled = queue
      this.#update({ shuffled, queue: [...queue.slice(0, index + 1), ...shuffle(queue.slice(index + 1))] })
    } else {
      this.#rearrange(this.#unshuffled ?? queue)
      this.#update({ shuffled })
    }
  }

  setVolume(volume: number) {
    this.#update({ volume })
  }
}
