import { useEffect, useRef } from 'react'
import { useWatch } from 'react-hook-form'
import { Typography } from '@mui/material'
import { CippFormComponent } from '../CippComponents/CippFormComponent'

// Autotask lookups for Azure Billing: companies, a company's contracts, billing codes.
export const autotaskApi = (type, extra = {}) => ({
  url: '/api/ListAzureBillingAutotask',
  data: { type, ...extra },
  queryKey: `AzureBillingAutotask-${type}${extra.companyId ? `-${extra.companyId}` : ''}`,
  labelField: 'name',
  valueField: 'id',
})

// An autocomplete value for a stored id and name, or null when there is no id.
export const option = (id, name) =>
  id ? { value: id, label: name || `${id}` } : null

export const companyField = (required) => ({
  type: 'autoComplete',
  name: 'company',
  label: required
    ? 'Autotask company'
    : 'Autotask company (leave empty to keep the customer’s)',
  multiple: false,
  creatable: false,
  api: autotaskApi('companies'),
  ...(required
    ? { validators: { required: 'Choose the Autotask company.' } }
    : {}),
})

// The contract list follows the company chosen in the same form, and a change of company
// clears a contract picked for the previous one.
export const AzureBillingContractField = ({
  formControl,
  label = 'Contract',
}) => {
  const company = useWatch({ control: formControl.control, name: 'company' })
  const companyId = company?.value
  const previous = useRef(companyId)
  useEffect(() => {
    if (previous.current !== undefined && previous.current !== companyId) {
      formControl.setValue('contract', null)
    }
    previous.current = companyId
  }, [companyId, formControl])

  if (!companyId) {
    return (
      <Typography variant="body2" color="text.secondary">
        Choose the company to pick its contract.
      </Typography>
    )
  }
  return (
    <CippFormComponent
      type="autoComplete"
      formControl={formControl}
      name="contract"
      label={label}
      multiple={false}
      creatable={false}
      api={autotaskApi('contracts', { companyId })}
    />
  )
}
