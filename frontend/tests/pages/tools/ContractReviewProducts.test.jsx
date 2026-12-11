import React from 'react'
import { describe, it, expect, vi } from 'vitest'
import { renderWithProviders } from '../../test-utils'
import Page from '../../../src/pages/tools/contract-review/products'
import { CippContractReviewProductTenants } from '../../../src/components/CippContractReview/CippContractReviewProductTenants'
import { otherSoftwareDialog } from '../../../src/components/CippContractReview/ContractReviewProductFields'
import {
  linkActions,
  toLinkRow,
} from '../../../src/components/CippContractReview/ContractReviewLinkFields'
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

const action = (actions, label) => actions.find((item) => item.label === label)
const product = {
  kind: 'Microsoft product',
  id: 'sku-a',
  name: 'Plan A',
  services: [{ id: 401, name: 'Service 401' }],
  hasDefault: true,
  tenants: [{ customerId: 'tenant-1', tenant: 'Contoso', hasOverride: true }],
}
const service = { kind: 'Autotask service', id: 403, hasDefault: true }

describe('Contract Review products page', () => {
  it('saves a product for every tenant, without a tenant', () => {
    renderWithProviders(<Page />)
    const map = action(pageProps.actions, 'Map to Autotask services')
    const form = map.defaultvalues(product)
    expect(form.services).toEqual([{ value: 401, label: 'Service 401' }])
    expect(map.customDataformatter(product, map, form)).toEqual({
      skuId: 'sku-a',
      serviceIds: [401],
    })
    expect(
      action(pageProps.actions, 'Mark as not billed').customDataformatter(
        product,
        null,
        { reason: 'Included' }
      )
    ).toEqual({ skuId: 'sku-a', notBilled: true, reason: 'Included' })
  })

  it('only lets a marked service be removed', () => {
    renderWithProviders(<Page />)
    const shown = pageProps.actions.filter((item) => item.condition(service))
    expect(shown.map((item) => item.label)).toEqual(['Remove mapping'])
    expect(shown[0].customDataformatter(service)).toEqual({ serviceId: 403 })
    expect(
      otherSoftwareDialog.api.customDataformatter({}, null, {
        service: { value: 403 },
        reason: 'Other software',
      })
    ).toEqual({ serviceId: 403, reason: 'Other software' })
  })

  it('saves and removes an override for the tenant of the row', () => {
    api.get = getResult({ data: [product] })
    renderWithProviders(<CippContractReviewProductTenants skuId="sku-a" />)
    const [row] = tableProps.data
    expect(
      tableProps.actions.map((item) =>
        item.customDataformatter(row, item, {
          services: [{ value: 402 }],
          reason: 'Free',
        })
      )
    ).toEqual([
      { tenantFilter: 'tenant-1', skuId: 'sku-a', serviceIds: [402] },
      {
        tenantFilter: 'tenant-1',
        skuId: 'sku-a',
        notBilled: true,
        reason: 'Free',
      },
      { tenantFilter: 'tenant-1', skuId: 'sku-a' },
    ])
  })
})

describe('Contract Review link actions', () => {
  const groupServices = [
    {
      serviceId: 701,
      serviceName: 'VPN',
      groups: [{ id: 'group-1', name: 'VPN users' }],
    },
  ]
  const row = toLinkRow(
    { customerId: 'tenant-1', defaultDomainName: 'contoso.com' },
    {
      companyId: 1,
      contractId: 5,
      userServiceIds: [201],
      adminAccounts: ['admin@contoso.com'],
      microsoftContractIds: [6001, 6002],
      microsoftContractNames: ['Microsoft', 'Copilot'],
      groupServices,
    }
  )

  it('keeps the Microsoft contracts when a review is paused or edited', () => {
    const pause = action(linkActions, 'Stop reviewing this company')
    expect(pause.customDataformatter(row)).toMatchObject({
      contractId: 5,
      microsoftContractIds: [6001, 6002],
      adminAccounts: ['admin@contoso.com'],
      enabled: false,
    })
    const edit = action(linkActions, 'Edit link')
    const form = edit.defaultvalues(row)
    expect(form.microsoftContracts[1]).toEqual({
      value: 6002,
      label: 'Copilot',
    })
    expect(edit.customDataformatter(row, edit, form)).toMatchObject({
      contractId: 5,
      microsoftContractIds: [6001, 6002],
      userServiceIds: [201],
    })
  })

  it('keeps services billed by group when a review is paused, resumed or edited', () => {
    for (const label of [
      'Stop reviewing this company',
      'Review this company again',
    ]) {
      expect(action(linkActions, label).customDataformatter(row)).toMatchObject(
        { groupServices }
      )
    }
    const edit = action(linkActions, 'Edit link')
    const form = edit.defaultvalues(row)
    expect(form.groupServices[0].service).toEqual({ value: 701, label: 'VPN' })
    form.groupServices[0].groups.push({
      value: 'group-2',
      label: 'Admins (dynamic, cannot be counted)',
      addedFields: { groupName: 'Admins' },
    })
    expect(edit.customDataformatter(row, edit, form).groupServices).toEqual([
      {
        serviceId: 701,
        groups: [
          { id: 'group-1', name: 'VPN users' },
          { id: 'group-2', name: 'Admins' },
        ],
      },
    ])
    const plain = toLinkRow({}, { companyId: 1 })
    expect(edit.defaultvalues(plain).groupServices).toEqual([])
    expect(
      edit.customDataformatter(plain, edit, edit.defaultvalues(plain))
        .groupServices
    ).toEqual([])
  })

  it('saves a link with only Microsoft contracts', () => {
    const edit = action(linkActions, 'Edit link')
    expect(
      edit.customDataformatter(row, edit, {
        microsoftContracts: [{ value: 6001 }],
      })
    ).toMatchObject({
      contractId: null,
      microsoftContractIds: [6001],
      userServiceIds: [],
    })
  })
})
