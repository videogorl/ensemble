<script lang="ts">
  import type { HomeItem } from '../../lib/contract'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import Card from './Card.svelte'

  let { item }: { item: HomeItem } = $props()
  const app = useApp()
</script>

{#if item.kind === 'album'}
  {const { row } = $derived(item)}
  <Card tabindex={0} href={paths.album(row.id)} title={row.title} subtitle={row.artist}
    artwork={row.artwork} menu={() => app.albumMenu(row)} onplay={() => app.playFrom(() => app.albumTracks(row.id))} />
{:else if item.kind === 'artist'}
  {const { row } = $derived(item)}
  <Card tabindex={0} href={paths.artist(row.id)} title={row.name} round
    artwork={row.artwork} menu={() => app.artistMenu(row)} onplay={() => app.playFrom(() => app.artistTracks(row.id))} />
{:else if item.kind === 'playlist'}
  {const { row } = $derived(item)}
  <Card tabindex={0} href={paths.playlist(row.id)} title={row.title}
    artwork={row.artwork} menu={() => app.playlistMenu(row)} onplay={() => app.playFrom(() => app.playlistTracks(row.id))} />
{:else}
  {const { row } = $derived(item)}
  <Card tabindex={0} href={row.albumID ? paths.album(row.albumID) : undefined} title={row.title} subtitle={row.artist}
    artwork={row.artwork} menu={() => app.trackMenu(row)} onplay={() => app.play([row])} />
{/if}
