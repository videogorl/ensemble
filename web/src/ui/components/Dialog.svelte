<script lang="ts">
  import X from 'lucide-svelte/icons/x'
  import type { Snippet } from 'svelte'

  interface Props {
    title: string
    closeButton?: boolean
    onclose: () => void
    children: Snippet
  }

  let { title, closeButton = true, onclose, children }: Props = $props()
  let dialog = $state<HTMLDialogElement>()
  const titleID = $props.id()

  $effect(() => {
    dialog?.showModal()
    dialog?.querySelector('input')?.focus()
  })
</script>

<dialog bind:this={dialog} aria-labelledby={titleID} closedby="any" {onclose}>
  <div class="content">
    <header>
      <h2 id={titleID}>{title}</h2>
      {#if closeButton}
        <button class="icon-button" aria-label="Close" onclick={() => dialog?.close()}><X size={18} /></button>
      {/if}
    </header>
    {@render children()}
  </div>
</dialog>

<style>
  dialog {
    width: min(440px, calc(100vw - 24px));
    max-height: min(620px, calc(100dvh - 24px));
    margin: auto;
    padding: 0;
    overflow: hidden;
    border: 1px solid var(--line);
    border-radius: 20px;
    background: var(--background);
    box-shadow: var(--shadow-raised);
    color: var(--ink);
  }

  dialog::backdrop {
    background: #00000066;
  }

  .content {
    display: flex;
    flex-direction: column;
    max-height: inherit;
    padding: 14px 18px 18px;
  }

  header {
    display: flex;
    gap: 12px;
    align-items: center;
    justify-content: space-between;
    margin: 0 -8px 10px 0;
  }

  h2 {
    font-size: var(--text-large);
    text-wrap: balance;
  }
</style>
