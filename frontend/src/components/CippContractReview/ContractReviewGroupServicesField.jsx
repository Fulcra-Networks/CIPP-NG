import { useMemo } from 'react'
import { useFieldArray, useWatch } from 'react-hook-form'
import { Box, Button, IconButton, Stack, Typography } from '@mui/material'
import { ApiGetCall } from '../../api/ApiCall'
import { CippFormComponent } from '../CippComponents/CippFormComponent'
import { CippIcons } from '../../utils/icon-registry'

const isDynamic = (group) => group?.groupTypes?.includes('DynamicMembership')

// Pairs of one Autotask service on the link's contracts and the groups whose members it bills.
export const ContractReviewGroupServicesField = ({
  formControl,
  row,
  name = 'groupServices',
}) => {
  const { fields, append, remove } = useFieldArray({
    control: formControl.control,
    name,
  })
  const [contract, microsoftContracts] = useWatch({
    control: formControl.control,
    name: ['contract', 'microsoftContracts'],
  })
  const contractIds = [
    ...new Set(
      [contract, ...(microsoftContracts ?? [])]
        .map((item) => item?.value)
        .filter(Boolean)
    ),
  ]
  const services = ApiGetCall({
    url: '/api/ListAzureBillingAutotask',
    data: contractIds.map((contractId) => ({ type: 'services', contractId })),
    bulkRequest: true,
    queryKey: `ContractReviewServices-all-${contractIds.join('-')}`,
    waiting: contractIds.length > 0,
  })
  const lists = services.data
  const options = useMemo(() => {
    const names = new Map()
    for (const list of Array.isArray(lists) ? lists : []) {
      for (const item of Array.isArray(list) ? list : []) {
        names.set(item.id, item.name)
      }
    }
    return [...names].map(([value, label]) => ({ value, label }))
  }, [lists])
  const failed =
    services.isError ||
    (Array.isArray(lists) && lists.some((list) => !Array.isArray(list)))

  return (
    <Stack spacing={1}>
      <Typography variant="subtitle2">Services billed by group</Typography>
      <Typography variant="body2" color="text.secondary">
        For software billed by who is in a group, when the group assigns no
        Microsoft license. Reviews compare the group members with the units of
        the service.
      </Typography>
      {failed && (
        <Typography variant="body2" color="error">
          Could not read the services of every contract from Autotask. Close
          this and try again.
        </Typography>
      )}
      {fields.map((field, index) => (
        <Stack
          key={field.id}
          direction="row"
          spacing={1}
          sx={{ alignItems: 'flex-start' }}
        >
          <Box sx={{ flex: 1, minWidth: 0 }}>
            <CippFormComponent
              type="autoComplete"
              formControl={formControl}
              name={`${name}.${index}.service`}
              label="Autotask service"
              multiple={false}
              creatable={false}
              options={options}
              isFetching={services.isFetching}
              validators={{ required: 'Choose the service.' }}
            />
          </Box>
          <Box sx={{ flex: 1, minWidth: 0 }}>
            <CippFormComponent
              type="autoComplete"
              formControl={formControl}
              name={`${name}.${index}.groups`}
              label="Groups"
              multiple
              creatable={false}
              api={{
                url: '/api/ListGroups',
                tenantFilter: row?.defaultDomainName,
                labelField: (group) =>
                  isDynamic(group)
                    ? `${group.displayName} (dynamic, cannot be counted)`
                    : group.displayName,
                valueField: 'id',
                addedField: { groupName: 'displayName' },
                queryKey: `ContractReviewGroups-${row?.defaultDomainName}`,
              }}
              validators={{
                validate: (value) =>
                  value?.length > 0 || 'Choose at least one group.',
              }}
            />
          </Box>
          <IconButton
            aria-label="Remove service"
            onClick={() => remove(index)}
            size="small"
            sx={{ mt: 1 }}
          >
            <CippIcons.Delete fontSize="small" />
          </IconButton>
        </Stack>
      ))}
      <Box>
        <Button
          size="small"
          startIcon={<CippIcons.Add />}
          disabled={!contractIds.length}
          onClick={() => append({ service: null, groups: [] })}
        >
          Add a service billed by group
        </Button>
      </Box>
      {!contractIds.length && (
        <Typography variant="body2" color="text.secondary">
          Choose a contract first.
        </Typography>
      )}
    </Stack>
  )
}
