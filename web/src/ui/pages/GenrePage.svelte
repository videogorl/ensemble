<script lang="ts">
  import Guitar from 'lucide-svelte/icons/guitar'
  import AlbumGrid from '../components/AlbumGrid.svelte'
  import ListActions from '../components/ListActions.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'

  let { id }: { id: string } = $props()
  const app = useApp()
  const genres = app.load((library) => library.genres())
  const albums = app.load((library) => library.albums({ sort: 'artist', genre: id }))
  const name = $derived(genres.value?.find((genre) => genre.id === id)?.name ?? '')
</script>

<PageHeader title={name} backTo={paths.genres}>
  {#snippet actions()}
    <a class="pill" href="{paths.songs}?genre={encodeURIComponent(id)}">Songs</a>
  {/snippet}
</PageHeader>
<Loadable resource={albums} shape="grid" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}
    <ListActions
      summary={count(rows.length, 'album')}
      onplay={() => app.playFrom(() => app.genreTracks(id))}
      onshuffle={() => app.shuffleFrom(() => app.genreTracks(id))}
    />
    <AlbumGrid albums={rows} />
  {/snippet}
  {#snippet empty()}<Message icon={Guitar} title="Nothing in this genre" />{/snippet}
</Loadable>
