import type Hls from 'hls.js'
import type { PlayableCopy } from './reporting'

const SILENT_WAV_DATA_URI =
  'data:audio/wav;base64,UklGRnwAAABXQVZFZm10IBAAAAABAAEARKwAAIhYAQACABAAZGF0YVgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'

const DEFAULT_STARTUP_TIMEOUT_MS = 20_000
const MEDIA_ERR_NETWORK = 2

export type HlsConstructor = typeof Hls

export type CandidateSource =
  | { kind: 'direct'; copy: PlayableCopy; url: string }
  | { kind: 'hls'; copy: PlayableCopy; url: string; nativeURL: string; headers: Record<string, string> }

export type StartResult =
  | { status: 'playing' | 'paused' | 'autoplayBlocked'; copy: PlayableCopy }
  | { status: 'cancelled' }
  | { status: 'failed'; offline: boolean }

export type EngineRuntimeEvent =
  | { type: 'ended' }
  | { type: 'playing' }
  | { type: 'paused' }
  | { type: 'duration'; durationSeconds: number }
  | { type: 'error'; network: boolean }

export interface AudioElementLike {
  src: string
  volume: number
  currentTime: number
  readonly duration: number
  readonly paused: boolean
  readonly ended: boolean
  readonly readyState: number
  readonly error: { readonly code: number } | null
  canPlayType(type: string): string
  play(): Promise<void>
  pause(): void
  load(): void
  removeAttribute(name: string): void
  addEventListener(
    type: string,
    listener: EventListenerOrEventListenerObject,
    options?: boolean | AddEventListenerOptions,
  ): void
}

export interface AudioEngineOptions {
  audio?: AudioElementLike
  loadHls?: () => Promise<HlsConstructor>
  isSafari?: () => boolean
  isOnline?: () => boolean
  startupTimeoutMs?: number
}

export interface AudioEngine {
  showPlaybackTargets?: () => void
  readonly currentTime: number
  readonly duration: number
  readonly directURL?: string
  setVolume(volume: number): void
  primeForAutoplay(): void
  hasActiveSource(): boolean
  resume(): Promise<'playing' | 'autoplayBlocked' | 'failed'>
  pause(): void
  seek(seconds: number): void
  stop(): void
  playCandidates(
    copies: readonly PlayableCopy[],
    startPositionSeconds: number,
    isCancelled: () => boolean,
    onEvent: (event: EngineRuntimeEvent) => void,
    options?: { paused?: boolean; canPlay?: (copy: PlayableCopy) => boolean },
  ): Promise<StartResult>
}

function defaultIsSafari(): boolean {
  if (typeof navigator === 'undefined') return false
  return navigator.vendor === 'Apple Computer, Inc.'
    && /Version\/[^ ]+.*Safari\//.test(navigator.userAgent)
    && !/CriOS|FxiOS|EdgiOS/.test(navigator.userAgent)
}

function defaultIsOnline(): boolean {
  if (typeof navigator === 'undefined' || typeof navigator.onLine !== 'boolean') return true
  return navigator.onLine
}

async function defaultLoadHls(): Promise<HlsConstructor> {
  return (await import('hls.js')).default
}

export function preloadHls(): void {
  if (!defaultIsSafari()) void defaultLoadHls().catch(() => {})
}

function createBrowserAudioElement(): AudioElementLike {
  const element = document.createElement('audio')
  element.preload = 'auto'
  element.setAttribute('x-webkit-airplay', 'allow')
  return element
}

function resolveOrigin(href: string, baseHref?: string): string | undefined {
  try {
    const fallback = typeof globalThis.location?.href === 'string'
      ? globalThis.location.href
      : 'http://localhost/'
    const base = baseHref ? new URL(baseHref, fallback) : new URL(fallback)
    return new URL(href, base).origin
  } catch {
    return undefined
  }
}

