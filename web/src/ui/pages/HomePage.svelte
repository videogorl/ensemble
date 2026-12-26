<script lang="ts">
  import House from 'lucide-svelte/icons/house'
  import type { HomeItem, HomeShelf } from '../../lib/contract'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import Shelf from '../components/Shelf.svelte'
  import ShelfCard from '../components/ShelfCard.svelte'
  import { useApp } from '../state/app.svelte'

  import HomeOrderDialog from '../home/HomeOrderDialog.svelte'
  import { homeOrder, rememberHomeOrder, yourStatsID } from '../home/order'
  import { readStored, store } from '../state/stored'
  import HomeStats from '../stats/HomeStats.svelte'

  const orderKey = 'ensemble.home.order'
  const stats: HomeShelf = { id: yourStatsID, title: 'Your Stats', items: [] }
  const stored: unknown = readStored(orderKey, [])
  let saved = $state.raw(Array.isArray(stored) ? [...new Set(stored.filter(id => typeof id === 'string'))] as string[] : [])
  let editing = $state(false)

  const app = useApp()
  const feed = app.load(library => {
    void app.library.homeRevision
    return library.home()
  })
  const refreshing = $derived(app.library.sources.some(source =>
    source.enabled && (source.status === 'waiting' || source.status === 'loading')))
  const key = ({ kind, row }: HomeItem) => kind + ':' + row.id
  const defaults = $derived([stats, ...(feed.value ?? [])])

  function saveOrder(visible?: string[]) {
    saved = visible ? rememberHomeOrder(saved, visible) : []
    store(orderKey, saved.length ? saved : undefined)
    editing = false
  }
</script>

<PageHeader title="Home">
  {#snippet actions()}
    {#if defaults.length > 1}<button class="pill" onclick={() => { editing = true }}>Edit Shelves</button>{/if}
  {/snippet}
</PageHeader>
{#if editing}
  <HomeOrderDialog {defaults} {saved} onclose={() => { editing = false }} onsave={saveOrder} />
{/if}
<Loadable resource={feed} shape="grid" pending={refreshing} isEmpty={(shelves) => !shelves.length}>
  {#snippet children(shelves)}
    {#each homeOrder([stats, ...shelves], saved) as shelf (shelf.id)}
      {#if shelf.id === yourStatsID}
        <HomeStats />
      {:else}
        <Shelf title={shelf.title} subtitle={shelf.server} items={shelf.items} {key}>
          {#snippet card(item)}<ShelfCard {item} />{/snippet}
        </Shelf>
      {/if}
    {/each}
  {/snippet}
  {#snippet empty()}
    <Message icon={House} title="Home is empty" detail="Plex shelves from your enabled libraries will appear here." />
  {/snippet}
</Loadable>
