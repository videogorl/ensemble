import type { ArtworkRef, PlayerState, TrackRow } from '../contract'

const ARTWORK_SIZES = [96, 128, 192, 256, 384, 512] as const
const DEFAULT_SEEK_OFFSET_SECONDS = 10

export interface MediaSessionActions {
  play(): void
  pause(): void
  next(): void
  previous(): void
  seek(seconds: number): void
  stop(): void
  currentPosition(): number
}

export interface MediaSessionBridge {
  syncTrack(track: TrackRow | undefined): void
  syncPlayback(status: PlayerState['status'], positionSeconds: number, durationSeconds: number): void
  clear(): void
}

function getMediaSession(): MediaSession | undefined {
  if (typeof navigator === 'undefined') return undefined
  if (!('mediaSession' in navigator)) return undefined
  return navigator.mediaSession
}

function setHandler(
  session: MediaSession,
  action: MediaSessionAction,
  handler: MediaSessionActionHandler | null,
): void {
  try {
    session.setActionHandler(action, handler)
  } catch {
    return
  }
}

export function createMediaSessionBridge(
  artworkURL: (ref: ArtworkRef, pixels: number) => string | undefined,
  actions: MediaSessionActions,
): MediaSessionBridge {
  const session = getMediaSession()
  if (session) {
    setHandler(session, 'play', () => actions.play())
    setHandler(session, 'pause', () => actions.pause())
    setHandler(session, 'nexttrack', () => actions.next())
    setHandler(session, 'previoustrack', () => actions.previous())
    setHandler(session, 'seekto', details => {
      if (typeof details.seekTime === 'number' && Number.isFinite(details.seekTime)) {
        actions.seek(details.seekTime)
      }
    })
    setHandler(session, 'seekbackward', details => {
      const offset = typeof details.seekOffset === 'number' && details.seekOffset > 0
        ? details.seekOffset
        : DEFAULT_SEEK_OFFSET_SECONDS
      actions.seek(Math.max(0, actions.currentPosition() - offset))
    })
    setHandler(session, 'seekforward', details => {
      const offset = typeof details.seekOffset === 'number' && details.seekOffset > 0
        ? details.seekOffset
        : DEFAULT_SEEK_OFFSET_SECONDS
      actions.seek(actions.currentPosition() + offset)
    })
    setHandler(session, 'stop', () => actions.stop())
  }

  function updatePositionState(positionSeconds: number, durationSeconds: number): void {
    if (!session || typeof session.setPositionState !== 'function') return
    if (!Number.isFinite(durationSeconds) || durationSeconds <= 0) {
      try {
        session.setPositionState()
      } catch {
        return
      }
      return
    }
    const clampedPosition = Number.isFinite(positionSeconds)
      ? Math.min(Math.max(0, positionSeconds), durationSeconds)
      : 0
    try {
      session.setPositionState({
        duration: durationSeconds,
        playbackRate: 1,
        position: clampedPosition,
      })
    } catch {
      return
    }
  }

  let missingArtwork: TrackRow | undefined

  return {
    syncTrack(track) {
      missingArtwork = undefined
      if (!session || typeof MediaMetadata === 'undefined') return
      if (!track) {
        session.metadata = null
        return
      }
      const artwork: MediaImage[] = []
      if (track.artwork) {
        for (const size of ARTWORK_SIZES) {
          const src = artworkURL(track.artwork, size)
          if (src) {
            artwork.push({ src, sizes: `${size}x${size}` })
          }
        }
      }
      if (track.artwork && !artwork.length) missingArtwork = track
      session.metadata = new MediaMetadata({
        title: track.title,
        artist: track.artist ?? '',
        album: track.album ?? '',
        artwork,
      })
    },
    syncPlayback(status, positionSeconds, durationSeconds) {
      if (!session) return
      if (missingArtwork) this.syncTrack(missingArtwork)
      if (status === 'playing') {
        session.playbackState = 'playing'
        updatePositionState(positionSeconds, durationSeconds)
      } else if (status === 'paused' || status === 'loading') {
        session.playbackState = 'paused'
        updatePositionState(positionSeconds, durationSeconds)
      } else {
        session.playbackState = 'none'
        updatePositionState(0, 0)
      }
    },
    clear() {
      if (!session) return
      session.metadata = null
      session.playbackState = 'none'
      updatePositionState(0, 0)
    },
  }
}
