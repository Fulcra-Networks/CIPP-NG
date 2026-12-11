import React from 'react'
import { describe, it, expect, vi } from 'vitest'
import { screen } from '@testing-library/react'
import { renderWithProviders } from '../../test-utils'
import { CippContractReviewSchedule } from '../../../src/components/CippContractReview/CippContractReviewSchedule'
import { api, getResult } from '../../mocks/api-call'

vi.mock('../../../src/api/ApiCall', async () =>
  (await import('../../mocks/api-call')).apiCallMock()
)
vi.mock('../../../src/utils/permissions', () => ({
  PermissionButton: ({ children, onClick }) => (
    <button onClick={onClick}>{children}</button>
  ),
}))

const schedule = (tasks) =>
  getResult({
    data: { dayOfMonth: 20, ticket: {}, tasks, months: [] },
    isFetchedAfterMount: true,
    dataUpdatedAt: 1,
  })
const empty = getResult({ data: {} })

describe('Monthly review card', () => {
  it('explains why the task is set to one tenant and runs daily', () => {
    const result = schedule([])
    api.get = (opts) =>
      opts.queryKey === 'ContractReviewSchedule' ? result : empty
    renderWithProviders(<CippContractReviewSchedule />)
    expect(screen.getByText(/one ticket per client/)).toBeInTheDocument()
    expect(
      screen.getByText(/It always covers every linked client/)
    ).toBeInTheDocument()
    expect(
      screen.getByText(
        /runs every day and only starts the review on the review day/
      )
    ).toBeInTheDocument()
  })

  it('offers Create schedule when there is no task', () => {
    const result = schedule([])
    api.get = (opts) =>
      opts.queryKey === 'ContractReviewSchedule' ? result : empty
    renderWithProviders(<CippContractReviewSchedule />)
    expect(
      screen.getByText(/no scheduler task for the monthly review/)
    ).toBeInTheDocument()
    expect(
      screen.getByRole('button', { name: 'Create schedule' })
    ).toBeInTheDocument()
    expect(
      screen.getByRole('button', { name: 'Send test ticket' })
    ).toBeInTheDocument()
  })

  it('shows the task with a link to it, and warns about an All Tenants task', () => {
    const result = schedule([
      {
        id: 'task-1',
        name: 'Contract Review (monthly)',
        tenant: 'AllTenants',
        multiTenant: true,
        recurrence: '1d',
        state: 'Planned',
        disabled: false,
        nextRun: '2030-03-20T14:00:00Z',
        lastRun: '',
        lastResult: 'Not due: the next contract review runs on 2030-03-20.',
      },
    ])
    api.get = (opts) =>
      opts.queryKey === 'ContractReviewSchedule' ? result : empty
    renderWithProviders(<CippContractReviewSchedule />)
    expect(
      screen.queryByRole('button', { name: 'Create schedule' })
    ).not.toBeInTheDocument()
    expect(
      screen.getByRole('link', { name: 'Open in the scheduler' })
    ).toHaveAttribute('href', '/cipp/scheduler/task?id=task-1')
    expect(screen.getByText(/It does not review anything/)).toBeInTheDocument()
    expect(
      screen.getByText(/Not due: the next contract review/)
    ).toBeInTheDocument()
  })
})
