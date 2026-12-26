<script lang="ts">
  import ChevronRight from 'lucide-svelte/icons/chevron-right'
  import { moreDestinations } from '../components/destinations'
  import PinRows from '../components/PinRows.svelte'
  import SidebarSection from '../components/SidebarSection.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import { useApp } from '../state/app.svelte'

  const app = useApp()
  $effect(() => void app.router.contentReady())
</script>

<PageHeader title="More" />
<ul>
  {#each moreDestinations as { href, title, icon: Icon } (href)}
    <li>
      <a {href}><Icon size={20} /><span>{title}</span><ChevronRight class="chevron" size={18} /></a>
    </li>
  {/each}
</ul>
{#if app.cloud.pins.length && app.pins.value?.length}
  <SidebarSection title="Pins"><PinRows /></SidebarSection>
{/if}

<style>
  a {
    display: flex;
    gap: 14px;
    align-items: center;
    height: 52px;
    border-bottom: 1px solid var(--line);
    font-size: 1.0625rem;
  }

  span {
    flex: 1;
  }

  a > :global(.lucide:first-child) {
    color: var(--accent-text);
  }

  a > :global(.chevron) {
    color: var(--dim);
  }
</style>
