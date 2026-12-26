<script lang="ts">
  import CircleAlert from 'lucide-svelte/icons/circle-alert'
  import Message from '../components/Message.svelte'
  import PageHeader from '../components/PageHeader.svelte'
  import { paths } from '../state/paths'
</script>

<PageHeader title="Not Found" />
<Message icon={CircleAlert} title="There’s nothing at this address">
  <a class="pill" href={paths.albums}>Go to Albums</a>
</Message>
