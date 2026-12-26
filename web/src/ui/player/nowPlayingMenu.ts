import Airplay from 'lucide-svelte/icons/airplay'
import Link from 'lucide-svelte/icons/link'
import Share from 'lucide-svelte/icons/share'
import type { TrackRow } from '../../lib/contract'
import type { useApp } from '../state/app.svelte'

function ensembleLink(track: TrackRow) {
  const url = new URL('/media/v1/song/' + encodeURIComponent(track.title), 'https://ensemble.videogorl.me')
  if (track.artist) url.searchParams.set('artist', track.artist)
  if (track.album) url.searchParams.set('album', track.album)
  if (track.durationSeconds > 0) url.searchParams.set('duration', String(Math.round(track.durationSeconds)))
  url.searchParams.set('track', String(track.trackNumber))
  if (track.discNumber > 1) url.searchParams.set('disc', String(track.discNumber))
  return url.href
}

export function nowPlayingMenu(app: ReturnType<typeof useApp>, track: TrackRow, transport = false) {
  const { player } = app.services
  const share = async (data: ShareData, copied: string) => {
    try {
      if (typeof navigator.share === 'function' && navigator.canShare?.(data) !== false) await navigator.share(data)
      else {
        await navigator.clipboard.writeText(data.url ?? data.text ?? '')
        app.overlays.show(copied)
      }
    } catch (error) {
      if (!(error instanceof DOMException && error.name === 'AbortError')) app.overlays.show('Couldn’t share this song.')
    }
  }
  return [
    ...app.trackMenu(track, { play: false, transport, nowPlaying: true }),
    player.showPlaybackTargets ? [{ label: 'AirPlay…', icon: Airplay, run: player.showPlaybackTargets }] : [],
    [
      { label: 'Share Ensemble Link…', icon: Link, run: () => void share({ title: track.title, url: ensembleLink(track) }, 'Ensemble link copied') },
      {
        label: 'Share Song Details…', icon: Share, run: () => void share({
          title: track.title, text: [track.title, track.artist, track.album].filter(Boolean).join(' · '),
        }, 'Song details copied'),
      },
    ],
  ]
}
