<script lang="ts">
  import Link from 'lucide-svelte/icons/link'
  import { useApp } from '../state/app.svelte'
  import ShareLinkDialog from './ShareLinkDialog.svelte'

  const app = useApp()
  let open = $state(false)
</script>

{#if app.cloud.phase === 'signedIn'}
  <button class="icon-button" aria-label="Open a shared link" title="Open a shared link" onclick={() => (open = true)}>
    <Link size={18} />
  </button>
{/if}
{#if open}<ShareLinkDialog onclose={() => (open = false)} />{/if}
