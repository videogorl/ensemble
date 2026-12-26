<script lang="ts">
  import AudioLines from 'lucide-svelte/icons/audio-lines'
  import ListActions from '../components/ListActions.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import TrackList from '../components/TrackList.svelte'
  import { useApp } from '../state/app.svelte'
  import { count } from '../state/format'
  import { paths } from '../state/paths'

  let { id }: { id: string } = $props()
  const app = useApp()
  const page = app.load(library => library.mood(id))
</script>

<PageHeader title={page.value?.mood.name ?? 'Mood'} backTo={paths.search} />
<Loadable resource={page} shape="rows" isEmpty={value => !value?.tracks.length}>
  {#snippet children(value)}
    {#if value}
      <ListActions
        summary={count(value.tracks.length, 'song')}
        onplay={() => app.play(value.tracks, 0, { autoplay: true })}
        onshuffle={() => app.shuffle(value.tracks, { autoplay: true })}
      />
      <TrackList tracks={value.tracks} autoplay />
    {/if}
  {/snippet}
  {#snippet empty()}<Message icon={AudioLines} title="No songs for this mood" />{/snippet}
</Loadable>
