<script lang="ts">
  import CircleUser from 'lucide-svelte/icons/circle-user-round'
  import Settings from 'lucide-svelte/icons/settings'
  import { useApp } from '../state/app.svelte'
  import type { MenuItem } from '../state/overlays.svelte'
  import { paths } from '../state/paths'

  const app = useApp()
  const { library } = app.services
  const initial = $derived((app.library.accounts[0]?.name ?? '').trim().charAt(0).toUpperCase())
  const goToSettings = () => app.router.go(paths.settings)

  function open(event: MouseEvent) {
    const servers = [...Map.groupBy(app.library.sources, (source) => source.server)]
    app.overlays.openMenu(event, 'Settings and Libraries', [
      [{ label: 'Settings', icon: Settings, run: goToSettings }],
      ...servers.map(([server, sources]) => ({
        heading: server,
        items: sources.map(
          ({ key, library: label, enabled }): MenuItem => ({
            label,
            checked: enabled,
            run: () =>
              void app.attempt(library.setSourceEnabled(key, !enabled), 'Couldn’t change that library. Try again.'),
          }),
        ),
      })),
      {
        heading: 'Accounts',
        items: [
          ...(app.cloud.phase === 'signedIn' ? [{ id: 'icloud', name: 'iCloud' }] : []),
          ...app.library.accounts,
        ].map(({ name }) => ({ label: name, icon: CircleUser, run: goToSettings })),
      },
    ])
  }
</script>

<button aria-label="Settings and Libraries" aria-haspopup="menu" onclick={open}>
  <span class={{ initial }}>{initial}</span>
</button>

<style>
  button {
    display: grid;
    flex: none;
    place-items: center;
    width: var(--control);
    height: var(--control);
    margin-right: calc((28px - var(--control)) / 2);
    border-radius: 50%;
  }

  span {
    display: grid;
    place-items: center;
    width: 28px;
    height: 28px;
    border-radius: 50%;
    background: var(--fill-strong);
    font-size: var(--text-small);
    font-weight: 600;
  }

  .initial {
    background: var(--accent-fill);
    color: var(--on-accent);
  }
</style>
