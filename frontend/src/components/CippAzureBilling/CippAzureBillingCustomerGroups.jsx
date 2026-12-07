import { useMemo } from 'react'
import { Alert, Stack, Typography } from '@mui/material'
import { ApiGetCall } from '../../api/ApiCall'
import { CippDataTable } from '../CippTable/CippDataTable'
import { CippIcons } from '../../utils/icon-registry'
import {
  formatMarkup,
  formatMonth,
  groupState,
  moneyCellRenderers,
} from './azureBillingFormat'
import {
  AzureBillingContractField,
  AzureBillingMarkupPreview,
  companyField,
} from './AzureBillingFields'

const cellRenderers = {
  ...moneyCellRenderers(['sell', 'price']),
  markupPct: (row) =>
    row.markupPct === null || row.markupPct === undefined
      ? ''
      : formatMarkup(row.markupPct, row.markupMethod),
}
// An override's markup % uses the customer's formula, so the preview shows that one.
const OverrideMarkupPreview = ({ formControl, row }) => (
  <AzureBillingMarkupPreview
    formControl={formControl}
    method={row?.markupMethod}
  />
)
const setBy = {
  customer: 'Customer default',
  override: 'Override',
  subscription: 'Subscription override',
}
const yesNo = (value) => (value === true ? 'Yes' : value === false ? 'No' : '')

// Builds a resource group override body from the form; empty fields keep the customer's value.
const overrideBody = (row, action, form) => {
  const body = {
    licenseRef: row.licenseRef,
    group: row.resourceGroup,
    customerRef: row.customerRef,
  }
  if (form.company?.value) {
    body.companyId = form.company.value
  }
  if (form.contract?.value) {
    body.contractId = form.contract.value
  }
  if (
    form.markupPct !== undefined &&
    form.markupPct !== null &&
    form.markupPct !== ''
  ) {
    body.markupPct = form.markupPct
  }
  if (form.billable?.value === 'yes' || form.billable?.value === 'no') {
    body.billable = form.billable.value === 'yes'
  }
  return body
}

const actions = [
  {
    label: 'Bill differently',
    type: 'POST',
    url: '/api/ExecSetAzureBillingOverride',
    icon: <CippIcons.Edit />,
    fields: [
      companyField(false),
      { name: 'contract', component: AzureBillingContractField },
      {
        type: 'number',
        name: 'markupPct',
        label: 'Markup % (leave empty to keep the customer’s)',
        helperText: 'Uses the customer’s markup formula.',
      },
      { name: 'markupPreview', component: OverrideMarkupPreview },
      {
        type: 'autoComplete',
        name: 'billable',
        label: 'Billable to the company',
        multiple: false,
        creatable: false,
        options: [
          { label: 'Keep the customer’s setting', value: 'inherit' },
          { label: 'Yes', value: 'yes' },
          { label: 'No', value: 'no' },
        ],
      },
    ],
    customDataformatter: overrideBody,
    confirmText:
      'Bill [resourceGroup] differently from the rest of [customer]. Only the fields you fill in change; this replaces any override it already has.',
    relatedQueryKeys: ['AzureBillingCustomers*'],
  },
  {
    label: 'Exclude from billing',
    type: 'POST',
    url: '/api/ExecSetAzureBillingOverride',
    icon: <CippIcons.Block />,
    customDataformatter: (row) => ({
      licenseRef: row.licenseRef,
      group: row.resourceGroup,
      customerRef: row.customerRef,
      exclude: true,
    }),
    confirmText:
      'Stop billing [resourceGroup]? It stays listed under Not sent with the reason.',
    condition: (row) => row.state !== groupState.Excluded,
    relatedQueryKeys: ['AzureBillingCustomers*'],
  },
  {
    label: 'Remove override',
    type: 'POST',
    url: '/api/ExecRemoveAzureBillingOverride',
    icon: <CippIcons.Undo />,
    customDataformatter: (row) => ({
      licenseRef: row.licenseRef,
      group: row.resourceGroup,
    }),
    confirmText:
      'Remove the override on [resourceGroup]? It goes back to the customer’s defaults.',
    condition: (row) => row.hasOverride,
    relatedQueryKeys: ['AzureBillingCustomers*'],
  },
]

// The resource groups of one customer in the latest fetched month, plus overrides on groups
// with no usage that month, each with the actions that change how it is billed.
export const CippAzureBillingCustomerGroups = ({ customerRef }) => {
  // Its own query, so the list follows saves made from this drawer.
  const customers = ApiGetCall({
    url: '/api/ListAzureBillingCustomers',
    queryKey: 'AzureBillingCustomers-detail',
  })
  const customer = (customers.data ?? []).find?.(
    (item) => item.customerRef === customerRef
  )

  const rows = useMemo(() => {
    if (!customer) return []
    const overrides = new Map(
      (customer.overrides ?? []).map((item) => [
        `${item.licenseRef}|${item.groupKey}`,
        item,
      ])
    )
    const seen = new Set()
    const groupRows = (customer.groups ?? []).map((item) => {
      const key = `${item.licenseRef}|${item.groupKey}`
      seen.add(key)
      return {
        customerRef,
        customer: customer.customer,
        licenseRef: item.licenseRef,
        subscription: item.subscription,
        resourceGroup: item.group,
        state: groupState[item.status] ?? item.status,
        setBy:
          setBy[item.mappedBy] ??
          (overrides.has(key)
            ? 'Override'
            : overrides.has(`${item.licenseRef}|*`)
              ? 'Subscription override'
              : ''),
        contract: item.contractId ?? '',
        markupPct: item.markupPct,
        markupMethod: customer.markupMethod,
        billable: yesNo(item.billable),
        sell: item.sell,
        price: item.status === 'Mapped' ? item.price : null,
        hasOverride:
          overrides.has(key) || overrides.has(`${item.licenseRef}|*`),
        reason: item.reason ?? '',
      }
    })
    const idleOverrides = (customer.overrides ?? [])
      .filter((item) => !seen.has(`${item.licenseRef}|${item.groupKey}`))
      .map((item) => ({
        customerRef,
        customer: customer.customer,
        licenseRef: item.licenseRef,
        subscription: item.licenseRef,
        resourceGroup: item.group,
        state: item.exclude
          ? groupState.Excluded
          : 'Override, no usage this month',
        setBy: item.groupKey === '*' ? 'Subscription override' : 'Override',
        contract: item.contractId ?? '',
        markupPct: item.markupPct,
        markupMethod: customer.markupMethod,
        billable: yesNo(item.billable),
        sell: null,
        price: null,
        hasOverride: true,
        reason: '',
      }))
    return [...groupRows, ...idleOverrides]
  }, [customer, customerRef])

  if (customers.isError) {
    return (
      <Alert severity="error">
        Could not read the customer’s resource groups.
      </Alert>
    )
  }
  return (
    <Stack spacing={1}>
      <Typography variant="body2" color="text.secondary">
        {customer?.month
          ? `Resource groups in ${formatMonth(customer.month)}, the latest fetched month.`
          : 'No month has been fetched yet, so only overrides are listed.'}
      </Typography>
      <CippDataTable
        title="Resource groups"
        queryKey={`AzureBillingGroups-${customerRef}`}
        data={rows}
        isFetching={customers.isFetching}
        simpleColumns={[
          'resourceGroup',
          'state',
          'setBy',
          'contract',
          'markupPct',
          'billable',
          'sell',
          'price',
          'reason',
          'subscription',
        ]}
        cellRenderers={cellRenderers}
        actions={actions}
        noCard
      />
    </Stack>
  )
}
