<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { ListView } from '../state/listView.svelte'
  import GenreChips from './GenreChips.svelte'
  import SearchField from './SearchField.svelte'

  let { label, view, extra }: { label: string; view: ListView; extra?: Snippet } = $props()
</script>

<div class="filters">
  <div class="filter"><SearchField {label} value={view.text} onsearch={(filter) => view.choose({ filter })} /></div>
  <div class="genres"><GenreChips {view} {extra} /></div>
</div>

<style>
  .filter {
    margin-bottom: 14px;
  }

  @media (min-width: 768px) {
    .filters {
      display: flex;
      gap: 16px;
    }

    .filter {
      flex: 0 1 240px;
    }

    .filter > :global(.field) {
      height: 34px;
    }

    .genres {
      --chips-lead: 8px;
      flex: 1;
      min-width: 0;
    }
  }
</style>
