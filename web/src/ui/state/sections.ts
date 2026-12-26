export interface Section {
  letter: string
  offset: number
}

function initial(text = '') {
  const key = text.replace(/^(the |an? )?["'()[\]]*/i, '').normalize('NFKD')
  const letter = key.charAt(0).toUpperCase()
  return /^[A-Z]$/.test(letter) ? letter : '#'
}

export function sections<Row>(rows: Row[], field: (row: Row) => string | undefined, reversed: boolean) {
  const grouped = Map.groupBy(rows, row => initial(field(row)))
  const letters = [...grouped.keys()].filter(letter => letter !== '#').sort()
  if (reversed) letters.reverse()
  if (grouped.has('#')) letters.push('#')
  const index: Section[] = []
  const ordered: Row[] = []
  for (const letter of letters) {
    index.push({ letter, offset: ordered.length })
    for (const row of grouped.get(letter)!) ordered.push(row)
  }
  return { rows: ordered, index }
}
