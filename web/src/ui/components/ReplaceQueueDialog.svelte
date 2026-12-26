<script lang="ts">
  import { useApp } from '../state/app.svelte'
  import Dialog from './Dialog.svelte'

  const app = useApp()
</script>

<Dialog title="Replace Queue?" closeButton={false} onclose={() => app.finishQueueReplacement()}>
  <p>This will replace the songs you added to the current queue.</p>
  <div class="buttons">
    <button class="pill" onclick={() => app.finishQueueReplacement()}>Cancel</button>
    <button class="pill primary" onclick={() => app.finishQueueReplacement(true)}>Clear Queue and Play</button>
  </div>
</Dialog>

<style>
  .buttons {
    display: flex;
    flex-wrap: wrap;
    justify-content: flex-end;
    gap: 8px;
    margin-top: 20px;
  }
</style>
