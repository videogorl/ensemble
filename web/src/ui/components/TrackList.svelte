<script lang="ts">
  import type { TrackRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import Collection from './Collection.svelte'
  import TrackItem, { type TrackLayout } from './TrackItem.svelte'

  interface Props {
    tracks: TrackRow[]
    label?: string
    entryIDs?: string[]
    lead?: 'number' | 'artwork'
    layout?: TrackLayout
    familiarArtist?: string
    hidden?: boolean
    playlist?: { title: string; remove(entryID: string): void }
    onplay?: (index: number) => void
  }

  let {
    tracks,
    label = 'Songs',
    entryIDs,
    lead = 'artwork',
    layout = 'artist-album',
    familiarArtist,
    hidden = false,
    playlist,
    onplay,
  }: Props = $props()
  const app = useApp()

  function menu(track: TrackRow, index: number, play: () => void) {
    const entryID = entryIDs?.[index]
    const onremove =
      playlist && entryID ? { label: `Remove from “${playlist.title}”`, run: () => playlist.remove(entryID) } : undefined
    return app.trackMenu(track, { hidden, play, onremove })
  }
</script>

<Collection
  items={tracks}
  {label}
  key={(track, index) => entryIDs?.[index] ?? track.id}
  cellHeight={(width) => (width >= 720 ? (lead === 'number' ? 44 : 50) : 62)}
>
  {#snippet cell(track, index, tabindex)}
    {const play = () => (onplay ? onplay(index) : app.play(tracks, index))}
    <TrackItem {track} {tabindex} {lead} {layout} {familiarArtist} onplay={play} menu={() => menu(track, index, play)} />
  {/snippet}
</Collection>