export function buildCandidateSources(
  copies: readonly PlayableCopy[],
  audio: Pick<AudioElementLike, 'canPlayType'>,
): CandidateSource[] {
  const candidates: CandidateSource[] = []
  for (const copy of copies) {
    if (copy.direct?.url) {
      const contentType = copy.direct.contentType
      if (!contentType || audio.canPlayType(contentType) !== '') {
        candidates.push({ kind: 'direct', copy, url: copy.direct.url })
      }
    }
    if (copy.hls?.url) {
      candidates.push({
        kind: 'hls',
        copy,
        url: copy.hls.url,
        nativeURL: copy.hls.nativeURL,
        headers: copy.hls.headers,
      })
    }
  }
  return candidates
}

function isNamedError(error: unknown, name: string): boolean {
  return typeof error === 'object' && error !== null && (error as { name?: unknown }).name === name
}

export function createAudioEngine(options: AudioEngineOptions = {}): AudioEngine {
  const audio = options.audio ?? createBrowserAudioElement()
  const loadHls = options.loadHls ?? defaultLoadHls
  const isSafari = options.isSafari ?? defaultIsSafari
  const isOnline = options.isOnline ?? defaultIsOnline
  const startupTimeoutMs = options.startupTimeoutMs ?? DEFAULT_STARTUP_TIMEOUT_MS

  let hls: Hls | undefined
  let runtimeAbort: AbortController | undefined
  let startupAbort: AbortController | undefined
  let mediaGeneration = 0
  let unlocked = false
  let activeSource = false
  let directURL: string | undefined

  function clearListenersAndHls(): void {
    startupAbort?.abort()
    startupAbort = undefined
    runtimeAbort?.abort()
    runtimeAbort = undefined
    if (hls) {
      hls.destroy()
      hls = undefined
    }
    activeSource = false
    directURL = undefined
  }

  function detachMedia(): void {
    clearListenersAndHls()
    audio.pause()
    audio.removeAttribute('src')
    audio.load()
  }

  function attachRuntimeListeners(
    hlsInstance: Hls | undefined,
    hlsConstructor: HlsConstructor | undefined,
    onEvent: (event: EngineRuntimeEvent) => void,
  ): void {
    runtimeAbort?.abort()
    const controller = new AbortController()
    runtimeAbort = controller
    const listenerOptions = { signal: controller.signal }

    audio.addEventListener('ended', () => {
      onEvent({ type: 'ended' })
    }, listenerOptions)

    audio.addEventListener('durationchange', () => {
      if (Number.isFinite(audio.duration) && audio.duration > 0) {
        onEvent({ type: 'duration', durationSeconds: audio.duration })
      }
    }, listenerOptions)

    audio.addEventListener('playing', () => {
      unlocked = true
      onEvent({ type: 'playing' })
    }, listenerOptions)

    audio.addEventListener('pause', () => {
      if (!audio.ended) {
        onEvent({ type: 'paused' })
      }
    }, listenerOptions)

    audio.addEventListener('error', () => {
      const code = audio.error?.code
      onEvent({ type: 'error', network: code === MEDIA_ERR_NETWORK || !isOnline() })
    }, listenerOptions)

    if (hlsInstance && hlsConstructor) {
      let retriedNetwork = false
      let retriedMedia = false
      hlsInstance.on(hlsConstructor.Events.ERROR, (_event, data) => {
        if (controller.signal.aborted || !data.fatal) return
        if (data.type === hlsConstructor.ErrorTypes.NETWORK_ERROR && !retriedNetwork && isOnline()) {
          retriedNetwork = true
          hlsInstance.startLoad()
          return
        }
        if (data.type === hlsConstructor.ErrorTypes.MEDIA_ERROR && !retriedMedia) {
          retriedMedia = true
          hlsInstance.recoverMediaError()
          return
        }
        const isNetwork = data.type === hlsConstructor.ErrorTypes.NETWORK_ERROR || !isOnline()
        onEvent({ type: 'error', network: isNetwork })
      })
    }
  }

  async function trySource(
    candidate: CandidateSource,
    useHlsJS: boolean,
    startPositionSeconds: number,
    ownsMedia: () => boolean,
    isCancelled: () => boolean,
    onEvent: (event: EngineRuntimeEvent) => void,
    paused: boolean,
  ): Promise<StartResult> {
    clearListenersAndHls()
    audio.pause()
    directURL = candidate.kind === 'direct' ? candidate.url : undefined

    let hlsConstructor: HlsConstructor | undefined
    if (useHlsJS) {
      try {
        hlsConstructor = await loadHls()
      } catch {
        return { status: 'failed', offline: !isOnline() }
      }
      if (isCancelled()) return { status: 'cancelled' }
      if (!hlsConstructor.isSupported()) {
        return { status: 'failed', offline: false }
      }
    }

    const controller = new AbortController()
    startupAbort = controller
    const listenerOptions = { signal: controller.signal }

    const result = await new Promise<StartResult>(resolve => {
      let settled = false
      const finish = (outcome: StartResult) => {
        if (settled) return
        settled = true
        clearTimeout(timeoutId)
        controller.abort()
        if (startupAbort === controller) startupAbort = undefined
        resolve(outcome)
      }

      const startAudioPlayback = () => {
        if (settled || isCancelled()) {
          finish({ status: 'cancelled' })
          return
        }
        if (paused) {
          finish({ status: 'paused', copy: candidate.copy })
          return
        }
        void audio.play().then(
          () => {
            if (settled) return
            if (isCancelled()) {
              finish({ status: 'cancelled' })
              return
            }
            unlocked = true
            finish({ status: 'playing', copy: candidate.copy })
          },
          error => {
            if (settled) return
            if (isCancelled()) {
              finish({ status: 'cancelled' })
              return
            }
            if (isNamedError(error, 'NotAllowedError')) {
              unlocked = false
              finish({ status: 'autoplayBlocked', copy: candidate.copy })
              return
            }
            finish({ status: 'failed', offline: !isOnline() })
          },
        )
      }

      const timeoutId = setTimeout(() => {
        finish({ status: 'failed', offline: !isOnline() })
      }, startupTimeoutMs)

      controller.signal.addEventListener('abort', () => {
        finish({ status: 'cancelled' })
      })

      audio.addEventListener('error', () => {
        if (isCancelled()) {
          finish({ status: 'cancelled' })
          return
        }
        finish({ status: 'failed', offline: !isOnline() })
      }, listenerOptions)

      if (useHlsJS && hlsConstructor && candidate.kind === 'hls') {
        const expectedOrigin = resolveOrigin(candidate.url)
        const headers = candidate.headers
        const instance = new hlsConstructor({
          startPosition: startPositionSeconds > 0 ? startPositionSeconds : -1,
          xhrSetup(xhr, href) {
            if (!expectedOrigin) return
            if (resolveOrigin(href, candidate.url) !== expectedOrigin) return
            if (!xhr.readyState) xhr.open('GET', href)
            for (const [name, value] of Object.entries(headers)) {
              xhr.setRequestHeader(name, value)
            }
          },
        })
        hls = instance
        instance.on(hlsConstructor.Events.ERROR, (_event, data) => {
          if (!data.fatal) return
          if (isCancelled()) {
            finish({ status: 'cancelled' })
            return
          }
          finish({ status: 'failed', offline: !isOnline() })
        })
        instance.on(hlsConstructor.Events.MANIFEST_PARSED, () => {
          startAudioPlayback()
        })
        instance.loadSource(candidate.url)
        instance.attachMedia(audio as HTMLMediaElement)
      } else {
        if (paused || startPositionSeconds > 0) {
          audio.addEventListener('loadedmetadata', () => {
            if (!isCancelled() && startPositionSeconds > 0) {
              const maxSeek = Number.isFinite(audio.duration) && audio.duration > 0
                ? Math.max(0, audio.duration - 0.1)
                : startPositionSeconds
              audio.currentTime = Math.min(startPositionSeconds, maxSeek)
            }
            if (paused) startAudioPlayback()
          }, { once: true, signal: controller.signal })
        }
        audio.src = candidate.kind === 'hls' ? candidate.nativeURL : candidate.url
        if (!paused) startAudioPlayback()
      }
    })

    if (!ownsMedia()) return { status: 'cancelled' }
    if (isCancelled()) {
      detachMedia()
      return { status: 'cancelled' }
    }

    if (result.status !== 'failed' && result.status !== 'cancelled') {
      activeSource = true
      attachRuntimeListeners(hls, hlsConstructor, onEvent)
      return result
    }

    detachMedia()
    return result
  }

  const targetPicker = (audio as AudioElementLike & { webkitShowPlaybackTargetPicker?: () => void }).webkitShowPlaybackTargetPicker
  return {
    showPlaybackTargets: typeof targetPicker === 'function' ? () => targetPicker.call(audio) : undefined,
    get currentTime() {
      return Number.isFinite(audio.currentTime) ? Math.max(0, audio.currentTime) : 0
    },
    get duration() {
      return Number.isFinite(audio.duration) && audio.duration > 0 ? audio.duration : 0
    },
    get directURL() { return directURL },
    setVolume(volume) {
      audio.volume = volume
    },
    primeForAutoplay() {
      if (unlocked) return
      mediaGeneration += 1
      clearListenersAndHls()
      audio.src = SILENT_WAV_DATA_URI
      audio.load()
      void audio.play().then(
        () => {
          unlocked = true
        },
        () => undefined,
      )
    },
    hasActiveSource() {
      return activeSource
    },
    async resume() {
      if (!activeSource) return 'failed'
      try {
        await audio.play()
        unlocked = true
        return 'playing'
      } catch (error) {
        if (isNamedError(error, 'NotAllowedError')) {
          unlocked = false
          return 'autoplayBlocked'
        }
        return 'failed'
      }
    },
    pause() {
      audio.pause()
    },
    seek(seconds) {
      if (!activeSource || !Number.isFinite(seconds)) return
      const clamped = Math.max(0, seconds)
      audio.currentTime = Number.isFinite(audio.duration) && audio.duration > 0
        ? Math.min(clamped, audio.duration)
        : clamped
    },
    stop() {
      mediaGeneration += 1
      detachMedia()
    },
    async playCandidates(copies, startPositionSeconds, wasCancelled, onEvent, { paused = false, canPlay } = {}) {
      if (wasCancelled()) return { status: 'cancelled' }
      const candidates = buildCandidateSources(copies, audio)
      if (candidates.length === 0) {
        return { status: 'failed', offline: !isOnline() }
      }

      const generation = ++mediaGeneration
      const ownsMedia = () => generation === mediaGeneration
      const isCancelled = () => !ownsMedia() || wasCancelled()
      const nativeHLS = isSafari() && audio.canPlayType('application/vnd.apple.mpegurl') !== ''
      let lastOffline = !isOnline()

      for (const candidate of candidates) {
        if (isCancelled()) return { status: 'cancelled' }
        const eligible = () => canPlay?.(candidate.copy) !== false
        if (!eligible()) continue

        const useHlsJS = candidate.kind === 'hls' && !nativeHLS
        const outcome = await trySource(candidate, useHlsJS, startPositionSeconds, ownsMedia,
          () => isCancelled() || !eligible(), onEvent, paused)
        if (isCancelled()) return { status: 'cancelled' }
        if (outcome.status === 'cancelled') continue
        if (outcome.status !== 'failed') return outcome
        lastOffline = outcome.offline
        if (lastOffline) return outcome
      }

      return { status: 'failed', offline: lastOffline }
    },
  }
}
