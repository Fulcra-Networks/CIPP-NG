import { Alert, Stack, Typography } from '@mui/material'
import { ApiGetCall } from '../../api/ApiCall'
import { CippDataTable } from '../CippTable/CippDataTable'
import { linkActions, toLinkRow } from './ContractReviewLinkFields'

const join = (items) => (items ?? []).join(', ')

const toDisplayRow = (link) => ({
  ...link,
  status: link.enabled ? 'Reviewed' : 'Not reviewed',
  microsoftAndSoftwareContracts: join(link.microsoftContractNames),
  userServices: join(link.userServiceIds),
  pcServices: join(link.pcServiceIds),
  servicesBilledByGroup: join(
    link.groupServices?.map(
      (item) =>
        `${item.serviceName}: ${join(item.groups?.map((group) => group.name || group.id))}`
    )
  ),
  ncentralCustomer: link.ncentralCustomerId,
  admins: join(link.adminAccounts),
  shared: join(link.sharedAccounts),
})

// The Autotask companies one tenant is linked to, each with the actions that change its link.
export const CippContractReviewTenantLinks = ({ customerId }) => {
  // Its own query, so the list follows saves made from this drawer.
  const links = ApiGetCall({
    url: '/api/ListContractReviewLinks',
    queryKey: 'ContractReviewLinks-detail',
  })
  const tenant = (links.data ?? []).find?.(
    (item) => item.customerId === customerId
  )
  const rows = (tenant?.companies ?? []).map((company) =>
    toDisplayRow(toLinkRow(tenant, company))
  )

  if (links.isError) {
    return (
      <Alert severity="error">Could not read the tenant&apos;s links.</Alert>
    )
  }
  return (
    <Stack spacing={1}>
      <Typography variant="body2" color="text.secondary">
        {rows.length
          ? 'Each review adds up the units of every company linked here.'
          : 'This tenant is not linked yet. Use Link an Autotask company in the row actions.'}
      </Typography>
      <CippDataTable
        title="Autotask companies"
        queryKey={`ContractReviewLinks-tenant-${customerId}`}
        data={rows}
        isFetching={links.isFetching}
        simpleColumns={[
          'companyName',
          'contractName',
          'microsoftAndSoftwareContracts',
          'status',
          'userServices',
          'pcServices',
          'servicesBilledByGroup',
          'ncentralCustomer',
          'admins',
          'shared',
          'updatedBy',
          'updatedAt',
        ]}
        actions={linkActions}
        noCard
      />
    </Stack>
  )
}
