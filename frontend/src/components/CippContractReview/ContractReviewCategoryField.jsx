import { useEffect } from 'react'
import { useWatch } from 'react-hook-form'
import { Typography } from '@mui/material'
import { ApiGetCall } from '../../api/ApiCall'
import { CippFormComponent } from '../CippComponents/CippFormComponent'

// Saved categories hold ids only. One that Autotask does not return stays in the list as its id.
export const ContractReviewCategoryField = ({ formControl, name }) => {
  const categories = ApiGetCall({
    url: '/api/ListAzureBillingAutotask',
    data: { type: 'cicategories' },
    queryKey: 'ContractReviewCategories',
  })
  const selected = useWatch({ control: formControl.control, name })
  const options = Array.isArray(categories.data)
    ? categories.data.map((item) => ({
        label: item.name || `${item.id}`,
        value: `${item.id}`,
      }))
    : []

  useEffect(() => {
    if (!Array.isArray(categories.data)) return
    const names = new Map(
      categories.data.map((item) => [`${item.id}`, item.name || `${item.id}`])
    )
    const current = selected ?? []
    const isStale = (item) =>
      names.has(item?.value) && names.get(item.value) !== item.label
    if (current.some(isStale)) {
      formControl.setValue(
        name,
        current.map((item) =>
          isStale(item)
            ? { value: item.value, label: names.get(item.value) }
            : item
        )
      )
    }
  }, [categories.data, selected, formControl, name])

  return (
    <>
      <CippFormComponent
        type="autoComplete"
        name={name}
        label="Autotask configuration item categories counted as PCs (leave empty to count every category)"
        formControl={formControl}
        multiple
        creatable={false}
        options={options}
        isFetching={categories.isFetching}
      />
      {categories.isError && (
        <Typography variant="body2" color="error">
          Could not read the categories from Autotask. Your saved categories are
          shown by id and are kept when you save.
        </Typography>
      )}
    </>
  )
}
