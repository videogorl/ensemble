<script lang="ts">
  interface Props {
    label: string
    value: number
    max: number
    step?: number
    valueText?: string
    disabled?: boolean
    decorated?: boolean
    oninput: (value: number) => void
    onchange?: (value: number) => void
  }

  let { label, value, max, step = 1, valueText, disabled = false, decorated = false, oninput, onchange }: Props = $props()
  const share = $derived(max > 0 ? Math.min(100, (value / max) * 100) : 0)
</script>

<input
  type="range"
  min="0"
  {max}
  {step}
  {value}
  {disabled}
  class={{ decorated }}
  aria-label={label}
  aria-valuetext={valueText}
  style:--share="{share}%"
  oninput={(event) => oninput(event.currentTarget.valueAsNumber)}
  onchange={(event) => onchange?.(event.currentTarget.valueAsNumber)}
/>

<style>
  input {
    --track: linear-gradient(
      to right,
      var(--range-fill, var(--accent-text)) var(--share),
      var(--range-rest, var(--fill-strong)) var(--share)
    );
    display: block;
    width: 100%;
    height: 24px;
    margin: 0;
    background: none;
    appearance: none;
    cursor: pointer;
  }

  input.decorated {
    --track: transparent;
  }

  input::-webkit-slider-runnable-track {
    height: 5px;
    border-radius: 3px;
    background: var(--track);
  }

  input::-moz-range-track {
    height: 5px;
    border-radius: 3px;
    background: var(--track);
  }

  input::-webkit-slider-thumb {
    width: 13px;
    height: 13px;
    margin-top: -4px;
    border: 0;
    border-radius: 50%;
    background: var(--range-fill, var(--accent-text));
    opacity: var(--thumb, 0);
    appearance: none;
  }

  input::-moz-range-thumb {
    width: 13px;
    height: 13px;
    border: 0;
    border-radius: 50%;
    background: var(--range-fill, var(--accent-text));
    opacity: var(--thumb, 0);
  }

  input:hover,
  input:active,
  input:focus-visible {
    --thumb: 1;
  }

  input:focus-visible {
    border-radius: 6px;
    outline-color: var(--focus-ring, var(--accent-text));
  }
</style>
