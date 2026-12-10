import { useEffect, useRef } from 'react'
import { useWatch } from 'react-hook-form'
import { Box, Typography } from '@mui/material'
import { CippFormComponent } from '../CippComponents/CippFormComponent'
import { formatMoney, markupMethods, markupPrice } from './azureBillingFormat'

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
  name = 'contract',
  label = 'Contract',
  multiple = false,
  ...props
}) => {
  const company = useWatch({ control: formControl.control, name: 'company' })
  const companyId = company?.value
  const previous = useRef(companyId)
  useEffect(() => {
    if (previous.current !== undefined && previous.current !== companyId) {
      formControl.setValue(name, multiple ? [] : null)
    }
    previous.current = companyId
  }, [companyId, formControl, name, multiple])

  if (!companyId) {
    return (
      <Typography variant="body2" color="text.secondary">
        Choose the company to pick its {label.toLowerCase()}.
      </Typography>
    )
  }
  return (
    <CippFormComponent
      {...props}
      type="autoComplete"
      formControl={formControl}
      name={name}
      label={label}
      multiple={multiple}
      creatable={false}
      api={autotaskApi('contracts', { companyId })}
    />
  )
}

// Shows what each markup formula makes of $100.00 at the markup % in the form, and what is
// left after a tax of that % on the price. The formula in use is in bold. method is fixed for
// an override (it uses the customer's); otherwise it follows the form's markupMethod field.
export const AzureBillingMarkupPreview = ({
  formControl,
  method: fixedMethod,
}) => {
  const [markupPct, formMethod] = useWatch({
    control: formControl.control,
    name: ['markupPct', 'markupMethod'],
  })
  const method = fixedMethod ?? formMethod ?? 'add'
  const pct =
    markupPct === '' || markupPct === null || markupPct === undefined
      ? 0
      : Number(markupPct)
  if (Number.isNaN(pct)) return null
  return (
    <Box sx={{ bgcolor: 'action.hover', borderRadius: 1, p: 1.5 }}>
      <Typography variant="subtitle2">
        On $100.00 of Arrow sell at {pct}% markup
      </Typography>
      {markupMethods.map((item) => {
        const price = markupPrice(100, pct, item.value)
        const kept = price === null ? null : price * (1 - pct / 100)
        return (
          <Typography
            key={item.value}
            variant="body2"
            sx={{ fontWeight: item.value === method ? 700 : 400 }}
          >
            {item.value === 'add'
              ? `Add on top: $100.00 × ${(1 + pct / 100).toFixed(4)} = `
              : `Recover tax: $100.00 ÷ ${(1 - pct / 100).toFixed(4)} = `}
            {price === null
              ? 'not possible at 100% or more'
              : `${formatMoney(price)}, leaving ${formatMoney(kept)} after a ${pct}% tax on the price`}
            {item.value === method ? ' (used)' : ''}
          </Typography>
        )
      })}
    </Box>
  )
}
