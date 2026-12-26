<script lang="ts">
  import type { Section } from '../state/sections'
  import type { MenuGroup } from '../state/overlays.svelte'
  import type { TrackRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import Collection from './Collection.svelte'
  import TrackItem, { type TrackLayout } from './TrackItem.svelte'

  interface Props {
    sections?: Section[]
    tracks: TrackRow[]
    label?: string
    entryIDs?: string[]
    lead?: 'number' | 'artwork'
    layout?: TrackLayout
    familiarArtist?: string
    hidden?: boolean
    playlist?: { title: string; remove(entryID: string): void; canRemove?(entryID: string): boolean; moves?(entryID: string): MenuGroup }
    queue?: { tracks: TrackRow[]; offset: number }
    playsAlone?: boolean
    autoplay?: boolean
  }

  let {
    sections,
    tracks,
    label = 'Songs',
    entryIDs,
    lead = 'artwork',
    layout = 'artist-album',
    familiarArtist,
    hidden = false,
    playlist,
    queue = { tracks, offset: 0 },
    playsAlone = false,
    autoplay = false,
  }: Props = $props()
  const app = useApp()

  function play(index: number) {
    if (playsAlone) app.play([tracks[index]])
    else app.play(queue.tracks, queue.offset + index, { autoplay })
  }

  function menu(track: TrackRow, index: number) {
    const entryID = entryIDs?.[index]
    const onremove =
      playlist && entryID && (playlist.canRemove?.(entryID) ?? true) ? { label: `Remove from “${playlist.title}”`, run: () => playlist.remove(entryID) } : undefined
    const shuffleFromHere =
      playsAlone || queue.tracks.length < 2 ? undefined : () => app.play(queue.tracks, queue.offset + index, { shuffle: true, autoplay })
    return [
      ...app.trackMenu(track, { hidden, play: () => play(index), shuffleFromHere, onremove }),
      ...(entryID && playlist?.moves ? [playlist.moves(entryID)] : []),
    ]
  }
</script>

<Collection
  {sections}
  items={tracks}
  {label}
  key={(track, index) => entryIDs?.[index] ?? track.id}
  cellHeight={(width) => (width >= 720 ? (lead === 'number' ? 44 : 50) : 62)}
>
  {#snippet cell(track, index, tabindex)}
    <TrackItem {track} {tabindex} {lead} {layout} {familiarArtist} onplay={() => play(index)} menu={() => menu(track, index)} />
  {/snippet}
</Collection>
