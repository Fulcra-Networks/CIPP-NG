import React from 'react'
import { describe, it, expect, vi } from 'vitest'
import { screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { renderWithProviders } from '../../test-utils'
import { ApiGetCall } from '../../../src/api/ApiCall'
import Page from '../../../src/pages/tools/contract-review/settings'

const api = vi.hoisted(() => ({ mutate: vi.fn(), settings: {} }))

vi.mock('../../../src/layouts/index', () => ({
  Layout: ({ children }) => children,
}))
vi.mock('../../../src/layouts/TabbedLayout', () => ({
  TabbedLayout: ({ children }) => children,
}))
vi.mock('../../../src/api/ApiCall', () => {
  const idle = {
    isSuccess: false,
    isFetching: false,
    isError: false,
    data: undefined,
  }
  return {
    ApiGetCall: vi.fn(({ queryKey }) =>
      queryKey === 'ContractReviewSettings'
        ? { ...idle, ...api.settings }
        : idle
    ),
    ApiPostCall: () => ({ ...idle, isIdle: true, mutate: api.mutate }),
    ApiGetCallWithPagination: () => ({
      ...idle,
      fetchNextPage: () => {},
      refetch: () => {},
    }),
  }
})

const data = {
  ciCategoryIds: [7],
  licenseNotes: [{ match: '*Storage*', note: 'Not per user.' }],
  sopUrl: 'https://docs.example/sop',
  ncentralDeviceClasses: ['Laptop - Windows'],
}

describe('Contract Review settings', () => {
  it.each([
    ['loading', {}],
    [
      'only cached from an earlier visit',
      { isSuccess: true, data, isFetchedAfterMount: false },
    ],
    ['not readable', { isError: true }],
    [
      'not readable, with cached data',
      { isError: true, data, isFetchedAfterMount: true },
    ],
  ])('has no Submit while the settings are %s', (_, state) => {
    api.settings = state
    renderWithProviders(<Page />)
    expect(ApiGetCall).toHaveBeenCalled()
    expect(
      screen.queryByRole('button', { name: 'Submit' })
    ).not.toBeInTheDocument()
  })

  it('saves the loaded settings, with a field cleared on purpose sent empty', async () => {
    const user = userEvent.setup()
    api.settings = {
      isSuccess: true,
      data,
      isFetchedAfterMount: true,
      dataUpdatedAt: 1,
    }
    renderWithProviders(<Page />)
    await user.clear(
      await screen.findByDisplayValue('https://docs.example/sop')
    )
    await waitFor(() =>
      expect(screen.getByRole('button', { name: 'Submit' })).toBeEnabled()
    )
    await user.click(screen.getByRole('button', { name: 'Submit' }))
    await waitFor(() => expect(api.mutate).toHaveBeenCalled())
    expect(api.mutate.mock.calls[0][0].data).toEqual({
      ...data,
      ciCategoryIds: ['7'],
      sopUrl: '',
    })
  })
})
