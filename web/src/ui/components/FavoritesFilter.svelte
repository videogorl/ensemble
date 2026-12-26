<script lang="ts">
  import Heart from 'lucide-svelte/icons/heart'
  import HeartOff from 'lucide-svelte/icons/heart-off'
  import type { ListView } from '../state/listView.svelte'

  let { view }: { view: ListView } = $props()
  const label = $derived(view.rated === 'favorite' ? 'Favorites Only' : view.rated === 'disliked' ? 'Disliked Only' : 'All Ratings')
</script>

<button
  class="icon-button"
  aria-pressed={view.rated !== undefined}
  aria-label={`Rating filter, ${label}`}
  title={label}
  onclick={() => view.choose({ favorites: view.rated === 'favorite' ? 'disliked' : view.rated ? undefined : '1' })}
>
  {#if view.rated === 'disliked'}
    <HeartOff size={18} />
  {:else}
    <Heart size={18} fill={view.rated === 'favorite' ? 'currentColor' : 'none'} />
  {/if}
</button>
