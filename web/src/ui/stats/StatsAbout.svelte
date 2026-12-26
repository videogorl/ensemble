<script lang="ts">
  import Dialog from '../components/Dialog.svelte'

  let { onclose }: { onclose: () => void } = $props()
  const sections = [
    ['Where listens come from', 'Plex play history lists the plays your Plex server recorded as completed. It has no listening time, so those numbers count plays. Ensemble recordings in iCloud are what your Ensemble apps recorded and synced, with the time you actually heard. The web app doesn’t record listens itself.'],
    ['What counts as a listen', 'In Ensemble recordings, a song counts as played once you have heard 90% of it. Moving on after at least two seconds, but before that, counts as a skip.'],
    ['What is left out', 'Songs you hide still count toward your totals but are left off the lists. When some history can’t be read, comparisons and insights are left out.'],
    ['When insights appear', 'Cards about patterns and shares appear once a period has 5 plays, and 30 minutes where time is recorded. A share needs at least 2 things to compare. Comparisons with an earlier period appear when each side covers at least a week and they differ by 10% or more.'],
  ]
</script>

<Dialog title="How Stats Are Counted" {onclose}>
  <div>
    {#each sections as [title, text]}
      <h3>{title}</h3>
      <p>{text}</p>
    {/each}
  </div>
</Dialog>

<style>
  div { overflow-y: auto; }
  h3 { font-size: var(--text-body); padding-block: 10px 4px; }
  p { color: var(--dim); }
</style>
