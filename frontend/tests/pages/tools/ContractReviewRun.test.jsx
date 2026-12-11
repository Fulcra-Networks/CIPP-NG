import React from 'react'
import { describe, it, expect, vi, beforeEach } from 'vitest'
import { fireEvent, screen } from '@testing-library/react'
import { renderWithProviders } from '../../test-utils'
import Page from '../../../src/pages/tools/contract-review/run'
import { api, getResult } from '../../mocks/api-call'

const runId = '2510000000000000000'
vi.mock('next/router', () => ({
  useRouter: () => ({ query: { runId: '2510000000000000000' }, push: vi.fn() }),
}))
vi.mock('../../../src/api/ApiCall', async () =>
  (await import('../../mocks/api-call')).apiCallMock()
)
let allowed
vi.mock('../../../src/hooks/use-permissions', () => ({
  usePermissions: () => ({ checkPermissions: () => allowed }),
}))
let tables
vi.mock('../../../src/components/CippTable/CippDataTable', () => ({
  CippDataTable: (props) => {
    tables[props.title] = props
    return null
  },
}))

const finding = (findingKey, more) => ({
  runId,
  findingKey,
  section: 'Device Review',
  status: 'Review',
  change: 'Still open',
  changed: false,
  gone: false,
  acknowledged: false,
  previousRunAt: '2030-01-01T00:00:00Z',
  ...more,
})
const runs = getResult({ data: [{ runId, state: 'Complete' }] })
const findings = getResult({
  data: [
    finding('a', { status: 'Mismatch', change: 'New' }),
    finding('b', {
      acknowledged: true,
      acknowledgedReason: 'Agreed',
      acknowledgedBy: 'someone',
    }),
    finding('c', { change: 'Resolved', gone: true }),
    finding('d', { status: 'Error', change: 'New' }),
  ],
})
const rowsShown = () => tables['Device Review'].data.map((r) => r.findingKey)
const visible = (row) =>
  tables['Device Review'].actions
    .filter((action) => action.condition(row) && !action.hideCondition(row))
    .map((action) => action.label)

describe('Contract Review findings page', () => {
  beforeEach(() => {
    allowed = true
    tables = {}
    api.get = (opts) =>
      opts.url === '/api/ListContractReviewRuns' ? runs : findings
  })

  it('takes acknowledged findings off the list, says so, and shows them on request', () => {
    renderWithProviders(<Page />)
    expect(rowsShown()).toEqual(['a', 'd'])
    expect(
      screen.getByText(/1 acknowledged finding is not listed/)
    ).toBeTruthy()
    expect(
      screen.getByText(/2 new, 1 still open, 1 resolved, since the run of/)
    ).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: 'Show' }))
    expect(rowsShown()).toEqual(['b'])
    expect(tables['Device Review'].data[0].acknowledgement).toMatch(/^Agreed/)
  })

  it('offers to acknowledge or undo, but not an error or a resolved finding', () => {
    renderWithProviders(<Page />)
    const [a, d] = tables['Device Review'].data
    expect(visible(a)).toEqual(['Acknowledge'])
    expect(visible(d)).toEqual([])
    expect(visible({ ...a, gone: true })).toEqual([])
    expect(visible({ ...a, acknowledged: true })).toEqual([
      'Remove acknowledgement',
    ])
    allowed = false
    renderWithProviders(<Page />)
    expect(visible(a)).toEqual([])
  })
})
