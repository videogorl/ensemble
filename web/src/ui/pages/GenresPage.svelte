<script lang="ts">
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import Guitar from 'lucide-svelte/icons/guitar'
  import Collection from '../components/Collection.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import SearchField from '../components/SearchField.svelte'
  import SortButton from '../components/SortButton.svelte'
  import { genreList } from '../state/genreList'
  import PageHeader from '../components/PageHeader.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'

  const app = useApp()
  const view = genreList(app.router)
  const genres = app.load((library) => library.genres())
</script>

<PageHeader title="Genres">
  {#snippet actions()}<SortButton {view} />{/snippet}
</PageHeader>
<SearchField label="Filter genres" value={view.text} onsearch={filter => view.choose({ filter })} />
<Loadable resource={genres} shape="rows" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}
    {const matched = $derived(view.matching(rows, row => [row.name]))}
    {const visible = $derived(view.reversed ? matched.toReversed() : matched)}
    {#if visible.length}
      <Collection
        items={visible}
        label="Genres"
        key={(genre) => genre.id}
        minCellWidth={280}
        columnGap={32}
        cellHeight={() => 56}
      >
        {#snippet cell(genre, _index, tabindex)}
          <a class="genre" href={paths.genre(genre.id)} data-primary {tabindex}>
            <span class="name truncate">{genre.name}</span>
            <span class="dim">{count(genre.albumCount, 'album')}</span>
            <ChevronRight size={16} />
          </a>
        {/snippet}
      </Collection>
    {:else}<Message icon={Guitar} title="No matching genres" />{/if}
  {/snippet}
  {#snippet empty()}
    <Message icon={Guitar} title="No genres yet" detail="Genres come from the albums in your library." />
  {/snippet}
</Loadable>

<style>
  .genre {
    display: flex;
    gap: 10px;
    align-items: center;
    height: 100%;
    padding: 0 8px;
    border-bottom: 1px solid var(--line);
  }

  .genre:hover {
    background: var(--fill);
  }

  .name {
    flex: 1;
    font-weight: 600;
  }

  .genre > :global(.lucide) {
    color: var(--dim);
  }
</style>
