import { useState } from 'react'
import { useRouter } from 'next/router'
import { Button, MenuItem, Stack, TextField } from '@mui/material'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import { CippIcons } from '../../../utils/icon-registry'
import tabOptions from './tabOptions.json'
import {
  finishedMonths,
  formatMonth,
  monthState,
  moneyCellRenderers,
} from '../../../components/CippAzureBilling/azureBillingFormat'

const cellRenderers = moneyCellRenderers(['arrowSell', 'sentToAutotask'])

const toRow = (run) => ({
  month: run.month,
  name: formatMonth(run.month),
  state: monthState(run),
  arrowSell: run.sell,
  sentToAutotask: run.sentTotal,
  usageThrough: run.usageMax ? `${run.usageMax}`.slice(0, 10) : '',
})

const OpenMonth = () => {
  const router = useRouter()
  const months = finishedMonths(6)
  const [month, setMonth] = useState(months[0])
  return (
    <Stack direction="row" spacing={1} alignItems="center">
      <TextField
        select
        size="small"
        label="Month"
        value={month}
        onChange={(event) => setMonth(event.target.value)}
        sx={{ minWidth: 180 }}
      >
        {months.map((option) => (
          <MenuItem key={option} value={option}>
            {formatMonth(option)}
          </MenuItem>
        ))}
      </TextField>
      <Button
        variant="contained"
        size="small"
        startIcon={<CippIcons.OpenInNew />}
        onClick={() => router.push(`/tools/azure-billing/month?month=${month}`)}
      >
        Open month
      </Button>
    </Stack>
  )
}

const Page = () => (
  <CippTablePage
    title="Azure Billing"
    tenantInTitle={false}
    apiUrl="/api/ListAzureBillingRuns"
    queryKey="AzureBillingRuns"
    simpleColumns={[
      'name',
      'state',
      'arrowSell',
      'sentToAutotask',
      'usageThrough',
    ]}
    dataMap={toRow}
    cellRenderers={cellRenderers}
    cardButton={<OpenMonth />}
    actions={[
      {
        label: 'Open month',
        link: '/tools/azure-billing/month?month=[month]',
        icon: <CippIcons.OpenInNew />,
      },
    ]}
  />
)

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>
    <TabbedLayout tabOptions={tabOptions}>{page}</TabbedLayout>
  </DashboardLayout>
)

export default Page
