<script lang="ts">
  import House from 'lucide-svelte/icons/house'
  import type { HomeItem } from '../../lib/contract'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import Shelf from '../components/Shelf.svelte'
  import ShelfCard from '../components/ShelfCard.svelte'
  import { useApp } from '../state/app.svelte'

  import HomeStats from '../stats/HomeStats.svelte'

  const app = useApp()
  const feed = app.load(library => {
    void app.library.homeRevision
    return library.home()
  })
  const refreshing = $derived(app.library.sources.some(source =>
    source.enabled && (source.status === 'waiting' || source.status === 'loading')))
  const key = ({ kind, row }: HomeItem) => kind + ':' + row.id
</script>

<PageHeader title="Home" />
<Loadable resource={feed} shape="grid" pending={refreshing} isEmpty={(shelves) => !shelves.length}>
  {#snippet children(shelves)}
    <HomeStats />
    {#each shelves as shelf (shelf.id)}
      <Shelf title={shelf.title} subtitle={shelf.server} items={shelf.items} {key}>
        {#snippet card(item)}<ShelfCard {item} />{/snippet}
      </Shelf>
    {/each}
  {/snippet}
  {#snippet empty()}
    <Message icon={House} title="Home is empty" detail="Plex shelves from your enabled libraries will appear here." />
  {/snippet}
</Loadable>
