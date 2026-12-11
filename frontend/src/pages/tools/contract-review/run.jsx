import { useMemo, useState } from 'react'
import { useRouter } from 'next/router'
import {
  Alert,
  Button,
  Container,
  Link,
  MenuItem,
  Stack,
  TextField,
  Typography,
} from '@mui/material'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { ApiGetCall } from '../../../api/ApiCall'
import { CippHead } from '../../../components/CippComponents/CippHead'
import { CippPropertyListCard } from '../../../components/CippCards/CippPropertyListCard'
import { CippDataTable } from '../../../components/CippTable/CippDataTable'
import { CippIcons } from '../../../utils/icon-registry'
import { usePermissions } from '../../../hooks/use-permissions'
import { markServiceAction } from '../../../components/CippContractReview/ContractReviewProductFields'
import {
  escapeLicensePattern,
  formatDateTime,
  runState,
  sections,
  statuses,
  unassignedLicense,
  unmappedServiceId,
} from '../../../components/CippContractReview/contractReviewFormat'

const NOT_OK = 'Needs attention'
const ALL = 'All'

const offCanvas = {
  extendedInfoFields: [
    'section',
    'scope',
    'check',
    'status',
    'expected',
    'actual',
    'action',
    'detail',
  ],
}

const ignoreAction = {
  label: 'Add to Ignored',
  type: 'POST',
  url: '/api/ExecContractReviewIgnoreLicense',
  icon: <CippIcons.Block />,
  hideBulk: true,
  confirmText:
    'Ignore this license in ALL tenants, not only this one? From the next review it is listed as Info with your reason instead of as a mismatch.',
  fields: [
    {
      type: 'textField',
      name: 'match',
      label: 'License name or pattern to ignore in all tenants',
      disableVariables: true,
      helperText:
        'Matches only this license. Use * as a wildcard to match more; a ` before a character matches it literally.',
      validators: {
        validate: (value) =>
          !!value?.trim() || 'Enter the license name or pattern.',
      },
    },
    {
      type: 'textField',
      name: 'note',
      label: 'Reason (required)',
      disableVariables: true,
      validators: {
        validate: (value) =>
          !!value?.trim() || 'Enter the reason this license is ignored.',
      },
    },
  ],
  defaultvalues: (row) => ({
    match: escapeLicensePattern(unassignedLicense(row)),
    note: '',
  }),
  customDataformatter: (row, action, form) => ({
    match: form.match,
    note: form.note,
  }),
  relatedQueryKeys: ['ContractReviewSettings'],
}

const Page = () => {
  const router = useRouter()
  const runId = `${router.query.runId ?? ''}`
  const validRun = /^\d{19}$/.test(runId)
  const [statusFilter, setStatusFilter] = useState(NOT_OK)
  const { checkPermissions } = usePermissions()
  const canIgnore = checkPermissions(['CIPP.Extension.ReadWrite'])
  const sectionActions = useMemo(
    () => ({
      'License Review': [
        {
          ...ignoreAction,
          hideCondition: (row) => !canIgnore || !unassignedLicense(row),
        },
      ],
      'Microsoft License Review': [
        {
          ...markServiceAction,
          hideCondition: (row) => !canIgnore || !unmappedServiceId(row),
        },
      ],
    }),
    [canIgnore]
  )

  const runs = ApiGetCall({
    url: '/api/ListContractReviewRuns',
    queryKey: 'ContractReviewRuns',
    waiting: validRun,
  })
  const findings = ApiGetCall({
    url: '/api/ListContractReviewFindings',
    data: { runId },
    queryKey: `ContractReviewFindings-${runId}`,
    waiting: validRun,
  })

  const run = Array.isArray(runs.data)
    ? runs.data.find((item) => item.runId === runId)
    : undefined
  const rows = (Array.isArray(findings.data) ? findings.data : []).map(
    (item) => ({
      section: item.section,
      scope: item.scope,
      check: item.check,
      checkId: item.checkId,
      subject: item.subject,
      status: item.status,
      expected: item.expected,
      actual: item.actual,
      action: item.action,
      detail: item.detail,
    })
  )
  const shown = rows.filter((item) =>
    statusFilter === ALL
      ? true
      : statusFilter === NOT_OK
        ? item.status !== 'OK'
        : item.status === statusFilter
  )
  const otherSections = [
    ...new Set(
      shown.map((item) => item.section).filter((s) => !sections.includes(s))
    ),
  ]

  if (!validRun) {
    return (
      <Container maxWidth="xl" sx={{ py: 2 }}>
        <Alert severity="warning">
          Choose a run from the Contract Review list.
        </Alert>
      </Container>
    )
  }

  return (
    <>
      <CippHead title="Contract Review findings" />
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
                onClick={() => router.push('/tools/contract-review')}
              >
                All runs
              </Button>
              <Typography variant="h5">Contract Review findings</Typography>
            </Stack>
            <TextField
              select
              size="small"
              label="Show"
              value={statusFilter}
              onChange={(event) => setStatusFilter(event.target.value)}
              sx={{ minWidth: 200 }}
            >
              {[NOT_OK, ALL, ...statuses].map((option) => (
                <MenuItem key={option} value={option}>
                  {option}
                </MenuItem>
              ))}
            </TextField>
          </Stack>

          {findings.isError && (
            <Alert severity="error">
              {findings.error?.response?.data?.Results ??
                'Could not read the findings of this run.'}
            </Alert>
          )}
          {run && runState(run) === 'Running' && (
            <Alert severity="info">
              This review is still running. Findings appear as each tenant
              finishes; refresh the page to see more.
            </Alert>
          )}

          {run && (
            <CippPropertyListCard
              title="Run"
              showDivider={false}
              propertyItems={[
                { label: 'State', value: runState(run) },
                { label: 'Started', value: formatDateTime(run.startedAt) },
                { label: 'Started by', value: run.startedBy || '-' },
                {
                  label: 'Contract units compared as of',
                  value: run.compareDate,
                },
                {
                  label: 'Oldest reporting data used',
                  value: formatDateTime(run.cacheAsOf) || '-',
                },
                {
                  label: 'Findings',
                  value: statuses
                    .map((status) => `${status}: ${run[`count${status}`] ?? 0}`)
                    .join(', '),
                },
                ...(run.sopUrl
                  ? [
                      {
                        label: 'How to fix',
                        value: (
                          <Link
                            href={run.sopUrl}
                            target="_blank"
                            rel="noopener noreferrer"
                          >
                            Open the review procedure
                          </Link>
                        ),
                      },
                    ]
                  : []),
              ]}
            />
          )}

          {[...sections, ...otherSections].map((section) => (
            <CippDataTable
              key={section}
              title={section}
              queryKey={`ContractReviewFindings-${runId}-${section}`}
              data={shown.filter((item) => item.section === section)}
              isFetching={findings.isFetching}
              simpleColumns={['scope', 'check', 'status', 'expected', 'actual']}
              actions={sectionActions[section]}
              offCanvas={offCanvas}
              offCanvasOnRowClick
            />
          ))}
        </Stack>
      </Container>
    </>
  )
}

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>{page}</DashboardLayout>
)

export default Page
