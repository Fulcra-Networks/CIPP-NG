import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import tabOptions from './tabOptions.json'

const join = (values) => (values ?? []).join(', ')

const toRow = (tenant) => ({
  tenant: tenant.Tenant,
  domain: tenant.defaultDomainName,
  linkStatus: tenant.linkStatus,
  autotaskCompanies: tenant.companyNames,
  contracts: tenant.contractNames,
  userServices: join(tenant.companies?.flatMap((c) => c.userServiceIds ?? [])),
  pcServices: join(tenant.companies?.flatMap((c) => c.pcServiceIds ?? [])),
  userLicenses: join(tenant.companies?.flatMap((c) => c.userSkuIds ?? [])),
  customerId: tenant.customerId,
})

const Page = () => (
  <CippTablePage
    title="Contract Review tenants"
    tenantInTitle={false}
    apiUrl="/api/ListContractReviewLinks"
    queryKey="ContractReviewLinks"
    simpleColumns={[
      'tenant',
      'linkStatus',
      'autotaskCompanies',
      'contracts',
      'userServices',
      'pcServices',
    ]}
    dataMap={toRow}
    offCanvas={{
      extendedInfoFields: [
        'tenant',
        'domain',
        'linkStatus',
        'autotaskCompanies',
        'contracts',
        'userServices',
        'pcServices',
        'userLicenses',
      ],
    }}
    offCanvasOnRowClick
  />
)

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>
    <TabbedLayout tabOptions={tabOptions}>{page}</TabbedLayout>
  </DashboardLayout>
)

export default Page
