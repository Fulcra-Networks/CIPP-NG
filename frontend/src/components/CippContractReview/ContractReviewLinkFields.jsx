import { useEffect, useRef } from 'react'
import { useWatch } from 'react-hook-form'
import { Typography } from '@mui/material'
import { ApiGetCall } from '../../api/ApiCall'
import { CippFormComponent } from '../CippComponents/CippFormComponent'
import { ContractReviewChipField } from './ContractReviewChipField'
import { ContractReviewGroupServicesField } from './ContractReviewGroupServicesField'
import { CippIcons } from '../../utils/icon-registry'
import { getCippLicenseTranslation } from '../../utils/get-cipp-license-translation'
import {
  AzureBillingContractField,
  companyField,
  option,
} from '../CippAzureBilling/AzureBillingFields'

const ncentralQueryKey = 'ContractReviewNcentralCustomers'

const valueOf = (item) => item?.value ?? item
const values = (items) =>
  (items ?? []).map(valueOf).filter((item) => `${item ?? ''}`.trim() !== '')
const textOptions = (items) =>
  (items ?? []).map((item) => ({ label: `${item}`, value: `${item}` }))
const licenseLabel = (skuId) => {
  const [name] = getCippLicenseTranslation([{ skuId }])
  return name && name !== skuId ? name : skuId
}

// One link of a tenant to one Autotask company, as the drawer and the single-link tenant rows use it.
export const toLinkRow = (tenant, company) => ({
  Tenant: tenant.Tenant,
  tenant: tenant.Tenant,
  defaultDomainName: tenant.defaultDomainName,
  customerId: tenant.customerId,
  companyId: company.companyId,
  companyName: company.companyName,
  contractId: company.contractId,
  contractName: company.contractName,
  microsoftContractIds: company.microsoftContractIds ?? [],
  microsoftContractNames: company.microsoftContractNames ?? [],
  userServiceIds: company.userServiceIds ?? [],
  pcServiceIds: company.pcServiceIds ?? [],
  groupServices: company.groupServices ?? [],
  userSkuIds: company.userSkuIds ?? [],
  adminAccounts: company.adminAccounts ?? [],
  sharedAccounts: company.sharedAccounts ?? [],
  ncentralCustomerId: company.ncentralCustomerId ?? '',
  enabled: company.enabled !== false,
  updatedBy: company.updatedBy,
  updatedAt: company.updatedAt,
})

// The contract's services; picking a different contract clears the services chosen for the previous one.
const ContractReviewServicesField = ({ formControl, name, label }) => {
  const contract = useWatch({ control: formControl.control, name: 'contract' })
  const contractId = contract?.value
  const previous = useRef(contractId)
  useEffect(() => {
    if (previous.current !== undefined && previous.current !== contractId) {
      formControl.setValue(name, [])
    }
    previous.current = contractId
  }, [contractId, formControl, name])

  const services = ApiGetCall({
    url: '/api/ListAzureBillingAutotask',
    data: { type: 'services', contractId },
    queryKey: `ContractReviewServices-${contractId}`,
    waiting: !!contractId,
  })
  const options = Array.isArray(services.data)
    ? services.data.map((item) => ({ label: item.name, value: item.id }))
    : []

  // Saved links hold ids only, so name them once the contract's services are in.
  useEffect(() => {
    if (!Array.isArray(services.data) || !services.data.length) return
    const names = new Map(services.data.map((item) => [item.id, item.name]))
    const current = formControl.getValues(name) ?? []
    if (
      current.some(
        (item) => names.has(item?.value) && names.get(item.value) !== item.label
      )
    ) {
      formControl.setValue(
        name,
        current.map((item) =>
          names.has(item?.value)
            ? { value: item.value, label: names.get(item.value) }
            : item
        )
      )
    }
  }, [services.data, formControl, name])

  if (!contractId) {
    return (
      <Typography variant="body2" color="text.secondary">
        Choose the managed services contract to pick its {label.toLowerCase()}.
      </Typography>
    )
  }
  if (services.isError) {
    return (
      <Typography variant="body2" color="error">
        Could not read the contract&apos;s services from Autotask. Close this
        and try again.
      </Typography>
    )
  }
  if (services.isSuccess && !options.length) {
    return (
      <Typography variant="body2" color="text.secondary">
        This contract has no services in Autotask, so there is nothing to
        compare.
      </Typography>
    )
  }
  return (
    <CippFormComponent
      type="autoComplete"
      formControl={formControl}
      name={name}
      label={label}
      multiple
      creatable={false}
      options={options}
      isFetching={services.isFetching}
    />
  )
}

