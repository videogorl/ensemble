<script lang="ts">
  import type { ListView } from '../state/listView.svelte'
  import GenreChips from './GenreChips.svelte'
  import SearchField from './SearchField.svelte'

  let { label, view }: { label: string; view: ListView } = $props()
</script>

<div class="filter"><SearchField {label} value={view.text} onsearch={(filter) => view.choose({ filter })} /></div>
<GenreChips {view} />

<style>
  .filter {
    margin-bottom: 14px;
  }

  @media (min-width: 768px) {
    .filter {
      max-width: 340px;
    }

    .filter :global(.field) {
      height: 34px;
    }
  }
</style>
