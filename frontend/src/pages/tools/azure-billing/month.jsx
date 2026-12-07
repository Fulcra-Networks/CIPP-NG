import { useEffect, useMemo, useRef, useState } from 'react'
import { useRouter } from 'next/router'
import { Alert, Button, Container, Stack, Typography } from '@mui/material'
import { Grid } from '@mui/system'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { ApiPostCall } from '../../../api/ApiCall'
import { CippHead } from '../../../components/CippComponents/CippHead'
import { CippApiDialog } from '../../../components/CippComponents/CippApiDialog'
import { CippPropertyListCard } from '../../../components/CippCards/CippPropertyListCard'
import { CippDataTable } from '../../../components/CippTable/CippDataTable'
import { useDialog } from '../../../hooks/use-dialog'
import { PermissionButton } from '../../../utils/permissions'
import { CippIcons } from '../../../utils/icon-registry'
import {
  formatMoney,
  formatMonth,
  groupState,
  moneyCellRenderers,
} from '../../../components/CippAzureBilling/azureBillingFormat'

const WRITE = ['CIPP.Extension.ReadWrite']
const exportCells = moneyCellRenderers(['sell'])
const comparisonCells = moneyCellRenderers(['lastMonth', 'thisMonth', 'change'])
const chargeCells = moneyCellRenderers(['cost', 'price'])
const notSentCells = moneyCellRenderers(['sell'])

const exportState = {
  Queued: 'Waiting to ask Arrow',
  Requested: 'Arrow is preparing the file',
  Parsed: 'Done',
  Failed: 'Failed',
}

const yesNo = (value) => (value ? 'Yes' : 'No')

