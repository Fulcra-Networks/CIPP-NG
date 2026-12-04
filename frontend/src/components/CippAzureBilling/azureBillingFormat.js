// Shared display helpers for the Azure Billing pages.

const moneyFormat = new Intl.NumberFormat('en-US', {
  style: 'currency',
  currency: 'USD',
})

export const formatMoney = (value) =>
  value === null ||
  value === undefined ||
  value === '' ||
  Number.isNaN(Number(value))
    ? ''
    : moneyFormat.format(Number(value))

// 'yyyy-MM' -> 'November 2026'
export const formatMonth = (month) => {
  const match = /^(\d{4})-(\d{2})$/.exec(`${month ?? ''}`)
  if (!match) return `${month ?? ''}`
  return new Date(
    Date.UTC(Number(match[1]), Number(match[2]) - 1, 1)
  ).toLocaleString('en-US', {
    month: 'long',
    year: 'numeric',
    timeZone: 'UTC',
  })
}

// The last finished months, newest first, as 'yyyy-MM'.
export const finishedMonths = (count, now = new Date()) =>
  Array.from({ length: count }, (_, index) => {
    const date = new Date(
      Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1 - index, 1)
    )
    return `${date.getUTCFullYear()}-${String(date.getUTCMonth() + 1).padStart(2, '0')}`
  })

// One plain-English state for a month row from ListAzureBillingRuns.
export const monthState = (run) => {
  if (!run) return 'Not fetched'
  if (run.sentSource === 'Legacy') return 'Billed by the old billing tool'
  if (run.sendState === 'Sent') return 'Sent to Autotask'
  if (run.sendState === 'Partial') return 'Partly sent: some charges failed'
  if (run.sendState === 'Sending') return 'Sending to Autotask'
  if (run.fetchState === 'Requested') return 'Fetching from Arrow'
  if (run.fetchState === 'Failed') return 'Fetch failed'
  if (run.fetchState === 'Ready') return 'Ready to review'
  return 'Not fetched'
}

// How a resource group resolves (Get-AzureBillingMappedCharges status), in plain words.
export const groupState = {
  Mapped: 'To send',
  Unmapped: 'Not mapped',
  Excluded: 'Excluded',
  Disabled: 'Customer turned off',
  Informational: 'Marketplace (not billed here)',
}

// Builds stable cellRenderers that show the given columns as money.
export const moneyCellRenderers = (columns) =>
  Object.fromEntries(
    columns.map((column) => [column, (row) => formatMoney(row[column])])
  )
