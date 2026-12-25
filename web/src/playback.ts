import type Hls from 'hls.js'
import type { Playable } from './plex'

export type Mode = 'direct' | 'hls'

let hls: Hls | undefined

function stop(audio: HTMLAudioElement) {
  hls?.destroy()
  hls = undefined
  audio.pause()
  audio.removeAttribute('src')
  audio.load()
}

export async function play(audio: HTMLAudioElement, song: Playable, mode: Mode) {
  const start = performance.now()
  stop(audio)
  const url = song.stream(mode)
  const safari = navigator.vendor === 'Apple Computer, Inc.'
    && /Version\/[^ ]+.*Safari\//.test(navigator.userAgent)
    && !/CriOS|FxiOS|EdgiOS/.test(navigator.userAgent)
  const nativeHLS = mode === 'hls' && safari && audio.canPlayType('application/vnd.apple.mpegurl') !== ''
  const hlsJS = mode === 'hls' && !nativeHLS ? (await import('hls.js')).default : undefined
  if (hlsJS && !hlsJS.isSupported()) throw new Error('hls.js Media Source Extensions are unavailable')

  const handlers = new AbortController()
  const options = { signal: handlers.signal }
  let timeout: ReturnType<typeof setTimeout> | undefined
  try {
    await new Promise<void>((resolve, reject) => {
      timeout = setTimeout(() => reject(new Error('Audio did not advance within 25 seconds')), 25_000)
      audio.addEventListener('error', () => {
        if (audio.error) reject(new Error(`MediaError ${audio.error.code}: ${audio.error.message}`))
      }, options)
      audio.addEventListener('timeupdate', () => {
        if (audio.currentTime >= 0.25) resolve()
      }, options)
      if (hlsJS) {
        const token = url.searchParams.get('X-Plex-Token') ?? ''
        url.searchParams.delete('X-Plex-Token')
        hls = new hlsJS({
          xhrSetup(xhr, href) {
            if (new URL(href, url).origin === url.origin) {
              if (!xhr.readyState) xhr.open('GET', href)
              xhr.setRequestHeader('X-Plex-Token', token)
            }
          },
        })
        hls.on(hlsJS.Events.ERROR, (_event, data) => {
          if (data.fatal) reject(new Error(`${data.type}: ${data.details}${data.error?.message ? ': ' + data.error.message : ''}`))
        })
        hls.loadSource(url.href)
        hls.attachMedia(audio)
      } else {
        audio.src = url.href
      }
      void audio.play().catch(reject)
    })
    return {
      ms: performance.now() - start,
      engine: hlsJS ? 'hls.js' : nativeHLS ? 'native HLS' : 'direct <audio>',
    }
  } catch (error) {
    stop(audio)
    throw error
  } finally {
    handlers.abort()
    clearTimeout(timeout)
  }
}
