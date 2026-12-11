import { useEffect } from 'react'
import { useForm, useWatch } from 'react-hook-form'
import {
  Alert,
  Box,
  Button,
  Card,
  CardContent,
  CardHeader,
  Divider,
  Skeleton,
  Stack,
  Typography,
} from '@mui/material'
import Link from 'next/link'
import { ApiGetCall } from '../../api/ApiCall'
import CippFormSection from '../CippFormPages/CippFormSection'
import { CippFormComponent } from '../CippComponents/CippFormComponent'
import { CippApiDialog } from '../CippComponents/CippApiDialog'
import { CippPropertyListCard } from '../CippCards/CippPropertyListCard'
import { useDialog } from '../../hooks/use-dialog'
import { PermissionButton } from '../../utils/permissions'
import {
  formatDateTime,
  scheduleProblems,
  subIssueOptions,
  toScheduleBody,
  toScheduleForm,
} from './contractReviewFormat'

const asOptions = (items) =>
  (items ?? []).map((item) => ({ label: item.label, value: `${item.value}` }))

const ScheduleExplainer = () => (
  <Alert severity="info">
    <Typography variant="body2" sx={{ mb: 1 }}>
      The monthly review runs from a task in the scheduler. Set the task to{' '}
      <strong>one tenant</strong>, never All Tenants or a tenant group: those
      run a task once for every tenant, which would mean one ticket per client.
      The tenant you choose does not limit the review. It always covers every
      linked client.
    </Typography>
    <Typography variant="body2">
      The scheduler cannot repeat a task monthly, so the task runs every day and
      only starts the review on the review day below. If CIPP misses that day,
      the review starts at the next daily check. It never runs twice in one
      month. On other days the task's result says when the next review is.
    </Typography>
  </Alert>
)

const TicketSettingsForm = ({ schedule, loadedAt, options }) => {
  const formControl = useForm({
    mode: 'onChange',
    defaultValues: toScheduleForm(schedule),
  })
  useEffect(() => {
    formControl.reset(toScheduleForm(schedule))
  }, [loadedAt]) // eslint-disable-line react-hooks/exhaustive-deps

  const issueType = useWatch({
    control: formControl.control,
    name: 'ticketIssueType',
  })
  const ticketOptions = options.data ?? {}
  const loading = options.isFetching

  return (
    <CippFormSection
      formControl={formControl}
      postUrl="/api/ExecContractReviewSchedule"
      customDataformatter={toScheduleBody}
      relatedQueryKeys={['ContractReviewSchedule']}
      resetForm={false}
    >
      <Stack spacing={2}>
        <CippFormComponent
          type="number"
          name="dayOfMonth"
          label="Review day of the month (1 to 31; a day past the end of a month runs on its last day)"
          formControl={formControl}
          validators={{
            required: 'Enter a day from 1 to 31.',
            validate: (value) =>
              (Number.isInteger(Number(value)) &&
                Number(value) >= 1 &&
                Number(value) <= 31) ||
              'Enter a day from 1 to 31.',
          }}
        />
        <Typography variant="subtitle1">Autotask ticket</Typography>
        <Typography variant="body2" color="text.secondary">
          When the monthly review finishes, one ticket with its summary and a
          link to it is raised here. The ticket is a service request, status
          New, and not assigned to anyone.
        </Typography>
        {options.isError && (
          <Alert severity="warning">
            Could not read the companies and queues from Autotask. The saved
            values are kept when you save.
          </Alert>
        )}
        <CippFormComponent
          type="autoComplete"
          name="ticketCompany"
          label="Company"
          formControl={formControl}
          multiple={false}
          creatable={false}
          options={asOptions(ticketOptions.companies)}
          isFetching={loading}
        />
        <CippFormComponent
          type="autoComplete"
          name="ticketQueue"
          label="Queue"
          formControl={formControl}
          multiple={false}
          creatable={false}
          options={asOptions(ticketOptions.queues)}
          isFetching={loading}
        />
        <CippFormComponent
          type="autoComplete"
          name="ticketIssueType"
          label="Issue type (optional)"
          formControl={formControl}
          multiple={false}
          creatable={false}
          options={asOptions(ticketOptions.issueTypes)}
          isFetching={loading}
        />
        <CippFormComponent
          type="autoComplete"
          name="ticketSubIssueType"
          label="Sub-issue type (optional)"
          formControl={formControl}
          multiple={false}
          creatable={false}
          disabled={!issueType}
          options={subIssueOptions(ticketOptions.subIssueTypes, issueType)}
          isFetching={loading}
        />
        <CippFormComponent
          type="autoComplete"
          name="ticketPriority"
          label="Priority"
          formControl={formControl}
          multiple={false}
          creatable={false}
          options={asOptions(ticketOptions.priorities)}
          isFetching={loading}
        />
        <CippFormComponent
          type="textField"
          name="ticketTitlePrefix"
          label="Text before the ticket title (optional)"
          formControl={formControl}
          fullWidth
        />
      </Stack>
    </CippFormSection>
  )
}

