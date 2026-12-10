import { useEffect } from 'react'
import { useForm } from 'react-hook-form'
import {
  Alert,
  Box,
  Card,
  CardContent,
  CardHeader,
  Divider,
  Stack,
  Typography,
} from '@mui/material'
import { Layout as DashboardLayout } from '../../../layouts/index'
import { TabbedLayout } from '../../../layouts/TabbedLayout'
import { ApiGetCall } from '../../../api/ApiCall'
import CippFormSection from '../../../components/CippFormPages/CippFormSection'
import { CippFormComponent } from '../../../components/CippComponents/CippFormComponent'
import { CippFormInputArray } from '../../../components/CippComponents/CippFormInputArray'
import tabOptions from './tabOptions.json'

const defaultDeviceClasses = ['Workstations - Windows', 'Laptop - Windows']
const asOptions = (items) =>
  (items ?? []).map((item) => ({ label: `${item}`, value: `${item}` }))
const values = (items) => (items ?? []).map((item) => item?.value ?? item)

const toForm = (settings) => ({
  ciCategoryIds: asOptions(settings?.ciCategoryIds),
  licenseNotes: (settings?.licenseNotes ?? []).map((note) => ({
    Key: note.match,
    Value: note.note,
  })),
  sopUrl: settings?.sopUrl ?? '',
  ncentralDeviceClasses: asOptions(settings?.ncentralDeviceClasses),
})

const toBody = (form) => ({
  ciCategoryIds: values(form.ciCategoryIds),
  licenseNotes: (form.licenseNotes ?? []).map((note) => ({
    match: note?.Key ?? '',
    note: note?.Value ?? '',
  })),
  sopUrl: form.sopUrl ?? '',
  ncentralDeviceClasses: values(form.ncentralDeviceClasses),
})

const Page = () => {
  const settings = ApiGetCall({
    url: '/api/ListContractReviewSettings',
    queryKey: 'ContractReviewSettings',
  })
  const formControl = useForm({ mode: 'onChange', defaultValues: toForm() })

  useEffect(() => {
    if (settings.isSuccess) {
      formControl.reset(toForm(settings.data))
    }
  }, [settings.isSuccess, settings.dataUpdatedAt]) // eslint-disable-line react-hooks/exhaustive-deps

  return (
    <Box sx={{ py: 2 }}>
      <Card>
        <CardHeader
          title="Contract Review settings"
          subheader="Used by every review. A change applies from the next review."
        />
        <Divider />
        {settings.isError ? (
          <CardContent>
            <Alert severity="error">
              Could not read the Contract Review settings.
            </Alert>
          </CardContent>
        ) : (
          <CippFormSection
            formControl={formControl}
            postUrl="/api/ExecContractReviewSettings"
            customDataformatter={toBody}
            relatedQueryKeys={['ContractReviewSettings']}
            resetForm={false}
          >
            <Stack spacing={3}>
              <CippFormComponent
                type="autoComplete"
                name="ciCategoryIds"
                label="Autotask configuration item categories counted as PCs, by id (leave empty to count every category)"
                formControl={formControl}
                multiple
                creatable
                options={[]}
                validators={{
                  validate: (items) =>
                    values(items).every((item) =>
                      /^\d+$/.test(`${item}`.trim())
                    ) || 'Category ids are numbers, such as 12.',
                }}
              />
              <CippFormComponent
                type="autoComplete"
                name="ncentralDeviceClasses"
                label="N-central device classes counted as workstations (leave empty for Workstations - Windows and Laptop - Windows)"
                formControl={formControl}
                multiple
                creatable
                options={asOptions(defaultDeviceClasses)}
              />
              <CippFormComponent
                type="textField"
                name="sopUrl"
                label="Link to your contract review SOP, shown on each review (https)"
                formControl={formControl}
                fullWidth
                validators={{
                  validate: (value) =>
                    !value ||
                    /^https:\/\/[^\s@/]+(\/\S*)?$/i.test(`${value}`.trim()) ||
                    'Enter an https link, without a user name or password.',
                }}
              />
              <Box>
                <Typography variant="subtitle1">
                  Licenses that are unassigned on purpose
                </Typography>
                <Typography
                  variant="body2"
                  color="text.secondary"
                  sx={{ mb: 1 }}
                >
                  A license whose name or SKU matches a pattern is listed as
                  Info with your note, instead of as a mismatch. Use * as a
                  wildcard, for example *Storage*.
                </Typography>
                <CippFormInputArray
                  formControl={formControl}
                  name="licenseNotes"
                  mode="keyValue"
                  keyPlaceholder="License name or SKU pattern"
                  valuePlaceholder="Note shown on the finding"
                />
              </Box>
            </Stack>
          </CippFormSection>
        )}
      </Card>
    </Box>
  )
}

Page.getLayout = (page) => (
  <DashboardLayout usesTenant={false}>
    <TabbedLayout tabOptions={tabOptions}>{page}</TabbedLayout>
  </DashboardLayout>
)

export default Page
