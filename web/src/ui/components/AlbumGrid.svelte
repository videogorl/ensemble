<script lang="ts">
  import type { AlbumRow } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import Card from './Card.svelte'
  import CardGrid from './CardGrid.svelte'

  interface Props {
    albums: AlbumRow[]
    label?: string
    hidden?: boolean
    subtitle?: 'artist' | 'year'
  }

  let { albums, label = 'Albums', hidden = false, subtitle = 'artist' }: Props = $props()
  const app = useApp()
</script>

<CardGrid items={albums} {label}>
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
