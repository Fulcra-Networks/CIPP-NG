// Shared display helpers for the Contract Review pages.

export const sections = [
  'User Service Review',
  'PC Service Review',
  'Devices not on contract',
  'License Review',
]

export const statuses = ['Mismatch', 'Review', 'Error', 'Info', 'OK']

// A run still marked running after two hours stopped without finishing.
export const runState = (run) => {
  if (!run) return ''
  if (run.state === 'Running') {
    const started = Date.parse(run.startedAt ?? '')
    if (!Number.isNaN(started) && Date.now() - started > 2 * 60 * 60 * 1000)
      return 'Did not finish'
    return 'Running'
  }
  return run.state ?? ''
}

export const formatDateTime = (value) => {
  const parsed = Date.parse(value ?? '')
  return Number.isNaN(parsed) ? '' : new Date(parsed).toLocaleString()
}

// Unix seconds from the date picker -> 'yyyy-MM-dd' in local time.
export const toDateOnly = (seconds) => {
  if (!seconds) return ''
  const date = new Date(Number(seconds) * 1000)
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`
}
