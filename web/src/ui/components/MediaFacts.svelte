<script lang="ts">
  let { fields }: { fields: [string, string | number | undefined][] } = $props()
</script>

<dl>
  {#each fields as [label, value] (label)}
    {#if value !== undefined && value !== ''}
      <dt class="dim">{label}</dt>
      <dd>{value}</dd>
    {/if}
  {/each}
</dl>

<style>
  dl {
    display: grid;
    grid-template-columns: minmax(76px, max-content) minmax(0, 1fr);
    gap: 6px 14px;
    margin: 0;
  }

  dd {
    margin: 0;
    overflow-wrap: anywhere;
  }

  dl:empty { display: none; }
</style>
