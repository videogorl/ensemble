<script lang="ts">
  import type { PlaylistRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'
  import Card from './Card.svelte'
  import CardGrid from './CardGrid.svelte'

  let { playlists }: { playlists: PlaylistRow[] } = $props()
  const app = useApp()

  function subtitle(playlist: PlaylistRow) {
    if (playlist.kind !== 'shared') return count(playlist.trackCount, 'song')
    return playlist.otherOwnerName ? `Shared with ${playlist.otherOwnerName}` : 'Shared'
  }
</script>

<CardGrid items={playlists} label="Playlists">
  {#snippet card(playlist, tabindex)}
    <Card
      {tabindex}
      href={paths.playlist(playlist.id)}
      title={playlist.title}
      subtitle={subtitle(playlist)}
      shared={playlist.kind === 'shared'}
      artwork={playlist.artwork}
      menu={() => app.playlistMenu(playlist)}
      onplay={() => app.playFrom(() => app.playlistTracks(playlist.id))}
    />
  {/snippet}
</CardGrid>
