<script lang="ts">
  import Play from 'lucide-svelte/icons/play'
  import Shuffle from 'lucide-svelte/icons/shuffle'

  let { summary, onplay, onshuffle }: { summary: string; onplay: () => void; onshuffle: () => void } = $props()
</script>

<div class="actions">
  <button class="pill primary" onclick={onplay}><Play size={15} fill="currentColor" />Play</button>
  <button class="pill" onclick={onshuffle}><Shuffle size={15} />Shuffle</button>
  <span class="dim">{summary}</span>
</div>

<style>
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    align-items: center;
    margin-bottom: 14px;
  }

  .dim {
    margin-left: auto;
    white-space: nowrap;
  }

  @media (max-width: 380px) {
    .pill {
      padding: 0 14px;
    }

    .dim {
      font-size: var(--text-small);
    }
  }
</style>
