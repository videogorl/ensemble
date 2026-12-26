<script lang="ts">
  import ArrowUpDown from 'lucide-svelte/icons/arrow-up-down'
  import { useApp } from '../state/app.svelte'
  import type { ListView } from '../state/listView.svelte'

  let { view }: { view: ListView } = $props()
  const app = useApp()

  function open(event: MouseEvent) {
    app.overlays.openMenu(event, 'Sort by', [
      view.options.map(({ id, label }) => ({
        label,
        checked: id === view.sort.id,
        run: () => view.choose({ sort: id === view.options[0].id ? undefined : id, reverse: undefined }),
      })),
      [
        {
          label: 'Reverse Order',
          checked: view.reversed,
          run: () => view.choose({ reverse: view.reversed ? undefined : '1' }),
        },
      ],
    ])
  }
</script>

<button class="icon-button" aria-label="Sort by {view.sort.label}" title="Sort" aria-haspopup="menu" onclick={open}>
  <ArrowUpDown size={18} />
</button>
