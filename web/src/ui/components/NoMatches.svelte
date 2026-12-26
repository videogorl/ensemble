<script lang="ts">
  import type { ListView } from '../state/listView.svelte'
  import type { IconComponent } from '../state/overlays.svelte'
  import Message from './Message.svelte'

  interface Props {
    view: ListView
    icon: IconComponent
    title: string
    detail: string
  }

  let { view, icon, title, detail }: Props = $props()
</script>

{#if view.filtered}
  <Message {icon} title="Nothing matches">
    <button class="pill" onclick={() => view.clearFilters()}>Show All</button>
  </Message>
{:else}
  <Message {icon} {title} {detail} />
{/if}
