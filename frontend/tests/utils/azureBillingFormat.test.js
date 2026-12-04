import { describe, it, expect } from 'vitest'
import {
  finishedMonths,
  formatMoney,
  formatMonth,
  monthState,
} from '../../src/components/CippAzureBilling/azureBillingFormat'

describe('azureBillingFormat', () => {
  it('formats money and leaves missing values blank', () => {
    expect(formatMoney(1929.321)).toBe('$1,929.32')
    expect(formatMoney(null)).toBe('')
    expect(formatMoney('x')).toBe('')
  })

  it('names a month and lists finished months across a year end', () => {
    expect(formatMonth('2026-11')).toBe('November 2026')
    expect(finishedMonths(3, new Date(Date.UTC(2027, 0, 15)))).toEqual([
      '2026-12',
      '2026-11',
      '2026-10',
    ])
  })

  it('puts sending ahead of fetching, and the old tool ahead of both', () => {
    expect(monthState({ sentSource: 'Legacy', sendState: 'Sent' })).toBe(
      'Billed by the old billing tool'
    )
    expect(monthState({ fetchState: 'Ready', sendState: 'Partial' })).toBe(
      'Partly sent: some charges failed'
    )
    expect(monthState({ fetchState: 'Requested', sendState: 'None' })).toBe(
      'Fetching from Arrow'
    )
  })
})
