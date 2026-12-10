import NextLink from 'next/link'
import { Link } from '@mui/material'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import { CippApiDialog } from '../../../components/CippComponents/CippApiDialog'
import { useDialog } from '../../../hooks/use-dialog'
import { PermissionButton } from '../../../utils/permissions'
import { CippIcons } from '../../../utils/icon-registry'
import {
  formatDateTime,
  runState,
  toDateOnly,
} from '../../../components/CippContractReview/contractReviewFormat'
import tabOptions from './tabOptions.json'

const toRow = (run) => ({
  runId: run.runId,
  started: formatDateTime(run.startedAt),
  state: runState(run),
  unitsComparedAsOf: run.compareDate,
  linkedTenants: run.tenantCount,
  mismatch: run.countMismatch,
  review: run.countReview,
  error: run.countError,
  info: run.countInfo,
  ok: run.countOK,
  startedBy: run.startedBy,
})

// A finished run's state opens its findings.
const cellRenderers = {
  state: (row, cell) =>
    row.state === 'Complete' ? (
      <Link
        component={NextLink}
        href={`/tools/contract-review/run?runId=${encodeURIComponent(row.runId)}`}
        underline="none"
        title="View findings"
        sx={{ '& .MuiChip-root': { cursor: 'pointer' } }}
      >
        {cell}
      </Link>
    ) : (
      cell
    ),
}

const RunReview = () => {
  const dialog = useDialog()
  return (
    <>
      <PermissionButton
        requiredPermissions={['CIPP.Extension.ReadWrite']}
        variant="contained"
        size="small"
        startIcon={<CippIcons.PlayArrow />}
        onClick={() => dialog.handleOpen()}
      >
        Run review now
      </PermissionButton>
      <CippApiDialog
        title="Run contract review"
        createDialog={dialog}
        fields={[
          {
            type: 'datePicker',
            name: 'compareDate',
            label:
              'Compare contract units as of (leave empty for the 1st of next month)',
            dateTimeType: 'date',
          },
        ]}
        api={{
          type: 'POST',
          url: '/api/ExecContractReviewRun',
          confirmText:
            'Review every linked tenant against its Autotask contract, and every tenant for unassigned licenses? The review runs in the background and shows up in this list when it is done.',
          customDataformatter: (row, action, formData) => ({
            compareDate: toDateOnly(formData?.compareDate),
          }),
          relatedQueryKeys: ['ContractReviewRuns'],
        }}
      />
    </>
  )
}

const Page = () => (
  <CippTablePage
    title="Contract Review"
    tenantInTitle={false}
    apiUrl="/api/ListContractReviewRuns"
    queryKey="ContractReviewRuns"
    simpleColumns={[
      'started',
      'state',
      'unitsComparedAsOf',
      'linkedTenants',
      'mismatch',
      'review',
      'error',
      'info',
      'ok',
      'startedBy',
    ]}
    dataMap={toRow}
    cellRenderers={cellRenderers}
    cardButton={<RunReview />}
    actions={[
      {
        label: 'View findings',
        link: '/tools/contract-review/run?runId=[runId]',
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
