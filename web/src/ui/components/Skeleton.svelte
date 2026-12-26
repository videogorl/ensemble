<script lang="ts">
  let { shape }: { shape: 'grid' | 'circles' | 'rows' | 'detail' } = $props()
</script>

{#snippet rows(count: number)}
  <div class="rows">
    {#each { length: count } as _}<span><i></i><b></b></span>{/each}
  </div>
{/snippet}

<div class="skeleton" role="status">
  <span class="visually-hidden">Loading</span>
  {#if shape === 'rows'}
    {@render rows(12)}
  {:else if shape === 'detail'}
    <div class="hero"><i></i><span><b></b><b></b></span></div>
    {@render rows(8)}
  {:else}
    <div class={['grid', { circles: shape === 'circles' }]}>
      {#each { length: 18 } as _}<span><i></i><b></b></span>{/each}
    </div>
  {/if}
</div>

<style>
  .skeleton {
    max-height: calc(100dvh - 180px);
    overflow: hidden;
    animation: appear 0.3s 0.2s both;
  }

  i,
  b {
    display: block;
    border-radius: 8px;
    background: var(--fill);
  }

  b {
    height: 12px;
  }

  .grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(136px, 1fr));
    gap: 30px 16px;
  }

  .grid i {
    aspect-ratio: 1;
    border-radius: 12px;
  }

  .grid.circles i {
    border-radius: 50%;
  }

  .grid b {
    width: 70%;
    margin-top: 12px;
  }

  .rows span {
    display: flex;
    gap: 12px;
    align-items: center;
    height: 50px;
  }

  .rows i {
    width: 36px;
    height: 36px;
  }

  .rows b {
    width: 40%;
  }

  .hero {
    display: flex;
    flex-wrap: wrap;
    gap: 24px;
    align-items: end;
    margin-bottom: 24px;
  }

  .hero i {
    width: 212px;
    height: 212px;
    border-radius: 14px;
  }

  .hero span {
    display: grid;
    gap: 10px;
    width: 220px;
  }

  .hero b {
    height: 20px;
  }

  @media (min-width: 768px) {
    .grid {
      grid-template-columns: repeat(auto-fill, minmax(160px, 1fr));
    }
  }

  @keyframes appear {
    from {
      opacity: 0;
    }
  }
</style>
