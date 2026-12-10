import { CippIcons } from '../../utils/icon-registry'
import { autotaskApi, option } from '../CippAzureBilling/AzureBillingFields'
import { unmappedServiceId } from './contractReviewFormat'

const url = '/api/ExecSetContractReviewProduct'
const removeUrl = '/api/ExecRemoveContractReviewProduct'
const relatedQueryKeys = ['ContractReviewProducts*']

const isProduct = (row) => row.kind === 'Microsoft product'

const servicesField = {
  type: 'autoComplete',
  name: 'services',
  label: 'Autotask services that bill this product',
  helperText:
    'Choose every service that bills it, for example the monthly and the annual one. Their units are added up.',
  multiple: true,
  creatable: false,
  api: autotaskApi('services'),
  validators: {
    validate: (value) => value?.length > 0 || 'Choose at least one service.',
  },
}

const reasonField = {
  type: 'textField',
  name: 'reason',
  label: 'Reason (required)',
  disableVariables: true,
  validators: {
    validate: (value) => !!value?.trim() || 'Enter the reason.',
  },
}

const serviceOptions = (row) =>
  (row.services ?? []).map((item) => option(item.id, item.name))
const serviceIds = (form) => (form.services ?? []).map((item) => item.value)

// The default mapping of a product, used by every tenant without its own.
export const productActions = [
  {
    label: 'Map to Autotask services',
    type: 'POST',
    url,
    icon: <CippIcons.Link />,
    hideBulk: true,
    fields: [servicesField],
    defaultvalues: (row) => ({ services: serviceOptions(row) }),
    customDataformatter: (row, action, form) => ({
      skuId: row.id,
      serviceIds: serviceIds(form),
    }),
    confirmText:
      'Choose how [name] is billed. This applies to every tenant, except tenants with their own mapping.',
    condition: isProduct,
    relatedQueryKeys,
  },
  {
    label: 'Mark as not billed',
    type: 'POST',
    url,
    icon: <CippIcons.Block />,
    hideBulk: true,
    fields: [reasonField],
    defaultvalues: (row) => ({ reason: row.reason ?? '' }),
    customDataformatter: (row, action, form) => ({
      skuId: row.id,
      notBilled: true,
      reason: form.reason,
    }),
    confirmText:
      'Mark [name] as not billed? This applies to every tenant, except tenants with their own mapping. Reviews list it as Info with your reason.',
    condition: isProduct,
    relatedQueryKeys,
  },
  {
    label: 'Remove mapping',
    type: 'POST',
    url: removeUrl,
    icon: <CippIcons.Delete />,
    hideBulk: true,
    customDataformatter: (row) =>
      isProduct(row) ? { skuId: row.id } : { serviceId: row.id },
    confirmText:
      'Remove the saved setting of [name] for every tenant? Tenants with their own mapping keep it.',
    condition: (row) => row.hasDefault === true,
    relatedQueryKeys,
  },
]

// One tenant's own mapping, in place of the default.
export const productTenantActions = [
  {
    label: 'Map differently for this tenant',
    type: 'POST',
    url,
    icon: <CippIcons.Edit />,
    hideBulk: true,
    fields: [servicesField],
    defaultvalues: (row) => ({ services: serviceOptions(row) }),
    customDataformatter: (row, action, form) => ({
      tenantFilter: row.customerId,
      skuId: row.skuId,
      serviceIds: serviceIds(form),
    }),
    confirmText:
      'Choose how [product] is billed for [tenant]. This replaces the default for this tenant only.',
    relatedQueryKeys,
  },
  {
    label: 'Not billed for this tenant',
    type: 'POST',
    url,
    icon: <CippIcons.Block />,
    hideBulk: true,
    fields: [reasonField],
    defaultvalues: (row) => ({ reason: row.reason ?? '' }),
    customDataformatter: (row, action, form) => ({
      tenantFilter: row.customerId,
      skuId: row.skuId,
      notBilled: true,
      reason: form.reason,
    }),
    confirmText:
      'Mark [product] as not billed for [tenant]? Reviews list it as Info with your reason.',
    relatedQueryKeys,
  },
  {
    label: 'Remove override',
    type: 'POST',
    url: removeUrl,
    icon: <CippIcons.Undo />,
    hideBulk: true,
    customDataformatter: (row) => ({
      tenantFilter: row.customerId,
      skuId: row.skuId,
    }),
    confirmText:
      'Remove the mapping of [product] for [tenant]? The tenant goes back to the default.',
    condition: (row) => row.hasOverride === true,
    relatedQueryKeys,
  },
]

// On a finding: the service is the one the finding is about.
export const markServiceAction = {
  label: 'Mark as not Microsoft',
  type: 'POST',
  url,
  icon: <CippIcons.Block />,
  hideBulk: true,
  confirmText:
    'Mark this service as not a Microsoft license for every tenant? From the next review it is no longer checked against Microsoft products. [check]',
  fields: [reasonField],
  customDataformatter: (row, action, form) => ({
    serviceId: unmappedServiceId(row),
    reason: form.reason,
  }),
  relatedQueryKeys,
}

export const otherSoftwareDialog = {
  title: 'Mark a service as not a Microsoft license',
  fields: [
    {
      type: 'autoComplete',
      name: 'service',
      label: 'Autotask service',
      multiple: false,
      creatable: false,
      api: autotaskApi('services'),
      validators: { required: 'Choose the service.' },
    },
    reasonField,
  ],
  api: {
    type: 'POST',
    url,
    confirmText:
      'Use this for other software on a Microsoft contract. Reviews then stop asking which Microsoft product the service bills, for every tenant. If the service is billed for the members of a group, add it under Services billed by group on the tenant’s link instead.',
    customDataformatter: (row, action, form) => ({
      serviceId: form.service?.value,
      reason: form.reason,
    }),
    relatedQueryKeys,
  },
}
