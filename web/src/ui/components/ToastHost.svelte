<script lang="ts">
  import { fade } from 'svelte/transition'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  const toast = $derived(app.overlays.toast)

  function act() {
    toast?.action?.run()
    app.overlays.dismissToast()
  }
</script>

<div class="host" role="status">
  {#key toast}
    {#if toast}
      <div class="toast" in:fade={{ duration: 150 }}>
        <span>{toast.text}</span>
        {#if toast.action}<button onclick={act}>{toast.action.label}</button>{/if}
      </div>
    {/if}
  {/key}
</div>

<style>
  .host {
    position: fixed;
    z-index: 50;
    right: 12px;
    bottom: calc(var(--player-clearance) - 20px);
    left: calc(var(--sidebar-width) + 12px);
    display: grid;
    justify-items: center;
    pointer-events: none;
  }

  .toast {
    display: flex;
    gap: 16px;
    align-items: center;
    max-width: 480px;
    min-height: 40px;
    padding: 9px 18px;
    border-radius: 20px;
    background: light-dark(#2c2c2e, #f0f0f2);
    box-shadow: var(--shadow-raised);
    color: light-dark(#fff, #1d1d1f);
    pointer-events: auto;
  }

  button {
    margin: -11px;
    padding: 11px;
    font-weight: 700;
    text-decoration: underline;
    text-underline-offset: 3px;
  }

  button:focus-visible {
    outline-color: currentColor;
  }
</style>
