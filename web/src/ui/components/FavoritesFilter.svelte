<script lang="ts">
  import Heart from 'lucide-svelte/icons/heart'
  import type { ListView } from '../state/listView.svelte'

  let { view }: { view: ListView } = $props()
</script>

<button
  class="icon-button"
  aria-pressed={view.favoritesOnly}
  aria-label="Only favorites"
  title="Only favorites"
  onclick={() => view.choose({ favorites: view.favoritesOnly ? undefined : '1' })}
>
  <Heart size={18} fill={view.favoritesOnly ? 'currentColor' : 'none'} />
</button>
