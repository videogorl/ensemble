<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { IconComponent } from '../state/overlays.svelte'

  interface Props {
    icon: unknown
    title: string
    detail?: string
    children?: Snippet
  }

  let { icon, title, detail, children }: Props = $props()
  const Icon = $derived(icon as IconComponent)
</script>

<div class="message">
  <Icon size={40} stroke-width={1.4} />
  <h2>{title}</h2>
  {#if detail}<p>{detail}</p>{/if}
  {#if children}<div class="actions">{@render children()}</div>{/if}
</div>

<style>
  .message {
    display: grid;
    justify-items: center;
    max-width: 380px;
    margin: clamp(32px, 12vh, 140px) auto 0;
    color: var(--dim);
    text-align: center;
  }

  h2 {
    margin-top: 14px;
    color: var(--ink);
    font-size: var(--text-large);
    text-wrap: balance;
  }

  p {
    margin-top: 4px;
    text-wrap: pretty;
  }

  .actions {
    display: flex;
    gap: 8px;
    margin-top: 18px;
    color: var(--ink);
  }
</style>
