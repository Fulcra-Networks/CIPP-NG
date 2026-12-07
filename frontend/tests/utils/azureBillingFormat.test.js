import { describe, it, expect } from 'vitest'
import {
  finishedMonths,
  formatMarkup,
  formatMoney,
  markupPrice,
  formatMonth,
  monthState,
  sentTotals,
  toSentRow,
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

describe('markupPrice', () => {
  it('adds exactly the markup on top, or recovers a tax of it on the price', () => {
    expect(markupPrice(100, 10, 'add')).toBe(110)
    expect(markupPrice(100, 10, 'recover')).toBe(111.11)
    expect(markupPrice(100, 0, 'recover')).toBe(100)
    expect(markupPrice(1234.56, 10)).toBe(1358.02)
    expect(markupPrice(100, 100, 'recover')).toBeNull()
  })

  it('names the formula only when there is a markup', () => {
    expect(formatMarkup(10, 'recover')).toBe('10% (tax recovered)')
    expect(formatMarkup(10)).toBe('10% (added on top)')
    expect(formatMarkup(0, 'recover')).toBe('0%')
  })
})

describe('toSentRow', () => {
  it('names the month, contract and sender, with ids when names are missing', () => {
    expect(
      toSentRow({
        month: '2026-11',
        source: 'NG',
        companyId: 10,
        contractId: 20,
        contractName: 'Hosting',
        markupMethod: 'recover',
        autotaskChargeId: '5114',
      })
    ).toMatchObject({
      monthName: 'November 2026',
      company: 'Company 10',
      contract: 'Hosting',
      sentBy: 'CIPP-NG',
      markupFormula: 'Recover a tax on the price: sell ÷ (1 − markup %)',
      autotaskChargeId: '5114',
    })
    expect(
      toSentRow({ month: '2025-08', source: 'Legacy', contractId: 20 })
    ).toMatchObject({
      sentBy: 'Old billing tool',
      company: '',
      contract: 'Contract 20',
      markupFormula: '',
      autotaskChargeId: '',
    })
  })
})

describe('sentTotals', () => {
  it('adds sent charges to the cent and counts failed ones apart', () => {
    expect(
      sentTotals([
        {
          status: 'Sent',
          customerRef: 'A',
          group: 'WEB',
          cost: 0.1,
          price: 0.2,
        },
        {
          status: 'Sent',
          customerRef: 'A',
          group: 'APP',
          cost: 0.2,
          price: 0.1,
        },
        { status: 'Sent', customerRef: 'B', group: 'WEB', cost: 0, price: 0 },
        { status: 'Sent', customerRef: 'B', group: 'WEB', cost: 0, price: 0 },
        { status: 'Failed', customerRef: 'C', group: 'X', cost: 5, price: 6.5 },
        { status: 'Pending', customerRef: 'D', cost: 1, price: 1 },
      ])
    ).toEqual({
      count: 4,
      customers: 2,
      groups: 3,
      cost: 0.3,
      price: 0.3,
      failedCount: 1,
      failedPrice: 6.5,
    })
    expect(sentTotals()).toMatchObject({ count: 0, price: 0 })
  })
})
