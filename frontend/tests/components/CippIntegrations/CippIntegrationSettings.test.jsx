import React from 'react'
import { describe, it, expect, vi, beforeEach } from 'vitest'
import { act, fireEvent } from '@testing-library/react'
import { renderWithProviders } from '../../test-utils'
import CippIntegrationSettings from '../../../src/components/CippIntegrations/CippIntegrationSettings'
import { ApiGetCall } from '../../../src/api/ApiCall'
import { api, getResult, postResult } from '../../mocks/api-call'

vi.mock('../../../src/api/ApiCall', async () =>
  (await import('../../mocks/api-call')).apiCallMock()
)
vi.mock('next/router', () => ({
  useRouter: () => ({ query: { id: 'AzureBilling' } }),
}))
vi.mock('../../../src/components/CippComponents/CippApiResults', () => ({
  CippApiResults: () => null,
}))

const config = (billingCodeId, updatedAt) =>
  getResult({
    data: {
      AzureBilling: {
        Enabled: true,
        PollSeconds: 20,
        BillingCodeId: billingCodeId,
      },
    },
    dataUpdatedAt: updatedAt,
  })
// re-renders in place (rerender() would drop the providers and mount a new form)
let refresh
const Page = ({ onRefresh }) => {
  const [, setTick] = React.useState(0)
  React.useEffect(
    () => onRefresh(() => setTick((tick) => tick + 1)),
    [onRefresh]
  )
  return <CippIntegrationSettings />
}
const keepRefresh = (fn) => {
  refresh = fn
}
const field = (container, name) =>
  container.querySelector(`input[name="AzureBilling.${name}"]`)

beforeEach(() => {
  api.get = config(100, 1)
  api.post = postResult()
})

describe('CippIntegrationSettings', () => {
  it('reads the saved settings every time the page opens', () => {
    renderWithProviders(<CippIntegrationSettings />)
    const call = ApiGetCall.mock.calls.find(
      ([opts]) => opts.url === '/api/ListExtensionsConfig'
    )
    expect(call[0].refetchOnMount).toBe('always')
  })

  it('shows settings changed elsewhere once they are read', async () => {
    const { container } = renderWithProviders(<Page onRefresh={keepRefresh} />)
    await vi.waitFor(() =>
      expect(field(container, 'BillingCodeId').value).toBe('100')
    )

    api.get = config(200, 2)
    act(() => refresh())
    await vi.waitFor(() =>
      expect(field(container, 'BillingCodeId').value).toBe('200')
    )
  })

  it('keeps unsaved edits and refreshes the other fields when newer settings arrive', async () => {
    const { container } = renderWithProviders(<Page onRefresh={keepRefresh} />)
    await vi.waitFor(() =>
      expect(field(container, 'BillingCodeId').value).toBe('100')
    )
    fireEvent.change(field(container, 'PollSeconds'), {
      target: { value: '30' },
    })

    api.get = config(200, 2)
    act(() => refresh())
    await vi.waitFor(() =>
      expect(field(container, 'BillingCodeId').value).toBe('200')
    )
    expect(field(container, 'PollSeconds').value).toBe('30')
  })
})