const Page = () => {
  const router = useRouter()
  const month = `${router.query.month ?? ''}`
  const validMonth = /^\d{4}-\d{2}$/.test(month)

  const statusCall = ApiPostCall({})
  const reviewCall = ApiPostCall({})
  const [tick, setTick] = useState(0)
  const timer = useRef(null)
  const fetchDialog = useDialog()
  const refetchDialog = useDialog()
  const sendDialog = useDialog()
  const resetDialog = useDialog()

  // One status check at a time: the next one is scheduled only after the last has answered,
  // so a slow Arrow never gets overlapping checks from this page.
  useEffect(() => {
    if (!validMonth) return undefined
    statusCall.mutate({
      url: '/api/ExecAzureBillingFetchStatus',
      data: { billMonth: month },
    })
    return () => clearTimeout(timer.current)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [month, validMonth, tick])

  const status = statusCall.data?.data
  const run = status?.Run
  const notFetched = statusCall.error?.response?.status === 404
  const fetchState = run?.fetchState

  useEffect(() => {
    if (fetchState !== 'Requested') return undefined
    const seconds = Math.max(5, Number(status?.PollSeconds) || 20)
    timer.current = setTimeout(
      () => setTick((value) => value + 1),
      seconds * 1000
    )
    return () => clearTimeout(timer.current)
  }, [status, fetchState])

  useEffect(() => {
    if (fetchState === 'Ready') {
      reviewCall.mutate({
        url: '/api/ExecGetAzureBillingCharges',
        data: { billMonth: month },
      })
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [fetchState, month, run?.readyAt, run?.sellTotal, tick])

  const refresh = () => setTick((value) => value + 1)
  const review = fetchState === 'Ready' ? reviewCall.data?.data : null
  const testMode = review?.testMode
  const reviewRun = review?.run

  const exports = useMemo(
    () =>
      (status?.Exports ?? []).map((item) => ({
        customer: item.customer,
        subscription: item.subscription,
        license: item.RowKey,
        state: exportState[item.status] ?? item.status,
        lines: item.lineCount,
        sell: item.sellTotal,
        problem: item.error,
      })),
    [status]
  )
  const done = exports.filter((item) => item.state === 'Done').length

  const sendCharges = useMemo(
    () =>
      (review?.sendCharges ?? []).map((item) => ({
        customer: item.customer,
        chargeName: item.chargeName,
        contract: item.contractId,
        billable: yesNo(item.billable),
        newThisMonth: yesNo(item.isNew),
        cost: item.cost,
        price: item.price,
      })),
    [review]
  )
  const notSent = useMemo(
    () =>
      (review?.charges ?? [])
        .filter((item) => item.status !== 'Mapped')
        .map((item) => ({
          customer: item.customer,
          subscription: item.subscription,
          resourceGroup: item.group,
          state: groupState[item.status] ?? item.status,
          reason: item.reason,
          sell: item.sell,
        })),
    [review]
  )

  const alreadySent =
    reviewRun?.sentSource === 'Legacy' ||
    ['Sent', 'Sending'].includes(reviewRun?.sendState)
  const canRefetch = Boolean(run) && fetchState !== 'Requested' && !alreadySent
  // A month billed by the old tool or sent by CIPP (even in part) has no Send or Test send:
  // nothing on this page may send it again.
  const billed = alreadySent || reviewRun?.sendState === 'Partial'
  const showSend =
    Boolean(review) && !alreadySent && !(testMode?.enabled && billed)
  let sendBlocked = null
  if (review) {
    if (reviewRun?.sentSource === 'Legacy') {
      sendBlocked = 'This month was billed by the old billing tool.'
    } else if (['Sent', 'Sending'].includes(reviewRun?.sendState)) {
      sendBlocked = `This month is ${reviewRun.sendState === 'Sent' ? 'already sent' : 'being sent'}.`
    } else if (testMode?.enabled) {
      if (reviewRun?.sendState === 'Partial')
        sendBlocked =
          'This month is partly sent. Turn test mode off to retry the charges that failed.'
      else if (testMode.sendState === 'Sent')
        sendBlocked = 'The test send is done. Clear it to test again.'
    } else if (!reviewRun?.reachesMonthEnd) {
      sendBlocked = `Arrow's usage only reaches ${`${reviewRun?.usageMax ?? ''}`.slice(0, 10) || 'an earlier day'}. Wait for the last day of the month, then fetch again.`
    } else if (!reviewRun?.totalsStable) {
      sendBlocked =
        'The totals are not confirmed yet. Fetch again: when two fetches agree, the month can be sent.'
    }
  }
  const sendCount = review?.totals?.chargeCount ?? 0
  const sendTotal = (review?.sendCharges ?? []).reduce(
    (sum, item) => sum + Number(item.price || 0),
    0
  )

  if (!validMonth) {
    return (
      <Container maxWidth="xl" sx={{ py: 2 }}>
        <Alert severity="warning">
          Choose a month from the Azure Billing list.
        </Alert>
      </Container>
    )
  }

  return (
    <>
      <CippHead title={`Azure Billing - ${formatMonth(month)}`} />
      <Container maxWidth="xl" sx={{ py: 2 }}>
        <Stack spacing={2}>
          <Stack
            direction="row"
            spacing={2}
            alignItems="center"
            justifyContent="space-between"
          >
            <Stack direction="row" spacing={1} alignItems="center">
              <Button
                size="small"
                startIcon={<CippIcons.ArrowBack />}
                onClick={() => router.push('/tools/azure-billing')}
              >
                All months
              </Button>
              <Typography variant="h5">
                Azure Billing: {formatMonth(month)}
              </Typography>
            </Stack>
            <Stack direction="row" spacing={1}>
              {notFetched && (
                <PermissionButton
                  requiredPermissions={WRITE}
                  variant="contained"
                  startIcon={<CippIcons.CloudSync />}
                  onClick={() => fetchDialog.handleOpen()}
                >
                  Fetch from Arrow
                </PermissionButton>
              )}
              {canRefetch && (
                <PermissionButton
                  requiredPermissions={WRITE}
                  variant="outlined"
                  startIcon={<CippIcons.Refresh />}
                  onClick={() => refetchDialog.handleOpen()}
                >
                  Fetch again
                </PermissionButton>
              )}
              {showSend && (
                <PermissionButton
                  requiredPermissions={WRITE}
                  variant="contained"
                  color={testMode?.enabled ? 'warning' : 'primary'}
                  startIcon={<CippIcons.Send />}
                  disabled={Boolean(sendBlocked) || sendCount === 0}
                  onClick={() => sendDialog.handleOpen()}
                >
                  {testMode?.enabled ? 'Test send' : 'Send to Autotask'}
                </PermissionButton>
              )}
              {testMode?.enabled && testMode.sendState && (
                <PermissionButton
                  requiredPermissions={WRITE}
                  variant="outlined"
                  onClick={() => resetDialog.handleOpen()}
                >
                  Clear test send
                </PermissionButton>
              )}
            </Stack>
          </Stack>

          {testMode?.enabled && (
            <Alert severity="warning">
              Test mode is on. Sending puts every charge on test contract{' '}
              {testMode.contractId}, named [TEST], and the real month stays
              unsent.
              {testMode.sendState && ` Test send: ${testMode.sendState}.`} Turn
              test mode off under Settings, Integrations, Arrow Azure Billing.
            </Alert>
          )}
          {review && sendBlocked && (
            <Alert severity="info">{sendBlocked}</Alert>
          )}
          {statusCall.isError && !notFetched && (
            <Alert severity="error">
              {statusCall.error?.response?.data?.Results ??
                'Could not read this month.'}
            </Alert>
          )}
          {reviewCall.isError && fetchState === 'Ready' && (
            <Alert severity="error">
              {reviewCall.error?.response?.data?.Results ??
                'Could not build the review.'}
            </Alert>
          )}
          {notFetched && (
            <Alert severity="info">
              Azure usage for {formatMonth(month)} has not been fetched from
              Arrow yet.
            </Alert>
          )}

          {run && (
            <Grid container spacing={2}>
              <Grid size={{ xs: 12, md: 4 }}>
                <CippPropertyListCard
                  title="Arrow data"
                  showDivider={false}
                  propertyItems={[
                    {
                      label: 'Fetch',
                      value:
                        fetchState === 'Requested'
                          ? `In progress: ${done} of ${exports.length} files done`
                          : fetchState === 'Failed'
                            ? 'Failed: see the files below'
                            : 'Done',
                    },
                    {
                      label: 'Usage up to',
                      value: `${run.usageMax ?? ''}`.slice(0, 10) || '-',
                    },
                    {
                      label: 'Reaches the end of the month',
                      value: yesNo(run.reachesMonthEnd),
                    },
                    {
                      label: 'Totals confirmed by a second fetch',
                      value: yesNo(run.totalsStable),
                    },
                    { label: 'Arrow cost', value: formatMoney(run.buyTotal) },
                    { label: 'Arrow sell', value: formatMoney(run.sellTotal) },
                  ]}
                />
              </Grid>
              {review && (
                <Grid size={{ xs: 12, md: 4 }}>
                  <CippPropertyListCard
                    title="To send"
                    showDivider={false}
                    propertyItems={[
                      { label: 'Charges', value: sendCount },
                      { label: 'Total price', value: formatMoney(sendTotal) },
                      {
                        label: 'Not mapped (sell)',
                        value: formatMoney(review.totals?.unmappedSell),
                      },
                      {
                        label: 'Resource groups',
                        value: Object.entries(review.totals?.statusCounts ?? {})
                          .filter(([, count]) => count)
                          .map(
                            ([name, count]) =>
                              `${groupState[name] ?? name}: ${count}`
                          )
                          .join(', '),
                      },
                    ]}
                  />
                </Grid>
              )}
              {review && (
                <Grid size={{ xs: 12, md: 4 }}>
                  <CippPropertyListCard
                    title="Sent"
                    showDivider={false}
                    propertyItems={[
                      {
                        label: 'State',
                        value:
                          reviewRun?.sentSource === 'Legacy'
                            ? 'Billed by the old billing tool'
                            : reviewRun?.sendState === 'Partial'
                              ? 'Partly sent: some charges failed. Send again to retry them.'
                              : reviewRun?.sendState === 'None' ||
                                  !reviewRun?.sendState
                                ? 'Not sent'
                                : reviewRun.sendState,
                      },
                      {
                        label: 'Sent total',
                        value: reviewRun?.sentTotal
                          ? formatMoney(reviewRun.sentTotal)
                          : '-',
                      },
                      { label: 'Sent by', value: reviewRun?.sentBy || '-' },
                      { label: 'Sent at', value: reviewRun?.sentAt || '-' },
                    ]}
                  />
                </Grid>
              )}
            </Grid>
          )}

          {run && fetchState !== 'Ready' && (
            <CippDataTable
              title="Arrow files"
              queryKey={`AzureBillingExports-${month}`}
              data={exports}
              simpleColumns={[
                'customer',
                'subscription',
                'state',
                'lines',
                'sell',
                'problem',
              ]}
              cellRenderers={exportCells}
            />
          )}

          {review && (
            <>
              <CippDataTable
                title={`Compared with ${formatMonth(review.previousMonth)}`}
                queryKey={`AzureBillingComparison-${month}`}
                data={(review.comparison ?? []).map((item) => ({
                  customer: item.customer,
                  lastMonth: item.lastMonth,
                  thisMonth: item.thisMonth,
                  change: item.change,
                  changePercent:
                    item.changePct === null ? 'New' : `${item.changePct}%`,
                }))}
                simpleColumns={[
                  'customer',
                  'lastMonth',
                  'thisMonth',
                  'change',
                  'changePercent',
                ]}
                cellRenderers={comparisonCells}
              />
              <CippDataTable
                title="Charges to send"
                queryKey={`AzureBillingCharges-${month}`}
                data={sendCharges}
                simpleColumns={[
                  'customer',
                  'chargeName',
                  'contract',
                  'billable',
                  'newThisMonth',
                  'cost',
                  'price',
                ]}
                cellRenderers={chargeCells}
              />
              <CippDataTable
                title="Not sent"
                queryKey={`AzureBillingNotSent-${month}`}
                data={notSent}
                simpleColumns={[
                  'customer',
                  'subscription',
                  'resourceGroup',
                  'state',
                  'reason',
                  'sell',
                ]}
                cellRenderers={notSentCells}
              />
            </>
          )}
        </Stack>
      </Container>

      <CippApiDialog
        title="Fetch from Arrow"
        createDialog={fetchDialog}
        fields={[]}
        api={{
          type: 'POST',
          url: '/api/ExecAzureBillingFetch',
          data: { billMonth: `!${month}` },
          confirmText: `Ask Arrow for the Azure usage of ${formatMonth(month)}? Arrow prepares one file per subscription; this page checks on them every few seconds while it is open.`,
          relatedQueryKeys: ['AzureBillingRuns'],
          onSuccess: refresh,
        }}
      />
      <CippApiDialog
        title="Fetch again"
        createDialog={refetchDialog}
        fields={[]}
        api={{
          type: 'POST',
          url: '/api/ExecAzureBillingFetch',
          data: { billMonth: `!${month}`, force: true },
          confirmText: `Fetch ${formatMonth(month)} from Arrow again? The new data replaces the current data. When the totals match the last fetch, the month can be sent.`,
          relatedQueryKeys: ['AzureBillingRuns'],
          onSuccess: refresh,
        }}
      />
      <CippApiDialog
        title={testMode?.enabled ? 'Test send' : 'Send to Autotask'}
        createDialog={sendDialog}
        fields={[]}
        api={{
          type: 'POST',
          url: '/api/ExecAzureBillingSend',
          data: { billMonth: `!${month}` },
          confirmText: testMode?.enabled
            ? `Send ${sendCount} test charges (${formatMoney(sendTotal)}) to test contract ${testMode.contractId}?`
            : `Send ${sendCount} charges (${formatMoney(sendTotal)}) for ${formatMonth(month)} to Autotask? A sent month cannot be fetched or sent again.`,
          ...(testMode?.enabled ? {} : { confirmPhrase: month }),
          relatedQueryKeys: ['AzureBillingRuns'],
          onSuccess: refresh,
        }}
      />
      <CippApiDialog
        title="Clear test send"
        createDialog={resetDialog}
        fields={[]}
        api={{
          type: 'POST',
          url: '/api/ExecAzureBillingResetTest',
          data: { billMonth: `!${month}` },
          confirmText:
            'Clear the test send so it can be run again? The test charges stay in Autotask: the result lists their ids so you can delete them there.',
          onSuccess: refresh,
        }}
      />
    </>
  )
}

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>{page}</DashboardLayout>
)

export default Page
