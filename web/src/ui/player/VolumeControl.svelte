<script lang="ts">
  import Volume1 from 'lucide-svelte/icons/volume-1'
  import Volume2 from 'lucide-svelte/icons/volume-2'
  import VolumeX from 'lucide-svelte/icons/volume-x'
  import { useApp } from '../state/app.svelte'
  import Range from './Range.svelte'

  let { disabled = false }: { disabled?: boolean } = $props()
  const app = useApp()
  const volume = $derived(app.player.volume)
  const Icon = $derived(volume === 0 ? VolumeX : volume < 0.5 ? Volume1 : Volume2)
  let open = $state(false)
  let root = $state<HTMLElement>()
  let toggle = $state<HTMLElement>()

  function closeOnEscape(event: KeyboardEvent) {
    if (event.key !== 'Escape' || !open) return
    event.stopPropagation()
    open = false
    toggle?.focus()
  }
</script>

<svelte:window onpointerdown={(event) => !root?.contains(event.target as Node) && (open = false)} />

<span class="volume" role="group" aria-label="Volume" bind:this={root} {@attach (node) => node.addEventListener('keydown', closeOnEscape)}>
  <button
    class="icon-button"
    aria-label="Volume"
    aria-expanded={open}
    {disabled}
    bind:this={toggle}
    onclick={() => (open = !open)}
  >
    <Icon size={19} />
  </button>
  {#if open}
    <span class="popover">
      <Range
        label="Volume"
        value={volume}
        max={1}
        step={0.05}
        valueText="{Math.round(volume * 100)}%"
        oninput={(level) => app.services.player.setVolume(level)}
      />
    </span>
  {/if}
</span>

<style>
  .volume {
    position: relative;
    display: block;
  }

  .popover {
    position: absolute;
    z-index: 3;
    bottom: calc(100% + 12px);
    left: 50%;
    display: block;
    width: 170px;
    padding: 9px 16px;
    border: 1px solid var(--line);
    border-radius: 22px;
    background: var(--popover, var(--glass));
    box-shadow: var(--shadow-raised);
    transform: translateX(-50%);
  }

  @media (hover: none) and (pointer: coarse) {
    .volume {
      display: none;
    }
  }
</style>
