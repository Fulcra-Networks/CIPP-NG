import React from 'react'
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import { act, screen } from '@testing-library/react'
import { renderWithProviders } from '../../test-utils'
import Page from '../../../src/pages/tools/azure-billing/month'

// Each ApiPostCall keeps its own result; mutate answers from `respond` by URL.
let respond
const calls = []
vi.mock('../../../src/api/ApiCall', async () => {
  const { useState } = await import('react')
  return {
    ApiPostCall: () => {
      const [state, setState] = useState({})
      return {
        ...state,
        mutate: (request) => {
          calls.push(request.url)
          const { status = 200, data } = respond(request)
          setState(
            status >= 400
              ? { isError: true, error: { response: { status, data } } }
              : { isSuccess: true, data: { data } }
          )
        },
      }
    },
    ApiGetCall: () => ({ isSuccess: false }),
  }
})
vi.mock('next/router', () => ({
  useRouter: () => ({ query: { month: '2026-11' }, push: vi.fn() }),
}))
vi.mock('../../../src/components/CippComponents/CippApiDialog', () => ({
  CippApiDialog: () => null,
}))
vi.mock('../../../src/components/CippComponents/CippHead', () => ({
  CippHead: () => null,
}))
vi.mock('../../../src/components/CippTable/CippDataTable', () => ({
  CippDataTable: ({ title, data }) => (
    <div>
      {title}: {data.length} rows
    </div>
  ),
}))
vi.mock('../../../src/components/CippCards/CippPropertyListCard', () => ({
  CippPropertyListCard: ({ title, propertyItems }) => (
    <div>
      {title}
      {propertyItems.map((item) => (
        <div key={item.label}>
          {item.label}: {`${item.value}`}
        </div>
      ))}
    </div>
  ),
}))
vi.mock('../../../src/utils/permissions', () => ({
  PermissionButton: ({ requiredPermissions, children, ...props }) => (
    <button {...props}>{children}</button>
  ),
}))

const run = (overrides = {}) => ({
  fetchState: 'Ready',
  sendState: 'None',
  usageMax: '2026-11-30',
  reachesMonthEnd: true,
  totalsStable: true,
  sellTotal: 100,
  buyTotal: 80,
  ...overrides,
})
const review = (runOverrides = {}, testMode = { enabled: false }) => ({
  month: '2026-11',
  previousMonth: '2026-10',
  testMode,
  run: run(runOverrides),
  totals: { chargeCount: 1, unmappedSell: 0, statusCounts: { Mapped: 1 } },
  charges: [
    { status: 'Mapped' },
    { status: 'Unmapped', customer: 'Two', sell: 5 },
  ],
  sendCharges: [
    { customer: 'One', chargeName: 'Azure - RG', price: 110, cost: 80 },
  ],
  comparison: [],
})
const answer = (status, reviewBody) => (request) =>
  request.url === '/api/ExecAzureBillingFetchStatus'
    ? status
    : { data: reviewBody }

beforeEach(() => {
  calls.length = 0
})
afterEach(() => {
  vi.useRealTimers()
})

describe('Azure Billing month page', () => {
  it('offers the first fetch when the month was never fetched', () => {
    respond = answer({ status: 404, data: { Results: 'No fetch' } })
    renderWithProviders(<Page />)
    expect(screen.getByText(/has not been fetched from Arrow yet/)).toBeTruthy()
    expect(
      screen.getByRole('button', { name: 'Fetch from Arrow' })
    ).toBeTruthy()
    expect(screen.queryByRole('button', { name: 'Fetch again' })).toBeNull()
  })

  it('checks on a fetch in progress once per PollSeconds, never overlapping', () => {
    vi.useFakeTimers()
    respond = answer({
      data: {
        Run: run({ fetchState: 'Requested' }),
        Exports: [{ RowKey: 'L1', status: 'Requested' }],
        PollSeconds: 20,
      },
    })
    renderWithProviders(<Page />)
    expect(calls).toEqual(['/api/ExecAzureBillingFetchStatus'])
    act(() => vi.advanceTimersByTime(19000))
    expect(calls.length).toBe(1)
    act(() => vi.advanceTimersByTime(1000))
    expect(calls.length).toBe(2)
    expect(screen.getByText(/In progress: 0 of 1 files done/)).toBeTruthy()
  })

  it('holds back a real send until a second fetch confirms the totals', () => {
    respond = answer(
      {
        data: {
          Run: run({ totalsStable: false }),
          Exports: [],
          PollSeconds: 20,
        },
      },
      review({ totalsStable: false })
    )
    renderWithProviders(<Page />)
    expect(calls).toContain('/api/ExecGetAzureBillingCharges')
    expect(
      screen.getByRole('button', { name: 'Send to Autotask' }).disabled
    ).toBe(true)
    expect(screen.getByText(/The totals are not confirmed yet/)).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Fetch again' })).toBeTruthy()
    expect(screen.getByText('Charges to send: 1 rows')).toBeTruthy()
    expect(screen.getByText('Not sent: 1 rows')).toBeTruthy()
  })

  it('allows a test send whatever the checks say, and says where it goes', () => {
    respond = answer(
      {
        data: {
          Run: run({ totalsStable: false }),
          Exports: [],
          PollSeconds: 20,
        },
      },
      review(
        { totalsStable: false },
        { enabled: true, contractId: 42, sendState: null }
      )
    )
    renderWithProviders(<Page />)
    expect(screen.getByRole('button', { name: 'Test send' }).disabled).toBe(
      false
    )
    expect(screen.getByText(/Test mode is on/).textContent).toContain(
      'test contract 42'
    )
    expect(screen.queryByRole('button', { name: 'Clear test send' })).toBeNull()
  })

  it.each([
    ['the old tool billed', { sentSource: 'Legacy', sendState: 'Sent' }, false],
    [
      'the old tool billed, in test mode',
      { sentSource: 'Legacy', sendState: 'Sent' },
      true,
    ],
    ['CIPP sent, in test mode', { sendState: 'Sent' }, true],
  ])(
    'offers no fetch, send or test send for a month %s',
    (_, runOverrides, testModeOn) => {
      respond = answer(
        { data: { Run: run(), Exports: [], PollSeconds: 20 } },
        review(runOverrides, { enabled: testModeOn, contractId: 42 })
      )
      renderWithProviders(<Page />)
      expect(screen.queryByRole('button', { name: 'Fetch again' })).toBeNull()
      expect(
        screen.queryByRole('button', { name: 'Send to Autotask' })
      ).toBeNull()
      expect(screen.queryByRole('button', { name: 'Test send' })).toBeNull()
    }
  )

  it('says why a month the old tool billed cannot be sent', () => {
    respond = answer(
      { data: { Run: run(), Exports: [], PollSeconds: 20 } },
      review({ sentSource: 'Legacy', sendState: 'Sent' })
    )
    renderWithProviders(<Page />)
    expect(
      screen.getByText('This month was billed by the old billing tool.')
    ).toBeTruthy()
  })

  it('offers no test send for a partly sent month, only the real retry', () => {
    respond = answer(
      { data: { Run: run(), Exports: [], PollSeconds: 20 } },
      review({ sendState: 'Partial' }, { enabled: true, contractId: 42 })
    )
    renderWithProviders(<Page />)
    expect(screen.queryByRole('button', { name: 'Test send' })).toBeNull()
  })
})
