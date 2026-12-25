const palettes = [
  ['#0e3b4a', '#f2b36b', '#e8653f'],
  ['#b5312c', '#f6d7a7', '#5b1220'],
  ['#171a3a', '#6e7bff', '#f5e663'],
  ['#1f4d33', '#a9d18e', '#f3efd9'],
  ['#f08a4b', '#ffe0b5', '#c43e55'],
  ['#51306b', '#d9a7e8', '#f7f1ff'],
  ['#d8d4ca', '#40464f', '#a3664a'],
  ['#e8467c', '#ffd3df', '#3c1b52'],
  ['#29434e', '#87b7c4', '#f0e2c4'],
  ['#e3b23c', '#fff4d2', '#40531b'],
  ['#10243f', '#3f8fb8', '#d7f0f2'],
  ['#7a3b2e', '#e9b99b', '#fdf3e6'],
  ['#22262b', '#d94f30', '#e9e4da'],
  ['#3a1d5c', '#f29ac0', '#ffd89c'],
  ['#7c8c4a', '#e9ecc6', '#2c3a1c'],
]

type Motif = (shift: number, base: string, light: string, bold: string) => string

const motifs: Motif[] = [
  (shift, _base, light, bold) =>
    `<circle cx="${40 + (shift % 40)}" cy="46" r="24" fill="${light}"/>` +
    [0, 1, 2, 3]
      .map(
        (n) =>
          `<path d="M0 ${62 + n * 11}Q25 ${52 + n * 11} 50 ${62 + n * 11}T100 ${62 + n * 11}V100H0Z" fill="${bold}" opacity="${0.28 + n * 0.18}"/>`,
      )
      .join(''),
  (shift, base, light, bold) =>
    [44, 33, 22, 11]
      .map(
        (radius, n) =>
          `<circle cx="${50 + ((shift % 9) - 4) * n}" cy="${40 + n * 6}" r="${radius}" fill="${n % 2 ? base : n ? bold : light}"/>`,
      )
      .join(''),
  (shift, _base, light, bold) =>
    Array.from(
      { length: 6 },
      (_, n) =>
        `<rect x="${8 + n * 15}" y="${20 + ((n * 23 + shift) % 45)}" width="9" height="80" fill="${n % 3 ? light : bold}"/>`,
    ).join(''),
  (shift, _base, light, bold) =>
    [0, 1, 2]
      .map(
        (n) =>
          `<path d="M${20 + n * 30} 100C${n * 30} 70 ${5 + n * 30} 35 ${22 + n * 30} ${10 + ((n * 9 + shift) % 26)}C${42 + n * 30} 40 ${40 + n * 30} 72 ${20 + n * 30} 100Z" fill="${n % 2 ? bold : light}"/>`,
      )
      .join(''),
  (shift, _base, light, bold) =>
    [0, 1, 2, 3, 4]
      .map(
        (n) =>
          `<path d="M-5 ${95 - n * 18}A${60 + (shift % 30)} 60 0 0 1 ${105 - n * 8} ${95 - n * 8}" stroke="${n % 2 ? light : bold}" stroke-width="7" fill="none"/>`,
      )
      .join(''),
  (shift, _base, light, bold) =>
    Array.from(
      { length: 25 },
      (_, n) =>
        `<circle cx="${14 + (n % 5) * 18}" cy="${14 + Math.floor(n / 5) * 18}" r="${2 + ((n * 5 + shift) % 7)}" fill="${n % 4 ? light : bold}"/>`,
    ).join(''),
]

export function coverURL(seed: number) {
  const [base, light, bold] = palettes[(seed * 7) % palettes.length]
  const drawing = motifs[seed % motifs.length](seed * 13, base, light, bold)
  return `data:image/svg+xml,${encodeURIComponent(
    `<svg xmlns="http://www.w3.org/2000/svg" width="600" height="600" viewBox="0 0 100 100"><rect width="100" height="100" fill="${base}"/>${drawing}</svg>`,
  )}`
}
