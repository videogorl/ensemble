<script lang="ts">
  import type { Section } from '../state/sections'
  import type { AlbumRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import Card from './Card.svelte'
  import CardGrid from './CardGrid.svelte'

  interface Props {
    sections?: Section[]
    albums: AlbumRow[]
    hidden?: boolean
    subtitle?: 'artist' | 'year'
  }

  let { sections, albums, hidden = false, subtitle = 'artist' }: Props = $props()
  const app = useApp()
</script>

<CardGrid {sections} items={albums} label="Albums">
  {#snippet card(album, tabindex)}
    <Card
      {tabindex}
      href={paths.album(album.id)}
      title={album.title}
      subtitle={subtitle === 'artist' ? album.artist : album.year?.toString()}
      subtitleHref={subtitle === 'artist' && album.artistID ? paths.artist(album.artistID) : undefined}
      artwork={album.artwork}
      menu={() => app.albumMenu(album, { hidden })}
      onplay={() => app.playFrom(() => app.albumTracks(album.id))}
    />
  {/snippet}
</CardGrid>
