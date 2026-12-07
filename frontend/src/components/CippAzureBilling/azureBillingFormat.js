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

// The two markup formulas a customer can use (D-047). Matches Get-AzureBillingPrice.
export const markupMethods = [
  {
    value: 'add',
    label: 'Add on top: sell × (1 + markup %)',
    short: 'added on top',
  },
  {
    value: 'recover',
    label: 'Recover a tax on the price: sell ÷ (1 − markup %)',
    short: 'tax recovered',
  },
]

// The price for a sell amount, rounded to the cent; null when the formula has no answer.
export const markupPrice = (sell, markupPct, method = 'add') => {
  const rate = Number(markupPct || 0) / 100
  if (Number.isNaN(rate) || rate < 0) return null
  const raw =
    method === 'recover'
      ? rate >= 1
        ? null
        : Number(sell) / (1 - rate)
      : Number(sell) * (1 + rate)
  return raw === null ? null : Math.round((raw + Number.EPSILON) * 100) / 100
}

// '10% (tax recovered)'
export const formatMarkup = (markupPct, method) =>
  `${markupPct ?? 0}%${
    Number(markupPct || 0) > 0
      ? ` (${markupMethods.find((item) => item.value === method)?.short ?? 'added on top'})`
      : ''
  }`

// Who sent a charge to Autotask (ListAzureBillingSentCharges source).
export const sentSource = {
  NG: 'CIPP-NG',
  Legacy: 'Old billing tool',
}

// One row per charge sent to Autotask (ListAzureBillingSentCharges), in display form.
export const toSentRow = (charge) => ({
  ...charge,
  monthName: formatMonth(charge.month),
  company:
    charge.companyName ||
    (charge.companyId ? `Company ${charge.companyId}` : ''),
  contract:
    charge.contractName ||
    (charge.contractId ? `Contract ${charge.contractId}` : ''),
  sentBy: sentSource[charge.source] ?? charge.source,
  markupFormula:
    markupMethods.find((item) => item.value === charge.markupMethod)?.label ??
    '',
  // The old tool kept no Autotask id.
  autotaskChargeId: charge.autotaskChargeId ?? '',
})

// Totals of sent charges: those Autotask has (status Sent), with their distinct customers and
// resource groups, and those that failed.
// Summed in cents so many rows don't drift.
export const sentTotals = (rows = []) => {
  const totals = { count: 0, cost: 0, price: 0, failedCount: 0, failedPrice: 0 }
  const customers = new Set()
  const groups = new Set()
  for (const row of rows) {
    const cost = Math.round(Number(row.cost || 0) * 100)
    const price = Math.round(Number(row.price || 0) * 100)
    if (row.status === 'Sent') {
      totals.count += 1
      customers.add(row.customerRef ?? row.customer)
      // A summed charge counts as one resource group.
      groups.add(`${row.customerRef ?? row.customer}|${row.group}`)
      totals.cost += cost
      totals.price += price
    } else if (row.status === 'Failed') {
      totals.failedCount += 1
      totals.failedPrice += price
    }
  }
  totals.customers = customers.size
  totals.groups = groups.size
  totals.cost /= 100
  totals.price /= 100
  totals.failedPrice /= 100
  return totals
}
