<script lang="ts" generics="Value">
  import CircleAlert from 'lucide-svelte/icons/circle-alert'
  import WifiOff from 'lucide-svelte/icons/wifi-off'
  import type { Snippet } from 'svelte'
  import { online } from 'svelte/reactivity/window'
  import { useApp } from '../state/app.svelte'
  import type { Resource } from '../state/resource.svelte'
  import Message from './Message.svelte'
  import Skeleton from './Skeleton.svelte'

  interface Props {
    resource: Resource<Value>
    shape: 'grid' | 'circles' | 'rows' | 'detail'
    isEmpty: (value: Value) => boolean
    settlesPage?: boolean
    pending?: boolean
    empty: Snippet
    children: Snippet<[value: Value]>
  }

  let { resource, shape, isEmpty, settlesPage = true, pending = false, empty, children }: Props = $props()
  const app = useApp()

  const hasContent = $derived(resource.loaded && !isEmpty(resource.value as Value))
  const libraryFailed = $derived(app.library.sources.some((source) => source.enabled && source.status === 'failed'))
  const settled = $derived(resource.loaded && !pending && app.library.phase === 'ready' && app.cloud.phase !== 'opening')
  const outcome = $derived.by(() => {
    if (hasContent) return 'content'
    if (resource.failed || (settled && libraryFailed)) return online.current === false ? 'offline' : 'failed'
    return settled ? 'empty' : 'loading'
  })

  function retry() {
    resource.retry()
    void app.attempt(app.services.library.refresh(), 'Your music still isn’t available.')
  }

  $effect(() => {
    if (settlesPage && outcome !== 'loading') void app.router.contentReady()
  })
</script>

{#if outcome === 'content'}
  {@render children(resource.value as Value)}
{:else if outcome === 'empty'}
  {@render empty()}
{:else if outcome === 'loading'}
  <Skeleton {shape} />
{:else if outcome === 'offline'}
  <Message icon={WifiOff} title="You’re offline" detail="Your music will appear when you’re connected again.">
    <button class="pill" onclick={retry}>Try Again</button>
  </Message>
{:else}
  <Message icon={CircleAlert} title="Your music didn’t load" detail="Check your connection, then try again.">
    <button class="pill primary" onclick={retry}>Try Again</button>
    <a class="pill" href="/settings">Settings</a>
  </Message>
{/if}
