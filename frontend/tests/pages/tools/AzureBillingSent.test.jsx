import React from 'react'
import { describe, it, expect, vi } from 'vitest'
import { act } from '@testing-library/react'
import { renderWithProviders } from '../../test-utils'
import Page from '../../../src/pages/tools/azure-billing/sent'
import { api, getResult } from '../../mocks/api-call'

vi.mock('../../../src/api/ApiCall', async () =>
  (await import('../../mocks/api-call')).apiCallMock()
)
let pageProps
vi.mock('../../../src/components/CippComponents/CippTablePage', () => ({
  CippTablePage: (props) => {
    pageProps = props
    return null
  },
}))

const charges = [
  {
    month: '2026-11',
    source: 'NG',
    status: 'Sent',
    customerRef: 'A',
    group: 'WEB',
    cost: 10,
    price: 12.5,
  },
  {
    month: '2026-11',
    source: 'NG',
    status: 'Failed',
    customerRef: 'A',
    group: 'APP',
    cost: 1,
    price: 2,
  },
  {
    month: '2026-10',
    source: 'Legacy',
    status: 'Sent',
    customerRef: 'A',
    group: 'WEB',
    cost: 5,
    price: 6,
  },
  {
    month: '2026-10',
    source: 'Legacy',
    status: 'Sent',
    customerRef: 'B',
    group: 'WEB',
    cost: 5,
    price: 6,
  },
]

describe('Azure Billing sent page', () => {
  it('opens on the latest month, and totals follow the month and sender picked', () => {
    api.get = getResult({ data: charges })
    renderWithProviders(<Page />)
    expect(pageProps.data).toHaveLength(2)
    const summary = () => pageProps.tableFilter.props
    expect(summary().month).toBe('2026-11')
    expect(summary().months).toEqual(['2026-11', '2026-10'])
    expect(summary().totals).toMatchObject({
      count: 1,
      price: 12.5,
      failedCount: 1,
      failedPrice: 2,
    })

    act(() => summary().setMonth('all'))
    expect(pageProps.data).toHaveLength(4)
    act(() => summary().setSource('Legacy'))
    expect(pageProps.data).toHaveLength(2)
    expect(summary().totals).toMatchObject({
      count: 2,
      customers: 2,
      groups: 2,
      cost: 10,
      price: 12,
    })
    expect(pageProps.data[0].sentBy).toBe('Old billing tool')
  })
})
