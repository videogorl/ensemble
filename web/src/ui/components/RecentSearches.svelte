<script lang="ts">
  import Search from 'lucide-svelte/icons/search'
  import X from 'lucide-svelte/icons/x'
  import { useApp } from '../state/app.svelte'

  const shown = 3
  const { recentSearches, router } = useApp()

  function focusField() {
    document.querySelector<HTMLElement>('main [data-search]')?.focus()
  }

  function search(text: string) {
    router.setQuery({ q: text })
    focusField()
  }

  function remove(text: string) {
    recentSearches.remove(text)
    focusField()
  }

  function clear() {
    recentSearches.clear()
    focusField()
  }
</script>

<section aria-labelledby="recent-searches">
  <div class="heading">
    <h2 class="section-title" id="recent-searches">Recent Searches</h2>
    <button class="text-button" onclick={clear}>Clear<span class="visually-hidden"> Recent Searches</span></button>
  </div>
  <ul>
    {#each recentSearches.all.slice(0, shown) as text (text)}
      <li>
        <button class="search" onclick={() => search(text)}><Search size={16} /><span class="truncate">{text}</span></button>
        <button class="icon-button" aria-label="Remove “{text}”" onclick={() => remove(text)}><X size={16} /></button>
      </li>
    {/each}
  </ul>
</section>

<style>
  .heading {
    display: flex;
    align-items: baseline;
    justify-content: space-between;
  }

  li {
    display: flex;
    align-items: center;
    border-bottom: 1px solid var(--line);
  }

  .search {
    display: flex;
    flex: 1;
    gap: 12px;
    align-items: center;
    min-width: 0;
    height: 48px;
  }

  .search :global(.lucide),
  .icon-button {
    color: var(--dim);
  }
</style>
