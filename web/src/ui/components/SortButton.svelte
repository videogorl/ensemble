<script lang="ts" generics="Sort extends string">
  import ArrowUpDown from 'lucide-svelte/icons/arrow-up-down'
  import { useApp } from '../state/app.svelte'

  interface Props {
    options: { id: Sort; label: string }[]
    selected: Sort
    reversed: boolean
  }

  let { options, selected, reversed }: Props = $props()
  const app = useApp()

  function open(event: MouseEvent) {
    app.overlays.openMenu(event, 'Sort by', [
      options.map(({ id, label }) => ({
        label,
        checked: id === selected,
        run: () => app.router.setQuery({ sort: id === options[0].id ? undefined : id, reverse: undefined }),
      })),
      [
        {
          label: 'Reverse Order',
          checked: reversed,
          run: () => app.router.setQuery({ reverse: reversed ? undefined : '1' }),
        },
      ],
    ])
  }
</script>

<button class="icon-button" aria-label="Sort" aria-haspopup="menu" onclick={open}><ArrowUpDown size={18} /></button>
