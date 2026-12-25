<script lang="ts">
  import Heart from 'lucide-svelte/icons/heart'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const active = $derived(app.router.query.has('favorites'))
</script>

<button
  class="icon-button"
  aria-pressed={active}
  aria-label="Only favorites"
  title="Only favorites"
  onclick={() => app.router.setQuery({ favorites: active ? undefined : '1' })}
>
  <Heart size={18} fill={active ? 'currentColor' : 'none'} />
</button>
