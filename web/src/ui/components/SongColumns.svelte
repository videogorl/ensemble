<script lang="ts">
  import ChevronDown from 'lucide-svelte/icons/chevron-down'
  import ChevronUp from 'lucide-svelte/icons/chevron-up'
  import type { TrackSort } from '../../lib/contract'
  import type { ListView } from '../state/listView.svelte'

  let { view }: { view: ListView<TrackSort> } = $props()
  const fields = [
    { id: 'title', label: 'Title' }, { id: 'artist', label: 'Artist' },
    { id: 'album', label: 'Album' }, { id: 'duration', label: 'Time' },
  ] as const

  function sort(id: TrackSort) {
    if (view.sort.id === id) view.choose({ reverse: view.reversed ? undefined : '1' })
    else view.choose({ sort: id, reverse: undefined })
  }
</script>

<div class="container">
  <div class="headings" role="group" aria-label="Sort songs by column">
    {#each fields as { id, label } (id)}
      {const active = $derived(view.sort.id === id)}
      <button class={id} aria-pressed={active} aria-label={`Sort by ${id === 'duration' ? 'Duration' : label}${active
        ? (view.query.descending ? ', descending' : ', ascending') : ''}`} onclick={() => sort(id)}>
        {label}
        {#if active}
          {#if view.query.descending}<ChevronDown size={13} />{:else}<ChevronUp size={13} />{/if}
        {/if}
      </button>
    {/each}
  </div>
</div>

<style>
  .container { container-type: inline-size; }
  .headings { display: none; }
  @container (min-width: 720px) {
    .headings {
      display: grid;
      grid-template-columns: 36px minmax(0, 1.5fr) minmax(0, 1fr) minmax(0, 1fr) var(--control) 48px var(--control);
      gap: 12px;
      padding-inline: 10px 4px;
      align-items: center;
      min-height: 36px;
    }
  }
  button { justify-self: start; display: flex; align-items: center; gap: 4px; min-height: 32px; color: var(--dim); font-weight: 600; }
  button[aria-pressed='true'] { color: var(--accent-text); }
  .title { grid-column: 2; }
  .duration { grid-column: 6; justify-self: end; }
</style>
