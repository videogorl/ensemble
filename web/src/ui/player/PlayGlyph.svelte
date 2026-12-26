<script lang="ts">
  import LoaderCircle from 'lucide-svelte/icons/loader-circle'
  import Pause from 'lucide-svelte/icons/pause'
  import Play from 'lucide-svelte/icons/play'
  import { useApp } from '../state/app.svelte'

  let { size }: { size: number } = $props()
  const app = useApp()
</script>

{#if app.player.status === 'loading'}
  <LoaderCircle class="spinning" {size} />
{:else if app.player.status === 'playing'}
  <Pause {size} fill="currentColor" strokeWidth={1.5} />
{:else}
  <Play {size} fill="currentColor" strokeWidth={1.5} />
{/if}

<style>
  :global(.spinning) {
    animation: spin 0.9s linear infinite;
  }

  @keyframes spin {
    to {
      rotate: 1turn;
    }
  }
</style>
