import { Alert } from '@mui/material'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { CippTablePage } from '../../../components/CippComponents/CippTablePage'
import { CippApiDialog } from '../../../components/CippComponents/CippApiDialog'
import { CippContractReviewProductTenants } from '../../../components/CippContractReview/CippContractReviewProductTenants'
import {
  otherSoftwareDialog,
  productActions,
} from '../../../components/CippContractReview/ContractReviewProductFields'
import { useDialog } from '../../../hooks/use-dialog'
import { PermissionButton } from '../../../utils/permissions'
import { CippIcons } from '../../../utils/icon-registry'
import tabOptions from './tabOptions.json'

const offCanvas = {
  size: 'xl',
  extendedInfoFields: [
    'name',
    'kind',
    'status',
    'serviceNames',
    'reason',
    'updatedBy',
    'updatedAt',
  ],
  children: (row) =>
    row.kind === 'Microsoft product' ? (
      <CippContractReviewProductTenants skuId={row.id} />
    ) : null,
}

const MarkOtherSoftware = () => {
  const dialog = useDialog()
  return (
    <>
      <PermissionButton
        requiredPermissions={['CIPP.Extension.ReadWrite']}
        variant="contained"
        size="small"
        startIcon={<CippIcons.Block />}
        onClick={() => dialog.handleOpen()}
      >
        Mark a service as not Microsoft
      </PermissionButton>
      <CippApiDialog createDialog={dialog} {...otherSoftwareDialog} />
    </>
  )
}

const Page = () => (
  <CippTablePage
    title="Contract Review products"
    tenantInTitle={false}
    tableFilter={
      <Alert severity="info">
        Products the linked tenants own, and the Autotask services that bill
        them. Click a product to see its tenants and to bill it differently for
        one of them.
      </Alert>
    }
    apiUrl="/api/ListContractReviewProducts"
    queryKey="ContractReviewProducts"
    simpleColumns={[
      'name',
      'kind',
      'status',
      'serviceNames',
      'overrides',
      'reason',
    ]}
    cardButton={<MarkOtherSoftware />}
    actions={productActions}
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