const UserServicesField = (props) => (
  <ContractReviewServicesField
    {...props}
    name="userServices"
    label="User services"
  />
)
const PcServicesField = (props) => (
  <ContractReviewServicesField
    {...props}
    name="pcServices"
    label="PC services"
  />
)

// Licenses come from the row's tenant, not the tenant selected at the top of the page.
const UserLicensesField = ({ formControl, row }) => {
  if (!row?.defaultDomainName) {
    return null
  }
  return (
    <CippFormComponent
      type="autoComplete"
      formControl={formControl}
      name="userLicenses"
      label="Licenses that make a billed user (leave empty for Microsoft 365 Business Premium)"
      multiple
      creatable={false}
      api={{
        url: '/api/ListLicenses',
        tenantFilter: row.defaultDomainName,
        labelField: (item) => item.displayName || item.skuPartNumber,
        valueField: 'skuId',
        queryKey: `ContractReviewLicenses-${row.defaultDomainName}`,
      }}
    />
  )
}

// The N-central list answers 400 while the integration is off; the saved customer is then kept as it is.
const NcentralCustomerField = ({ formControl }) => {
  const customers = ApiGetCall({
    url: '/api/ListNcentralCustomers',
    queryKey: ncentralQueryKey,
  })
  if (customers.isError) {
    return (
      <Typography variant="body2" color="text.secondary">
        N-central is not turned on, so devices are not compared with N-central.
        Turn it on under Settings &gt; Integrations to pick the N-central
        customer.
      </Typography>
    )
  }
  return (
    <CippFormComponent
      type="autoComplete"
      formControl={formControl}
      name="ncentralCustomer"
      label="N-central customer (optional)"
      multiple={false}
      creatable={false}
      options={
        Array.isArray(customers.data)
          ? customers.data.map((item) => ({
              label: item.name,
              value: `${item.id}`,
            }))
          : []
      }
      isFetching={customers.isFetching}
    />
  )
}

const linkFields = (adding) => [
  adding
    ? {
        ...companyField(true),
        helperText:
          'A tenant can be linked to several companies. Choosing a company this tenant is already linked to replaces that link.',
      }
    : { ...companyField(true), disabled: true },
  {
    name: 'contract',
    component: AzureBillingContractField,
    label: 'Managed services contract',
    helperText:
      'The contract that bills users and PCs. Leave empty for a client that only buys Microsoft licenses.',
  },
  {
    name: 'microsoftContracts',
    component: AzureBillingContractField,
    label: 'Microsoft and software contracts',
    multiple: true,
    helperText:
      'Every contract that bills Microsoft licenses or other software. The units are compared with the licenses the tenant owns.',
  },
  { name: 'userServices', component: UserServicesField },
  { name: 'pcServices', component: PcServicesField },
  { name: 'groupServices', component: ContractReviewGroupServicesField },
  { name: 'userLicenses', component: UserLicensesField },
  {
    name: 'adminAccounts',
    component: ContractReviewChipField,
    label: 'Admin accounts (type a username and press Enter)',
    helperText:
      'Accounts that hold a user license directly and are not billed. Any other user with a directly assigned user license is reported. Checked only when the tenant has user services.',
  },
  {
    name: 'sharedAccounts',
    component: ContractReviewChipField,
    label: 'Shared accounts (type a username and press Enter)',
    helperText:
      'Accounts in the license group that are billed on purpose. They are reported if they are not in the group.',
  },
  { name: 'ncentralCustomer', component: NcentralCustomerField },
  { type: 'switch', name: 'enabled', label: 'Review this company' },
]

const linkDefaults = (row) => ({
  company: option(row.companyId, row.companyName),
  contract: option(row.contractId, row.contractName),
  microsoftContracts: (row.microsoftContractIds ?? []).map((id, index) =>
    option(id, row.microsoftContractNames?.[index])
  ),
  userServices: (row.userServiceIds ?? []).map((id) =>
    option(id, `Service ${id}`)
  ),
  pcServices: (row.pcServiceIds ?? []).map((id) => option(id, `Service ${id}`)),
  groupServices: (row.groupServices ?? []).map((item) => ({
    service: option(item.serviceId, item.serviceName),
    groups: (item.groups ?? []).map((group) => option(group.id, group.name)),
  })),
  userLicenses: (row.userSkuIds ?? []).map((skuId) => ({
    value: skuId,
    label: licenseLabel(skuId),
  })),
  adminAccounts: textOptions(row.adminAccounts),
  sharedAccounts: textOptions(row.sharedAccounts),
  ncentralCustomer: row.ncentralCustomerId
    ? {
        value: `${row.ncentralCustomerId}`,
        label: `N-central customer ${row.ncentralCustomerId}`,
      }
    : null,
  enabled: row.enabled !== false,
})

