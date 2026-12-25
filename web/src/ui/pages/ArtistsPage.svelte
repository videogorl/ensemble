<script lang="ts">
  import MicVocal from 'lucide-svelte/icons/mic-vocal'
  import ArtistGrid from '../components/ArtistGrid.svelte'
  import Loadable from '../components/Loadable.svelte'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import { useApp } from '../state/app.svelte'

  const artists = useApp().load((library) => library.artists())
</script>

<PageHeader title="Artists" />
<Loadable resource={artists} shape="circles" isEmpty={(rows) => rows.length === 0}>
  {#snippet children(rows)}<ArtistGrid artists={rows} />{/snippet}
  {#snippet empty()}
    <Message icon={MicVocal} title="No artists yet" detail="Artists appear once your library has music." />
  {/snippet}
</Loadable>
