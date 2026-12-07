import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import { CippIcons } from '../../../utils/icon-registry'
import {
  formatMarkup,
  markupMethods,
  moneyCellRenderers,
} from '../../../components/CippAzureBilling/azureBillingFormat'
import {
  AzureBillingContractField,
  AzureBillingMarkupPreview,
  autotaskApi,
  companyField,
  option,
} from '../../../components/CippAzureBilling/AzureBillingFields'
import { CippAzureBillingCustomerGroups } from '../../../components/CippAzureBilling/CippAzureBillingCustomerGroups'
import tabOptions from './tabOptions.json'

const cellRenderers = {
  ...moneyCellRenderers(['monthSell', 'monthPrice']),
  markupPct: (row) =>
    row.linkStatus === 'Not linked'
      ? ''
      : formatMarkup(row.markupPct, row.markupMethod),
  // Links migrated before names were stored hold only the Autotask ids.
  companyName: (row) =>
    row.companyName || (row.companyId ? `Company ${row.companyId}` : ''),
  contractName: (row) =>
    row.contractName || (row.contractId ? `Contract ${row.contractId}` : ''),
}

// ExecSetAzureBillingCustomer replaces the whole link, so every save sends every field.
// Names are not sent: the server reads them from Autotask.
const customerBody = (row, changes) => ({
  customerRef: row.customerRef,
  customer: row.customer,
  companyId: row.companyId ?? null,
  contractId: row.contractId ?? null,
  markupPct: row.markupPct ?? 0,
  markupMethod: row.markupMethod === 'recover' ? 'recover' : 'add',
  billable: row.billable !== false,
  sumGroup: row.sumGroup === true,
  enabled: row.enabled !== false,
  billingCodeId: row.billingCodeId ?? null,
  chargeNameTemplate: row.chargeNameTemplate ?? '',
  ...changes,
})

const actions = [
  {
    label: 'Link to Autotask',
    type: 'POST',
    url: '/api/ExecSetAzureBillingCustomer',
    icon: <CippIcons.Link />,
    fields: [
      companyField(true),
      {
        name: 'contract',
        component: AzureBillingContractField,
        label: 'Default contract',
      },
      { type: 'number', name: 'markupPct', label: 'Markup %' },
      {
        type: 'radio',
        name: 'markupMethod',
        label: 'Markup formula',
        options: markupMethods.map(({ value, label }) => ({ value, label })),
      },
      { name: 'markupPreview', component: AzureBillingMarkupPreview },
      { type: 'switch', name: 'billable', label: 'Billable to the company' },
      {
        type: 'switch',
        name: 'sumGroup',
        label: 'Sum all resource groups into one charge per contract',
      },
      { type: 'switch', name: 'enabled', label: 'Bill this customer' },
      {
        type: 'autoComplete',
        name: 'billingCode',
        label: 'Billing code (leave empty to use the integration setting)',
        multiple: false,
        creatable: false,
        api: autotaskApi('billingcodes'),
      },
      {
        type: 'textField',
        name: 'chargeNameTemplate',
        label: 'Charge name (leave empty to use the integration setting)',
        helperText: 'Can use {rg}, {license}, {subscription} and {customer}.',
      },
    ],
    defaultvalues: (row) => ({
      company: option(row.companyId, row.companyName),
      contract: option(row.contractId, row.contractName),
      markupPct: row.markupPct ?? 0,
      markupMethod: row.markupMethod === 'recover' ? 'recover' : 'add',
      billable: row.billable !== false,
      sumGroup: row.sumGroup === true,
      enabled: row.enabled !== false,
      billingCode: option(row.billingCodeId, `${row.billingCodeId ?? ''}`),
      chargeNameTemplate: row.chargeNameTemplate ?? '',
    }),
    customDataformatter: (row, action, form) =>
      customerBody(row, {
        companyId: form.company?.value ?? null,
        contractId: form.contract?.value ?? null,
        markupPct:
          form.markupPct === '' || form.markupPct === null ? 0 : form.markupPct,
        markupMethod: form.markupMethod === 'recover' ? 'recover' : 'add',
        billable: form.billable !== false,
        sumGroup: form.sumGroup === true,
        enabled: form.enabled !== false,
        billingCodeId: form.billingCode?.value ?? null,
        chargeNameTemplate: form.chargeNameTemplate ?? '',
      }),
    confirmText:
      'Link [customer] to Autotask. Every resource group uses these settings unless it has an override.',
    relatedQueryKeys: ['AzureBillingCustomers*'],
  },
  {
    label: 'Stop billing this customer',
    type: 'POST',
    url: '/api/ExecSetAzureBillingCustomer',
    icon: <CippIcons.Pause />,
    customDataformatter: (row) => customerBody(row, { enabled: false }),
    confirmText:
      'Stop billing [customer]? Their usage is listed under Not sent until billing is turned back on.',
    condition: (row) => row.linkStatus === 'Linked',
    relatedQueryKeys: ['AzureBillingCustomers*'],
  },
  {
    label: 'Bill this customer again',
    type: 'POST',
    url: '/api/ExecSetAzureBillingCustomer',
    icon: <CippIcons.PlayArrow />,
    customDataformatter: (row) => customerBody(row, { enabled: true }),
    confirmText: 'Bill [customer] again with their saved settings?',
    condition: (row) => row.linkStatus === 'Disabled',
    relatedQueryKeys: ['AzureBillingCustomers*'],
  },
]

const offCanvas = {
  size: 'xl',
  extendedInfoFields: [
    'customer',
    'customerRef',
    'linkStatus',
    'updatedBy',
    'updatedAt',
  ],
  children: (row) => (
    <CippAzureBillingCustomerGroups customerRef={row.customerRef} />
  ),
}

const Page = () => (
  <CippTablePage
    title="Azure Billing customers"
    tenantInTitle={false}
    apiUrl="/api/ListAzureBillingCustomers"
    queryKey="AzureBillingCustomers"
    simpleColumns={[
      'customer',
      'linkStatus',
      'companyName',
      'contractName',
      'markupPct',
      'billable',
      'sumGroup',
      'overrideCount',
      'monthSell',
      'monthPrice',
    ]}
    cellRenderers={cellRenderers}
    actions={actions}
    offCanvas={offCanvas}
    offCanvasOnRowClick
  />
)

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>
    <TabbedLayout tabOptions={tabOptions}>{page}</TabbedLayout>
  </DashboardLayout>
)

export default Page
