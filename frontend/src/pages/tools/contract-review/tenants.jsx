import { Alert } from '@mui/material'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import { CippContractReviewTenantLinks } from '../../../components/CippContractReview/CippContractReviewTenantLinks'
import {
  addLinkAction,
  linkActions,
  toLinkRow,
} from '../../../components/CippContractReview/ContractReviewLinkFields'
import tabOptions from './tabOptions.json'

const join = (values) => (values ?? []).join(', ')

// A tenant with one link also carries that link's fields, so its row offers the link actions directly.
const toRow = (tenant) => ({
  ...(tenant.companies?.length === 1
    ? toLinkRow(tenant, tenant.companies[0])
    : {}),
  tenant: tenant.Tenant,
  domain: tenant.defaultDomainName,
  defaultDomainName: tenant.defaultDomainName,
  customerId: tenant.customerId,
  linkStatus: tenant.linkStatus,
  autotaskCompanies: tenant.companyNames,
  contracts: tenant.contractNames,
  microsoftAndSoftwareContracts: join(
    tenant.companies?.flatMap((c) => c.microsoftContractNames ?? [])
  ),
  linkCount: tenant.companies?.length ?? 0,
  userServices: join(tenant.companies?.flatMap((c) => c.userServiceIds ?? [])),
  pcServices: join(tenant.companies?.flatMap((c) => c.pcServiceIds ?? [])),
  userLicenses: join(tenant.companies?.flatMap((c) => c.userSkuIds ?? [])),
})

const offCanvas = {
  size: 'xl',
  extendedInfoFields: [
    'tenant',
    'domain',
    'linkStatus',
    'autotaskCompanies',
    'contracts',
    'microsoftAndSoftwareContracts',
  ],
  children: (row) => (
    <CippContractReviewTenantLinks customerId={row.customerId} />
  ),
}

const Page = () => (
  <CippTablePage
    title="Contract Review tenants"
    tenantInTitle={false}
    tableFilter={
      <Alert severity="info">
        Tenants that are Not linked or Disabled only get the License Review,
        which looks for unassigned licenses.
      </Alert>
    }
    apiUrl="/api/ListContractReviewLinks"
    queryKey="ContractReviewLinks"
    simpleColumns={[
      'tenant',
      'linkStatus',
      'autotaskCompanies',
      'contracts',
      'microsoftAndSoftwareContracts',
      'userServices',
      'pcServices',
    ]}
    dataMap={toRow}
    actions={[addLinkAction, ...linkActions]}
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
