<script lang="ts">
  import type { Snippet } from 'svelte'
  import { useApp } from '../state/app.svelte'
  import type { ListView } from '../state/listView.svelte'

  let { view, extra }: { view: ListView; extra?: Snippet } = $props()
  const shown = 12
  const app = useApp()
  const genres = app.load((library) => library.genres())
  const chips = $derived.by(() => {
    const all = genres.value ?? []
    const popular = [...all].sort((a, b) => b.albumCount - a.albumCount).slice(0, shown)
    return all.filter((genre) => popular.includes(genre) || genre.id === view.genre)
  })
</script>

{#if chips.length || !genres.loaded || extra}
  <div class="chips" role="group" aria-label={extra ? 'Filters' : 'Genre'}>
    {@render extra?.()}
    <button class="chip" aria-pressed={!view.genre} onclick={() => view.choose({ genre: undefined })}>All</button>
    {#each chips as genre (genre.id)}
      <button
        class="chip"
        aria-pressed={genre.id === view.genre}
        onclick={() => view.choose({ genre: genre.id })}>{genre.name}</button
      >
    {/each}
  </div>
{/if}

<style>
  .chips {
    --lead: var(--chips-lead, var(--gutter));
    display: flex;
    gap: 8px;
    margin: -2px calc(-1 * var(--gutter)) 14px calc(-1 * var(--lead));
    padding: 4px 32px 4px var(--lead);
    overflow-x: auto;
    scrollbar-width: none;
    mask-image: linear-gradient(to right, transparent, #000 var(--lead), #000 calc(100% - 32px), transparent);
  }
</style>
