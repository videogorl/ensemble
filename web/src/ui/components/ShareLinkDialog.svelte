<script lang="ts">
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import Dialog from './Dialog.svelte'

  let { onclose }: { onclose: () => void } = $props()
  const app = useApp()
  let link = $state('')
  let opening = $state(false)
  let problem = $state('')

  async function open(event: SubmitEvent) {
    event.preventDefault()
    opening = true
    problem = ''
    try {
      const { playlistID } = await app.services.cloud.openShareLink(link.trim())
      onclose()
      app.router.go(paths.playlist(playlistID))
    } catch (error) {
      problem = error instanceof Error ? error.message : 'That link didn’t open. Check that you copied all of it.'
    } finally {
      opening = false
    }
  }
</script>

<Dialog title="Open a shared link" {onclose}>
  <form onsubmit={open}>
    <label for="share-link" class="dim">Paste the link someone sent you.</label>
    <div class="field">
      <input
        id="share-link"
        type="url"
        required
        placeholder="https://www.icloud.com/share/…"
        autocomplete="off"
        aria-describedby="share-problem"
        bind:value={link}
      />
    </div>
    <p id="share-problem" role="alert">{problem}</p>
    <button class="pill primary" disabled={opening || !link.trim()}>{opening ? 'Opening…' : 'Open Playlist'}</button>
  </form>
</Dialog>

<style>
  form {
    display: grid;
    gap: 10px;
  }

  p {
    min-height: 1.35em;
    color: var(--warning);
  }

  .pill {
    justify-self: end;
  }
</style>
