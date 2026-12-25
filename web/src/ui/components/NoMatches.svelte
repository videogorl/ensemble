<script lang="ts">
  import { useApp } from '../state/app.svelte'
  import type { IconComponent } from '../state/overlays.svelte'
  import Message from './Message.svelte'

  interface Props {
    filtered: boolean
    icon: IconComponent
    title: string
    detail: string
  }

  let { filtered, icon, title, detail }: Props = $props()
  const app = useApp()
</script>

{#if filtered}
  <Message {icon} title="Nothing matches">
    <button class="pill" onclick={() => app.router.setQuery({ genre: undefined, favorites: undefined })}>Show All</button>
  </Message>
{:else}
  <Message {icon} {title} {detail} />
{/if}