const TaskCard = ({ task }) => (
  <CippPropertyListCard
    title={task.name || 'Contract Review'}
    showDivider={false}
    propertyItems={[
      { label: 'Tenant', value: task.tenant || '-' },
      {
        label: 'Repeats',
        value: task.recurrence === '1d' ? 'Every day' : task.recurrence || '-',
      },
      {
        label: 'Status',
        value: task.disabled ? 'Disabled' : task.state || '-',
      },
      { label: 'Next check', value: formatDateTime(task.nextRun) || '-' },
      { label: 'Last check', value: formatDateTime(task.lastRun) || '-' },
      { label: 'Last result', value: task.lastResult || '-' },
    ]}
    actionButton={
      <Button
        component={Link}
        href={`/cipp/scheduler/task?id=${task.id}`}
        size="small"
      >
        Open in the scheduler
      </Button>
    }
  />
)

export const CippContractReviewSchedule = () => {
  const schedule = ApiGetCall({
    url: '/api/ListContractReviewSchedule',
    queryKey: 'ContractReviewSchedule',
    staleTime: 0,
  })
  const options = ApiGetCall({
    url: '/api/ListContractReviewTicketOptions',
    queryKey: 'ContractReviewTicketOptions',
  })
  const tenants = ApiGetCall({
    url: '/api/ListTenants',
    data: { AllTenantSelector: false },
    queryKey: 'ListTenants-notAllTenants-ContractReviewSchedule',
  })
  const createDialog = useDialog()
  const testDialog = useDialog()
  const loaded = schedule.isSuccess && schedule.isFetchedAfterMount
  const tasks = schedule.data?.tasks ?? []
  const problems = scheduleProblems(tasks)
  const tenantOptions = (Array.isArray(tenants.data) ? tenants.data : []).map(
    (tenant) => ({
      label: `${tenant.displayName} (${tenant.defaultDomainName})`,
      value: tenant.defaultDomainName,
    })
  )

  return (
    <Card>
      <CardHeader
        title="Monthly review"
        subheader="Runs the review once a month from the scheduler and raises an Autotask ticket with the results."
      />
      <Divider />
      <CardContent>
        <Stack spacing={2}>
          <ScheduleExplainer />
          {schedule.isError && (
            <Alert severity="error">
              Could not read the monthly review settings. Reload the page to try
              again.
            </Alert>
          )}
          {!loaded && !schedule.isError && (
            <Skeleton variant="rounded" height={120} />
          )}
          {loaded && (
            <>
              {problems.map((problem) => (
                <Alert severity="warning" key={problem}>
                  {problem}
                </Alert>
              ))}
              {tasks.length === 0 ? (
                <Alert
                  severity="warning"
                  action={
                    <PermissionButton
                      requiredPermissions={['CIPP.Extension.ReadWrite']}
                      size="small"
                      onClick={() => createDialog.handleOpen()}
                    >
                      Create schedule
                    </PermissionButton>
                  }
                >
                  There is no scheduler task for the monthly review yet, so it
                  does not run.
                </Alert>
              ) : (
                tasks.map((task) => <TaskCard task={task} key={task.id} />)
              )}
              <Box>
                <Button component={Link} href="/cipp/scheduler" size="small">
                  Open the scheduler
                </Button>
              </Box>
            </>
          )}
        </Stack>
      </CardContent>
      <Divider />
      {loaded && (
        <TicketSettingsForm
          schedule={schedule.data}
          loadedAt={schedule.dataUpdatedAt}
          options={options}
        />
      )}
      <Divider />
      <CardContent>
        <Stack direction="row" spacing={2} alignItems="center">
          <PermissionButton
            requiredPermissions={['CIPP.Extension.ReadWrite']}
            variant="outlined"
            onClick={() => testDialog.handleOpen()}
          >
            Send test ticket
          </PermissionButton>
          <Typography variant="body2" color="text.secondary">
            Raises a test ticket in Autotask with the saved settings. Save your
            changes first.
          </Typography>
        </Stack>
      </CardContent>

      <CippApiDialog
        title="Create schedule"
        createDialog={createDialog}
        fields={[
          {
            type: 'autoComplete',
            name: 'tenantFilter',
            label: 'Tenant to set the task to (any one tenant)',
            multiple: false,
            creatable: false,
            options: tenantOptions,
            isFetching: tenants.isFetching,
            validators: { required: 'Choose one tenant.' },
          },
        ]}
        api={{
          type: 'POST',
          url: '/api/ExecContractReviewSchedule',
          data: { Action: '!CreateSchedule' },
          confirmText:
            'Add a scheduler task that checks every day and runs the contract review on the review day? The review covers every linked client, whichever tenant you choose here.',
          relatedQueryKeys: ['ContractReviewSchedule'],
        }}
      />
      <CippApiDialog
        title="Send test ticket"
        createDialog={testDialog}
        fields={[]}
        api={{
          type: 'POST',
          url: '/api/ExecContractReviewSchedule',
          data: { Action: '!TestTicket' },
          confirmText:
            'Raise a test ticket in Autotask with the saved company and queue? You can close it once you have seen it.',
        }}
      />
    </Card>
  )
}

export default CippContractReviewSchedule
