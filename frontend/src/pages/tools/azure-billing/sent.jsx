import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import { CippIcons } from '../../../utils/icon-registry'
import {
  finishedMonths,
  formatMonth,
  moneyCellRenderers,
  sentSource,
  toSentRow,
} from '../../../components/CippAzureBilling/azureBillingFormat'
import tabOptions from './tabOptions.json'

const cellRenderers = moneyCellRenderers(['cost', 'price'])

const filters = [
  ...finishedMonths(3).map((month) => ({
    filterName: formatMonth(month),
    value: [{ id: 'month', value: month }],
    type: 'column',
    filterType: 'equal',
  })),
  {
    filterName: 'Failed',
    value: [{ id: 'status', value: 'Failed' }],
    type: 'column',
    filterType: 'equal',
  },
  {
    filterName: 'Sent by the old billing tool',
    value: [{ id: 'sentBy', value: sentSource.Legacy }],
    type: 'column',
    filterType: 'equal',
  },
]

const Page = () => (
  <CippTablePage
    title="Sent to Autotask"
    tenantInTitle={false}
    apiUrl="/api/ListAzureBillingSentCharges"
    queryKey="AzureBillingSentCharges"
    simpleColumns={[
      'month',
      'customer',
      'group',
      'company',
      'contract',
      'cost',
      'price',
      'status',
      'autotaskChargeId',
      'sentAt',
      'sentBy',
    ]}
    dataMap={toSentRow}
    cellRenderers={cellRenderers}
    filters={filters}
    actions={[
      {
        label: 'Open month',
        link: '/tools/azure-billing/month?month=[month]',
        icon: <CippIcons.OpenInNew />,
      },
    ]}
    offCanvas={{
      extendedInfoFields: [
        'monthName',
        'customer',
        'customerRef',
        'group',
        'chargeName',
        'company',
        'contract',
        'cost',
        'price',
        'billable',
        'markupFormula',
        'status',
        'error',
        'autotaskChargeId',
        'sentAt',
        'sentBy',
      ],
    }}
  />
)

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>
    <TabbedLayout tabOptions={tabOptions}>{page}</TabbedLayout>
  </DashboardLayout>
)

export default Page
