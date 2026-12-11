import { useMemo } from 'react'
import { Alert, Stack, Typography } from '@mui/material'
import { ApiGetCall } from '../../api/ApiCall'
import { CippDataTable } from '../CippTable/CippDataTable'
import { productTenantActions } from './ContractReviewProductFields'

// The linked tenants that own one product, or map it themselves, each with the actions that change its mapping.
export const CippContractReviewProductTenants = ({ skuId }) => {
  // Its own query, so the list follows saves made from this drawer.
  const products = ApiGetCall({
    url: '/api/ListContractReviewProducts',
    queryKey: 'ContractReviewProducts-detail',
  })
  const rows = useMemo(() => {
    const product = Array.isArray(products.data)
      ? products.data.find((item) => item.id === skuId)
      : undefined
    return (product?.tenants ?? []).map((item) => ({
      ...item,
      skuId,
      product: product.name,
    }))
  }, [products.data, skuId])

  if (products.isError) {
    return (
      <Alert severity="error">Could not read the product&apos;s tenants.</Alert>
    )
  }
  return (
    <Stack spacing={1}>
      <Typography variant="body2" color="text.secondary">
        {rows.length
          ? 'A tenant with its own mapping does not use the default.'
          : 'No linked tenant owns this product.'}
      </Typography>
      <CippDataTable
        title="Tenants"
        queryKey={`ContractReviewProducts-tenants-${skuId}`}
        data={rows}
        isFetching={products.isFetching}
        simpleColumns={[
          'tenant',
          'licensesOwned',
          'status',
          'serviceNames',
          'setBy',
          'reason',
        ]}
        actions={productTenantActions}
        noCard
      />
    </Stack>
  )
}
