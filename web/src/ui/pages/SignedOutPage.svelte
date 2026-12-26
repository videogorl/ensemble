<script lang="ts">
  import CircleUser from 'lucide-svelte/icons/circle-user-round'
  import { libraryDestinations, tabDestinations } from '../components/destinations'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'

  let { section }: { section: string } = $props()
  const app = useApp()
  const title = $derived(
    [...libraryDestinations, ...tabDestinations].find(({ href }) => href === (section === 'home' ? paths.home : `/${section}`))?.title ?? 'Ensemble',
  )

  $effect(() => void app.router.contentReady())
</script>

<PageHeader {title} />
<div class="message">
  <Message
    icon={CircleUser}
    title="Sign in to see your music"
    detail={app.cloud.signInRequired
      ? 'Sign in with iCloud, then connect Plex in this browser.'
      : 'Connect Plex in this browser to see your music here.'}
  >
    <a class="pill primary" href={paths.settings}>Sign In</a>
  </Message>
</div>

<style>
  @media (min-width: 768px) {
    .message {
      --message-top: 0px;
      display: grid;
      align-content: center;
      min-height: calc(100dvh - var(--header-height) - var(--player-clearance));
    }
  }
</style>
