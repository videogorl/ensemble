import type { PlayOptions, Player, PlayerState, QueueEntry, RepeatMode, TrackRow } from '../contract'
import { appendAutoplay, autoplaySeed, pruneAutoplay } from '../player/autoplay'
import { firstFutureAutoplay, type QueueState } from '../player/queue'
import { smartOrder } from '../player/smartShuffle'
import { Store } from './store'

const tickMilliseconds = 250
const idle: PlayerState = {
  autoplay: false, streamingQuality: 'high', smartShuffle: false, queue: [], hasUserQueueEdits: false, index: -1, status: 'idle', durationSeconds: 0, repeat: 'off', shuffled: false, volume: 0.8,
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

  constructor(private readonly station: (id: string) => Promise<TrackRow[]>) {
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
    this.#update({ index, streamTrack: entry.track, durationSeconds, status: 'loading', problem: undefined })
    setTimeout(() => {
      if (this.state.status === 'loading' && this.state.queue[this.state.index] === entry) this.#resume()
    }, 250)
  }

  #resume() {
    clearInterval(this.#timer)
    this.#update({ status: 'playing' })
    void this.#refreshAutoplay()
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

  prepare() {}

  play(tracks: TrackRow[], options: PlayOptions = {}) {
    if (!tracks.length) {
      clearInterval(this.#timer)
      this.position.set(0)
      return this.set({ ...idle, autoplay: this.state.autoplay, streamingQuality: this.state.streamingQuality, smartShuffle: this.state.smartShuffle, volume: this.state.volume })
    }
    const ordered = enqueue(tracks)
    this.#unshuffled = options.shuffle ? ordered : undefined
    const chosen = options.startAt === undefined ? undefined : ordered[options.startAt]
    const queue = !options.shuffle ? ordered : chosen
      ? [chosen, ...this.#order(ordered.filter(entry => entry !== chosen), chosen)]
      : this.#order(ordered)
    this.#update({ autoplay: options.autoplay ?? this.state.autoplay, autoplayNotice: undefined, hasUserQueueEdits: false,
      queue, shuffled: options.shuffle ?? false })
    this.#start(options.shuffle ? 0 : options.startAt ?? 0)
  }

  playNext(tracks: TrackRow[]) {
    if (!tracks.length) return
    if (!this.state.queue[this.state.index]) return this.play(tracks)
    this.#update({ hasUserQueueEdits: true, queue: this.state.queue.toSpliced(this.state.index + 1, 0, ...enqueue(tracks)) })
  }

  playLast(tracks: TrackRow[]) {
    if (!tracks.length) return
    if (!this.state.queue[this.state.index]) return this.play(tracks)
    const { queue, index } = this.state
    this.#update({ hasUserQueueEdits: true, queue: queue.toSpliced(firstFutureAutoplay(queue, index), 0, ...enqueue(tracks)) })
  }

  toggle() {
    if (this.state.status === 'playing') this.#pause()
    else if (this.state.status === 'paused') this.#resume()
    else if (this.state.status === 'failed') this.#start(this.state.index)
  }

  next() {
    const following = this.state.index + 1
    this.#start(following < this.state.queue.length ? following : this.state.repeat !== 'off' ? 0 : -1)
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
    if (from < 0 || from === toIndex || toIndex >= firstFutureAutoplay(this.state.queue, this.state.index)) return
    this.#rearrange(this.state.queue.toSpliced(from, 1).toSpliced(toIndex, 0, this.state.queue[from]), true)
  }

  remove(entryID: string) {
    const queue = this.state.queue.filter((entry) => entry.entryID !== entryID)
    if (queue.length !== this.state.queue.length) this.#rearrange(queue, true)
  }

  clearUpcoming() {
    this.#update({ hasUserQueueEdits: false, queue: this.state.queue.slice(0, this.state.index + 1) })
  }

  #queue(): QueueState {
    const { queue, index, repeat, shuffled } = this.state
    return { entries: queue, index, repeat, shuffled, originalOrder: queue }
  }

  async #refreshAutoplay() {
    const seed = autoplaySeed(this.#queue())
    if (!seed || !this.state.autoplay || this.state.repeat !== 'off') return
    try {
      const tracks = await this.station(seed.track.id)
      if (!this.state.autoplay || seed !== autoplaySeed(this.#queue())) return
      this.#update({ queue: appendAutoplay(this.#queue(), tracks, () => crypto.randomUUID()).entries })
    } catch {
      if (this.state.autoplay && seed === autoplaySeed(this.#queue())) this.#update({ autoplayNotice: 'Couldn’t load Autoplay from Plex.' })
    }
  }

  setStreamingQuality(streamingQuality: PlayerState['streamingQuality']) {
    this.#update({ streamingQuality })
  }

  setAutoplay(autoplay: boolean) {
    const queue = pruneAutoplay(this.#queue(), autoplay)
    this.#update({ autoplay, queue: queue.entries, index: queue.index, autoplayNotice: undefined })
    if (autoplay) void this.#refreshAutoplay()
  }

  setRepeat(repeat: RepeatMode) {
    this.#update({ repeat })
    if (repeat === 'off') void this.#refreshAutoplay()
  }

  #order(entries: QueueEntry[], lead?: QueueEntry) {
    return this.state.smartShuffle ? smartOrder()(entries, Math.random, lead) : shuffle(entries)
  }

  setSmartShuffle(smartShuffle: boolean) {
    this.#update({ smartShuffle })
  }

  setShuffled(shuffled: boolean) {
    const { queue, index } = this.state
    if (shuffled) {
      this.#unshuffled = queue
      this.#update({ shuffled, queue: [...queue.slice(0, index + 1), ...this.#order(queue.slice(index + 1).filter(entry => entry.source !== 'autoplay'), queue[index]), ...queue.slice(index + 1).filter(entry => entry.source === 'autoplay')] })
    } else {
      const originals = this.#unshuffled?.filter(entry => queue.includes(entry))
      this.#rearrange(originals ? [...originals, ...queue.filter(entry => !originals.includes(entry))] : queue)
      this.#update({ shuffled })
    }
  }

  setVolume(volume: number) {
    this.#update({ volume })
  }
}
