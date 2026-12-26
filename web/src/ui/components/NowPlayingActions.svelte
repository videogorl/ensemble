<script lang="ts">
  import { actionNames, isAction, type ActionEdit } from '../../lib/cloud/actions'
  import { useApp } from '../state/app.svelte'
  import Dialog from './Dialog.svelte'

  const app = useApp()
  const close = () => (app.overlays.customizingActions = false)
  let saving = $state(false)
  let problem = $state('')

  async function save(edit: ActionEdit) {
    saving = true
    problem = ''
    try {
      await app.services.cloud.editActions(edit)
    } catch (error) {
      problem = error instanceof Error ? error.message : 'Couldn’t save Now Playing buttons. Try again.'
    } finally {
      saving = false
    }
  }
</script>

<Dialog title="Now Playing Actions" onclose={close}>
  <p class="dim">Choose up to three buttons. Empty and unavailable buttons stay hidden. All actions are under More.</p>
  {#each app.cloud.actions as action, index (index)}
    {const unavailable = $derived(action !== null && !isAction(action))}
    <label>
      Button {index + 1}
      <select
        value={action ?? ''}
        disabled={saving || unavailable || app.cloud.phase !== 'signedIn'}
        onchange={event => {
          const value = event.currentTarget.value
          event.currentTarget.value = action ?? ''
          void save({ index, action: isAction(value) ? value : null })
        }}
      >
        <option value="">None</option>
        {#if unavailable}<option value={action}>On other devices</option>{/if}
        {#each Object.entries(actionNames) as [id, name] (id)}
          <option value={id}>{name}</option>
        {/each}
      </select>
    </label>
  {/each}
  {#if app.cloud.phase !== 'signedIn'}
    <p class="dim">Sign in to iCloud to change your buttons.</p>
  {:else}
    <button class="text-button" disabled={saving} onclick={() => save('reset')}>Reset to Defaults</button>
  {/if}
  {#if problem}<p role="alert">{problem}</p>{/if}
</Dialog>

<style>
  label {
    display: flex;
    justify-content: space-between;
    align-items: center;
    margin-top: 14px;
  }

  select { max-width: 68%; }
  button, [role='alert'] { margin-top: 18px; }
</style>
