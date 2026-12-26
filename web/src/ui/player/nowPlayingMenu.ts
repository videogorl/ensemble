import Airplay from 'lucide-svelte/icons/airplay'
import SlidersHorizontal from 'lucide-svelte/icons/sliders-horizontal'
import type { TrackRow } from '../../lib/contract'
import type { useApp } from '../state/app.svelte'
import type { MenuGroup } from '../state/overlays.svelte'

export function nowPlayingMenu(app: ReturnType<typeof useApp>, track: TrackRow, transport = false): MenuGroup[] {
  const { player } = app.services
  return [
    [{
      action: 'customize', label: 'Customize…', icon: SlidersHorizontal,
      run: () => { app.overlays.customizingActions = true },
    }],
    ...app.trackMenu(track, { play: false, transport, nowPlaying: true }),
    player.showPlaybackTargets ? [{ action: 'airPlay', label: 'AirPlay…', icon: Airplay, run: player.showPlaybackTargets }] : [],
  ]
}
