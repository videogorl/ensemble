<script lang="ts">
  import type { ArtistRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'
  import Card from './Card.svelte'
  import CardGrid from './CardGrid.svelte'

  let { artists, hidden = false }: { artists: ArtistRow[]; hidden?: boolean } = $props()
  const app = useApp()
</script>

<CardGrid items={artists} label="Artists">
  {#snippet card(artist, tabindex)}
    <Card
      {tabindex}
      round
      href={paths.artist(artist.id)}
      title={artist.name}
      subtitle={count(artist.albumCount, 'album')}
      artwork={artist.artwork}
      menu={() => app.artistMenu(artist, { hidden })}
      onplay={() => app.playFrom(() => app.artistTracks(artist.id))}
    />
  {/snippet}
</CardGrid>
