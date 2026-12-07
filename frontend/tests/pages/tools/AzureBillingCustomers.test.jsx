import React from 'react'
import { describe, it, expect, vi } from 'vitest'
import { renderWithProviders } from '../../test-utils'
import Page from '../../../src/pages/tools/azure-billing/customers'
import { CippAzureBillingCustomerGroups } from '../../../src/components/CippAzureBilling/CippAzureBillingCustomerGroups'
import { api, getResult } from '../../mocks/api-call'

vi.mock('../../../src/api/ApiCall', async () =>
  (await import('../../mocks/api-call')).apiCallMock()
)
let pageProps
let tableProps
vi.mock('../../../src/components/CippComponents/CippTablePage', () => ({
  CippTablePage: (props) => {
    pageProps = props
    return null
  },
}))
vi.mock('../../../src/components/CippTable/CippDataTable', () => ({
  CippDataTable: (props) => {
    tableProps = props
    return null
  },
}))

const linked = {
  customerRef: 'C1',
  customer: 'One',
  linkStatus: 'Linked',
  companyId: 10,
  companyName: 'One Inc',
  contractId: 20,
  contractName: 'Hosting',
  markupPct: 12,
  billable: false,
  sumGroup: true,
  enabled: true,
  billingCodeId: 30,
  chargeNameTemplate: 'Azure {rg}',
}
const action = (actions, label) => actions.find((item) => item.label === label)

describe('Azure Billing customers page', () => {
  it('keeps every saved setting when billing is stopped or edited', () => {
    renderWithProviders(<Page />)
    const stop = action(pageProps.actions, 'Stop billing this customer')
    expect(stop.customDataformatter(linked)).toEqual({
      ...Object.fromEntries(
        Object.entries(linked).filter(
          ([key]) =>
            !['linkStatus', 'companyName', 'contractName'].includes(key)
        )
      ),
      markupMethod: 'add',
      enabled: false,
    })
    expect(stop.condition(linked)).toBe(true)
    expect(
      action(pageProps.actions, 'Bill this customer again').condition(linked)
    ).toBe(false)

    const link = action(pageProps.actions, 'Link to Autotask')
    const form = link.defaultvalues(linked)
    expect(form.company).toEqual({ value: 10, label: 'One Inc' })
    expect(form.markupMethod).toBe('add')
    const body = link.customDataformatter(linked, link, {
      ...form,
      markupPct: 15,
      markupMethod: 'recover',
    })
    expect(body).toMatchObject({
      companyId: 10,
      contractId: 20,
      markupPct: 15,
      markupMethod: 'recover',
      billable: false,
      sumGroup: true,
      billingCodeId: 30,
      chargeNameTemplate: 'Azure {rg}',
    })
  })
})

describe('Azure Billing customer resource groups', () => {
  const customer = {
    customerRef: 'C1',
    customer: 'One',
    month: '2026-11',
    groups: [
      {
        licenseRef: 'L1',
        group: 'Web',
        groupKey: 'WEB',
        status: 'Mapped',
        mappedBy: 'override',
        contractId: 20,
        sell: 10,
        price: 11,
      },
      {
        licenseRef: 'L1',
        group: 'Dev',
        groupKey: 'DEV',
        status: 'Mapped',
        mappedBy: 'customer',
      },
    ],
    overrides: [
      { licenseRef: 'L1', group: 'Web', groupKey: 'WEB', contractId: 20 },
      { licenseRef: 'L2', group: 'Old', groupKey: 'OLD', exclude: true },
    ],
  }

  it('lists groups with their override, and overrides with no usage this month', () => {
    api.get = getResult({ data: [customer] })
    renderWithProviders(<CippAzureBillingCustomerGroups customerRef="C1" />)
    const [web, dev, old] = tableProps.data
    expect(web).toMatchObject({
      resourceGroup: 'Web',
      setBy: 'Override',
      hasOverride: true,
    })
    expect(dev).toMatchObject({
      resourceGroup: 'Dev',
      setBy: 'Customer default',
      hasOverride: false,
    })
    expect(old).toMatchObject({
      resourceGroup: 'Old',
      state: 'Excluded',
      hasOverride: true,
    })

    const remove = action(tableProps.actions, 'Remove override')
    expect(remove.condition(dev)).toBe(false)
    expect(remove.customDataformatter(web)).toEqual({
      licenseRef: 'L1',
      group: 'Web',
    })
    expect(
      action(tableProps.actions, 'Exclude from billing').condition(old)
    ).toBe(false)
  })

  it('sends only the fields filled in for an override', () => {
    api.get = getResult({ data: [customer] })
    renderWithProviders(<CippAzureBillingCustomerGroups customerRef="C1" />)
    const bill = action(tableProps.actions, 'Bill differently')
    const dev = tableProps.data[1]
    expect(
      bill.customDataformatter(dev, bill, {
        markupPct: 0,
        billable: { value: 'inherit' },
      })
    ).toEqual({
      licenseRef: 'L1',
      group: 'Dev',
      customerRef: 'C1',
      markupPct: 0,
    })
    expect(
      bill.customDataformatter(dev, bill, {
        company: { value: 5, label: 'Five' },
        contract: { value: 6, label: 'Six' },
        markupPct: '',
        billable: { value: 'no' },
      })
    ).toEqual({
      licenseRef: 'L1',
      group: 'Dev',
      customerRef: 'C1',
      companyId: 5,
      contractId: 6,
      billable: false,
    })
  })
})
