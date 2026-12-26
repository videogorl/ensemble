<script lang="ts">
  import MicVocal from 'lucide-svelte/icons/mic-vocal'
  import FavoritesFilter from '../components/FavoritesFilter.svelte'
  import SearchField from '../components/SearchField.svelte'
  import SortButton from '../components/SortButton.svelte'
  import { artistList } from '../state/artistList'
  import ArtistGrid from '../components/ArtistGrid.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const view = artistList(app.router)
  const artists = app.load((library) => library.artists(view.query))
  const indexable = $derived(view.sort.id === 'title')
</script>

<PageHeader title="Artists">
  {#snippet actions()}<SortButton {view} {indexable} /><FavoritesFilter {view} />{/snippet}
</PageHeader>
<SearchField label="Filter artists" value={view.text} onsearch={filter => view.choose({ filter })} />
<Loadable resource={artists} shape="circles" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(all)}
    {const visible = $derived(view.matching(all, row => [row.name]))}
    {const { rows, index } = $derived(view.sectioned(visible, indexable, row => row.name))}
    {#if rows.length}<ArtistGrid artists={rows} sections={index} />{:else}<Message icon={MicVocal} title="No matching artists" />{/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={MicVocal} title={view.filtered ? 'No matching artists' : 'No artists yet'}
      detail={view.filtered ? undefined : 'Artists appear once your library has music.'} />
  {/snippet}
</Loadable>
