<script lang="ts">
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import Guitar from 'lucide-svelte/icons/guitar'
  import Collection from '../components/Collection.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'

  const genres = useApp().load((library) => library.genres())
</script>

<PageHeader title="Genres" />
<Loadable resource={genres} shape="rows" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}
    <Collection
      items={rows}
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
