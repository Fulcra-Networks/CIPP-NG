import React, { useEffect } from 'react'
import { describe, it, expect, vi, beforeEach } from 'vitest'
import { screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { useForm } from 'react-hook-form'
import { renderWithProviders } from '../../test-utils'
import { ContractReviewChipField } from '../../../src/components/CippContractReview/ContractReviewChipField'
import { ContractReviewCategoryField } from '../../../src/components/CippContractReview/ContractReviewCategoryField'
import { ContractReviewGroupServicesField } from '../../../src/components/CippContractReview/ContractReviewGroupServicesField'
import { CippFormInputArray } from '../../../src/components/CippComponents/CippFormInputArray'
import { ApiGetCall } from '../../../src/api/ApiCall'

vi.mock('../../../src/api/ApiCall', () => {
  const idle = () => ({
    isSuccess: false,
    isFetching: false,
    isError: false,
    data: undefined,
    fetchNextPage: () => {},
    refetch: () => {},
  })
  return {
    ApiGetCall: vi.fn(idle),
    ApiPostCall: vi.fn(() => ({ mutate: () => {}, ...idle() })),
    ApiGetCallWithPagination: vi.fn(idle),
  }
})

const onSubmit = vi.fn()
let form
const Harness = ({ children, defaultValues }) => {
  const formControl = useForm({ mode: 'onChange', defaultValues })
  useEffect(() => {
    form = formControl
  })
  return (
    <form onSubmit={formControl.handleSubmit(onSubmit)}>
      {children(formControl)}
      <button type="submit">Confirm</button>
    </form>
  )
}
const saved = () => form.getValues('field').map((item) => item.value)

beforeEach(() => vi.clearAllMocks())

describe('ContractReviewChipField', () => {
  const setup = (options) =>
    renderWithProviders(
      <Harness defaultValues={{ field: [] }}>
        {(formControl) => (
          <ContractReviewChipField
            formControl={formControl}
            name="field"
            label="Accounts"
            options={options}
          />
        )}
      </Harness>
    )

  it('adds each typed value on Enter, once, without submitting', async () => {
    const user = userEvent.setup()
    setup()
    await user.click(screen.getByRole('combobox'))
    await user.keyboard('admin@contoso.com{Enter}')
    await waitFor(() => expect(saved()).toEqual(['admin@contoso.com']))
    for (const text of ['scan@contoso.com', 'admin@contoso.com']) {
      await user.click(screen.getByRole('combobox'))
      await user.keyboard(`${text}{Enter}`)
    }
    await waitFor(() =>
      expect(saved()).toEqual(['admin@contoso.com', 'scan@contoso.com'])
    )
    expect(screen.getByText('scan@contoso.com')).toBeInTheDocument()
    expect(onSubmit).not.toHaveBeenCalled()
  })

  it('does not submit on Enter in an empty field', async () => {
    const user = userEvent.setup()
    setup()
    await user.click(screen.getByRole('combobox'))
    await user.keyboard('{Enter}')
    expect(onSubmit).not.toHaveBeenCalled()
    await user.click(screen.getByText('Confirm'))
    await waitFor(() => expect(onSubmit).toHaveBeenCalled())
  })

  it('adds the typed text rather than a suggestion that contains it, unless one is picked', async () => {
    const user = userEvent.setup()
    setup([{ label: 'Laptop - Windows', value: 'Laptop - Windows' }])
    await user.click(screen.getByRole('combobox'))
    await user.keyboard('Laptop{Enter}')
    await waitFor(() => expect(saved()).toEqual(['Laptop']))
    await user.click(screen.getByRole('combobox'))
    await user.keyboard('Lap{ArrowDown}{Enter}')
    await waitFor(() => expect(saved()).toEqual(['Laptop', 'Laptop - Windows']))
    expect(onSubmit).not.toHaveBeenCalled()
  })
})

describe('ContractReviewCategoryField', () => {
  const setup = () =>
    renderWithProviders(
      <Harness
        defaultValues={{
          field: [
            { label: '7', value: '7' },
            { label: '101', value: '101' },
          ],
        }}
      >
        {(formControl) => (
          <ContractReviewCategoryField formControl={formControl} name="field" />
        )}
      </Harness>
    )

  it('names the saved categories and keeps one Autotask does not return', async () => {
    ApiGetCall.mockReturnValue({
      isSuccess: true,
      data: [{ id: 7, name: 'Laptop' }],
    })
    setup()
    expect(await screen.findByText('Laptop')).toBeInTheDocument()
    expect(screen.getByText('101')).toBeInTheDocument()
    expect(saved()).toEqual(['7', '101'])
  })

  it('keeps the saved ids when Autotask cannot be read', async () => {
    ApiGetCall.mockReturnValue({ isError: true, data: undefined })
    setup()
    expect(
      await screen.findByText(/Could not read the categories/)
    ).toBeInTheDocument()
    expect(screen.getByText('7')).toBeInTheDocument()
    expect(saved()).toEqual(['7', '101'])
  })
})

describe('ContractReviewGroupServicesField', () => {
  const setup = (defaultValues) =>
    renderWithProviders(
      <Harness defaultValues={defaultValues}>
        {(formControl) => (
          <ContractReviewGroupServicesField
            formControl={formControl}
            row={{ defaultDomainName: 'contoso.com' }}
          />
        )}
      </Harness>
    )

  it('reads the services of every contract on the link and requires a service and a group', async () => {
    const user = userEvent.setup()
    setup({
      contract: { value: 5 },
      microsoftContracts: [{ value: 6 }, { value: 5 }],
      groupServices: [],
    })
    expect(ApiGetCall.mock.lastCall[0]).toMatchObject({
      bulkRequest: true,
      waiting: true,
      data: [
        { type: 'services', contractId: 5 },
        { type: 'services', contractId: 6 },
      ],
    })
    await user.click(
      screen.getByRole('button', { name: 'Add a service billed by group' })
    )
    await user.click(screen.getByText('Confirm'))
    expect(await screen.findByText('Choose the service.')).toBeInTheDocument()
    expect(screen.getByText('Choose at least one group.')).toBeInTheDocument()
    expect(onSubmit).not.toHaveBeenCalled()
    await user.click(screen.getByRole('button', { name: 'Remove service' }))
    await user.click(screen.getByText('Confirm'))
    await waitFor(() => expect(onSubmit).toHaveBeenCalled())
  })

  it('shows saved services and removes the right one', async () => {
    const user = userEvent.setup()
    setup({
      microsoftContracts: [{ value: 6 }],
      groupServices: [
        {
          service: { value: 701, label: 'VPN' },
          groups: [{ value: 'g1', label: 'VPN users' }],
        },
        {
          service: { value: 702, label: 'Backup' },
          groups: [{ value: 'g2', label: 'Backup users' }],
        },
      ],
    })
    expect(screen.getByDisplayValue('VPN')).toBeInTheDocument()
    await user.click(
      screen.getAllByRole('button', { name: 'Remove service' })[0]
    )
    expect(form.getValues('groupServices')).toMatchObject([
      { service: { value: 702 }, groups: [{ value: 'g2' }] },
    ])
    expect(screen.getByDisplayValue('Backup')).toBeInTheDocument()
    expect(screen.queryByDisplayValue('VPN')).not.toBeInTheDocument()
  })

  it('cannot add a service before a contract is chosen', () => {
    setup({ groupServices: [] })
    expect(
      screen.getByRole('button', { name: 'Add a service billed by group' })
    ).toBeDisabled()
  })
})

describe('CippFormInputArray', () => {
  it('shows the labelled add button only when asked', async () => {
    const user = userEvent.setup()
    const { unmount } = renderWithProviders(
      <Harness defaultValues={{ field: [] }}>
        {(formControl) => (
          <CippFormInputArray
            formControl={formControl}
            name="field"
            addButtonLabel="Add Row"
          />
        )}
      </Harness>
    )
    await user.click(screen.getByRole('button', { name: 'Add Row' }))
    expect(screen.getAllByRole('textbox')).toHaveLength(2)
    expect(onSubmit).not.toHaveBeenCalled()
    unmount()
    renderWithProviders(
      <Harness defaultValues={{ field: [] }}>
        {(formControl) => (
          <CippFormInputArray formControl={formControl} name="field" />
        )}
      </Harness>
    )
    expect(screen.queryByText('Add Row')).not.toBeInTheDocument()
  })
})
