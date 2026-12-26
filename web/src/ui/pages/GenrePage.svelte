<script lang="ts">
  import Guitar from 'lucide-svelte/icons/guitar'
  import type { AlbumRow, AlbumSort } from '../../lib/contract'
  import FavoritesFilter from '../components/FavoritesFilter.svelte'
  import SearchField from '../components/SearchField.svelte'
  import SortButton from '../components/SortButton.svelte'
  import { albumSorts } from '../state/albumList'
  import { ListView } from '../state/listView.svelte'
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
  const view = new ListView<AlbumSort>(app.router, [albumSorts[1], albumSorts[0], ...albumSorts.slice(2)], '/genres/detail')
  const albums = app.load(library => library.albums({ ...view.query, genre: id }))
  const name = $derived(genres.value?.find((genre) => genre.id === id)?.name ?? '')

  async function songsFor(rows: AlbumRow[]) {
    const songs = await app.services.library.tracks({ sort: 'album', genre: id })
    const byAlbum = Map.groupBy(songs, song => song.albumID)
    return rows.flatMap(album => byAlbum.get(album.id) ?? [])
  }
</script>

<PageHeader title={name} backTo={paths.genres}>
  {#snippet actions()}
    <SortButton {view} /><FavoritesFilter {view} />
    <a class="pill" href="{paths.songs}?genre={encodeURIComponent(id)}">Songs</a>
  {/snippet}
</PageHeader>
<SearchField label="Filter genre albums" value={view.text} onsearch={filter => view.choose({ filter })} />
<Loadable resource={albums} shape="grid" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}
    {const visible = $derived(view.matching(rows, ({ title, artist }) => [title, artist]))}
    {#if visible.length}
      <ListActions
        summary={count(visible.length, 'album')}
        onplay={() => app.playFrom(() => songsFor(visible))}
        onshuffle={() => app.shuffleFrom(() => songsFor(visible))}
      />
      <AlbumGrid albums={visible} />
    {:else}<Message icon={Guitar} title="No matching albums" />{/if}
  {/snippet}
  {#snippet empty()}<Message icon={Guitar} title="Nothing in this genre" />{/snippet}
</Loadable>