// ExecSetContractReviewLink replaces the whole link, so every save sends every field.
// Names are not sent: the server reads them from Autotask.
const linkBody = (row, changes) => ({
  tenantFilter: row.customerId,
  companyId: row.companyId ?? null,
  contractId: row.contractId ?? null,
  microsoftContractIds: row.microsoftContractIds ?? [],
  userServiceIds: row.userServiceIds ?? [],
  pcServiceIds: row.pcServiceIds ?? [],
  groupServices: row.groupServices ?? [],
  userSkuIds: row.userSkuIds ?? [],
  adminAccounts: row.adminAccounts ?? [],
  sharedAccounts: row.sharedAccounts ?? [],
  ncentralCustomerId: row.ncentralCustomerId ?? '',
  enabled: row.enabled !== false,
  ...changes,
})

const formBody = (row, form) =>
  linkBody(row, {
    companyId: form.company?.value ?? row.companyId ?? null,
    contractId: form.contract?.value ?? null,
    microsoftContractIds: values(form.microsoftContracts),
    userServiceIds: values(form.userServices),
    pcServiceIds: values(form.pcServices),
    groupServices: (form.groupServices ?? []).map((item) => ({
      serviceId: item.service?.value,
      groups: (item.groups ?? []).map((group) => ({
        id: group.value,
        name: group.addedFields?.groupName ?? group.label,
      })),
    })),
    userSkuIds: values(form.userLicenses),
    adminAccounts: values(form.adminAccounts),
    sharedAccounts: values(form.sharedAccounts),
    ncentralCustomerId: valueOf(form.ncentralCustomer) ?? '',
    enabled: form.enabled !== false,
  })

const relatedQueryKeys = ['ContractReviewLinks*']

export const addLinkAction = {
  label: 'Link an Autotask company',
  type: 'POST',
  url: '/api/ExecSetContractReviewLink',
  icon: <CippIcons.Add />,
  fields: linkFields(true),
  defaultvalues: () => ({ enabled: true }),
  customDataformatter: (row, action, form) =>
    formBody({ customerId: row.customerId }, form),
  confirmText:
    'Link [tenant] to an Autotask company for Contract Review. Choose its managed services contract, its Microsoft and software contracts, or both.',
  condition: (row) => !!row.defaultDomainName,
  relatedQueryKeys,
}

export const linkActions = [
  {
    label: 'Edit link',
    type: 'POST',
    url: '/api/ExecSetContractReviewLink',
    icon: <CippIcons.Edit />,
    fields: linkFields(false),
    defaultvalues: linkDefaults,
    customDataformatter: (row, action, form) => formBody(row, form),
    confirmText:
      'Save the Contract Review link from [tenant] to [companyName].',
    condition: (row) => !!row.companyId && !!row.defaultDomainName,
    relatedQueryKeys,
  },
  {
    label: 'Stop reviewing this company',
    type: 'POST',
    url: '/api/ExecSetContractReviewLink',
    icon: <CippIcons.Pause />,
    customDataformatter: (row) => linkBody(row, { enabled: false }),
    confirmText:
      'Stop reviewing [companyName] for [tenant]? The link is kept and can be turned back on.',
    condition: (row) =>
      !!row.companyId && !!row.defaultDomainName && row.enabled !== false,
    relatedQueryKeys,
  },
  {
    label: 'Review this company again',
    type: 'POST',
    url: '/api/ExecSetContractReviewLink',
    icon: <CippIcons.PlayArrow />,
    customDataformatter: (row) => linkBody(row, { enabled: true }),
    confirmText:
      'Review [companyName] for [tenant] again with its saved settings?',
    condition: (row) =>
      !!row.companyId && !!row.defaultDomainName && row.enabled === false,
    relatedQueryKeys,
  },
  {
    label: 'Remove link',
    type: 'POST',
    url: '/api/ExecRemoveContractReviewLink',
    icon: <CippIcons.Delete />,
    customDataformatter: (row) => ({
      tenantFilter: row.customerId,
      companyId: row.companyId,
    }),
    confirmText:
      'Remove the Contract Review link from [tenant] to [companyName]? Its services and accounts are deleted; the tenant’s other company links stay.',
    condition: (row) => !!row.companyId,
    relatedQueryKeys,
  },
]
