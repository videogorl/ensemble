<script lang="ts">
  import AudioLines from 'lucide-svelte/icons/audio-lines'
  import { useApp } from '../state/app.svelte'
  import { paths } from '../state/paths'
  import Collection from './Collection.svelte'

  const moods = useApp().load(library => library.moods())
</script>

{#if moods.value?.length}
  <section aria-labelledby="moods">
    <h2 id="moods" class="section-title">Moods</h2>
    <Collection label="Moods" items={moods.value} key={mood => mood.id} minCellWidth={140} columnGap={12} rowGap={12} cellHeight={() => 60}>
      {#snippet cell(mood, _index, tabindex)}
        <a class="mood" href={paths.mood(mood.id)} data-primary {tabindex}>
          <AudioLines size={19} aria-hidden="true" />
          <span class="truncate">{mood.name}</span>
        </a>
      {/snippet}
    </Collection>
  </section>
{:else if moods.failed}
  <p role="status" class="dim">Couldn’t load moods from Plex. <button class="text-button" onclick={() => moods.retry()}>Retry</button></p>
{/if}

<style>
  section {
    margin-block: 24px;
  }

  .mood {
    display: flex;
    align-items: center;
    height: 100%;
    gap: 10px;
    padding-inline: 12px;
    border-radius: 10px;
    background: var(--fill);
    color: var(--ink);
    font-weight: 600;
  }

  .mood:hover {
    background: var(--fill-strong);
  }

  .mood :global(svg) {
    flex: none;
    color: var(--accent-text);
  }
</style>
