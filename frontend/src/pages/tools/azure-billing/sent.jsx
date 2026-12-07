import { useMemo, useState } from 'react'
import { Alert, MenuItem, Stack, TextField, Typography } from '@mui/material'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import { ApiGetCall } from '../../../api/ApiCall'
import { CippIcons } from '../../../utils/icon-registry'
import {
  formatMoney,
  formatMonth,
  moneyCellRenderers,
  sentSource,
  sentTotals,
  toSentRow,
} from '../../../components/CippAzureBilling/azureBillingFormat'
import tabOptions from './tabOptions.json'

const ALL = 'all'
const cellRenderers = moneyCellRenderers(['cost', 'price'])
const filters = [
  {
    filterName: 'Failed',
    value: [{ id: 'status', value: 'Failed' }],
    type: 'column',
    filterType: 'equal',
  },
]
const actions = [
  {
    label: 'Open month',
    link: '/tools/azure-billing/month?month=[month]',
    icon: <CippIcons.OpenInNew />,
  },
]
const offCanvas = {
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
}

// The month and sender pickers, and the totals of the rows they select. The table's own
// search and column filters narrow the rows shown but not these totals.
const SentSummary = ({
  months,
  month,
  setMonth,
  source,
  setSource,
  totals,
}) => (
  <Stack spacing={1}>
    <Stack direction="row" spacing={1} useFlexGap sx={{ flexWrap: 'wrap' }}>
      <TextField
        select
        size="small"
        label="Month"
        value={month}
        onChange={(event) => setMonth(event.target.value)}
        sx={{ minWidth: 180 }}
      >
        <MenuItem value={ALL}>All months</MenuItem>
        {months.map((option) => (
          <MenuItem key={option} value={option}>
            {formatMonth(option)}
          </MenuItem>
        ))}
      </TextField>
      <TextField
        select
        size="small"
        label="Sent by"
        value={source}
        onChange={(event) => setSource(event.target.value)}
        sx={{ minWidth: 180 }}
      >
        <MenuItem value={ALL}>Either</MenuItem>
        {Object.entries(sentSource).map(([value, label]) => (
          <MenuItem key={value} value={value}>
            {label}
          </MenuItem>
        ))}
      </TextField>
    </Stack>
    <Typography variant="body2">
      <strong>Total sent:</strong> {totals.count} charge
      {totals.count === 1 ? '' : 's'} · Cost {formatMoney(totals.cost)} · Price{' '}
      {formatMoney(totals.price)}
      {totals.failedCount > 0 && (
        <Typography component="span" variant="body2" color="error">
          {' '}
          · {totals.failedCount} failed ({formatMoney(totals.failedPrice)} not
          in Autotask)
        </Typography>
      )}
    </Typography>
  </Stack>
)

const Page = () => {
  const sent = ApiGetCall({
    url: '/api/ListAzureBillingSentCharges',
    queryKey: 'AzureBillingSentCharges',
  })
  const allRows = useMemo(
    () => (Array.isArray(sent.data) ? sent.data.map(toSentRow) : []),
    [sent.data]
  )
  const months = useMemo(
    () => [...new Set(allRows.map((row) => row.month))].sort().reverse(),
    [allRows]
  )
  const [pickedMonth, setMonth] = useState(null)
  const [source, setSource] = useState(ALL)
  // Opens on the latest month sent, once the list has loaded.
  const month = pickedMonth ?? months[0] ?? ALL
  const rows = useMemo(
    () =>
      allRows.filter(
        (row) =>
          (month === ALL || row.month === month) &&
          (source === ALL || row.source === source)
      ),
    [allRows, month, source]
  )
  const totals = useMemo(() => sentTotals(rows), [rows])

  return (
    <CippTablePage
      title="Sent to Autotask"
      tenantInTitle={false}
      queryKey="AzureBillingSentCharges-table"
      data={rows}
      isFetching={sent.isFetching}
      refreshFunction={sent}
      tableFilter={
        sent.isError ? (
          <Alert severity="error">Could not read the sent charges.</Alert>
        ) : (
          <SentSummary
            months={months}
            month={month}
            setMonth={setMonth}
            source={source}
            setSource={setSource}
            totals={totals}
          />
        )
      }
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
      cellRenderers={cellRenderers}
      filters={filters}
      actions={actions}
      offCanvas={offCanvas}
    />
  )
}

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>
    <TabbedLayout tabOptions={tabOptions}>{page}</TabbedLayout>
  </DashboardLayout>
)

export default Page
