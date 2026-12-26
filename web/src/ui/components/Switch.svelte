<script lang="ts">
  interface Props {
    label: string
    checked: boolean
    onchange: (checked: boolean) => void
  }

  let { label, checked, onchange }: Props = $props()
</script>

<button role="switch" aria-checked={checked} aria-label={label} onclick={() => onchange(!checked)}>
  <span></span>
</button>

<style>
  button {
    position: relative;
    flex: none;
    width: 46px;
    height: 28px;
    padding: 3px;
    border-radius: 14px;
    background: var(--control-line);
    transition: background 0.2s;
  }

  button::after {
    content: '';
    position: absolute;
    inset: -8px 0;
  }

  span {
    display: block;
    width: 22px;
    height: 22px;
    border-radius: 50%;
    background: #fff;
    box-shadow: 0 1px 3px #0000004d;
    transition: transform 0.2s var(--ease-out);
  }

  [aria-checked='true'] {
    background: var(--accent-fill);
  }

  [aria-checked='true'] span {
    transform: translateX(18px);
  }
</style>
