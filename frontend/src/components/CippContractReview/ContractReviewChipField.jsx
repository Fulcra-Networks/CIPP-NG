import { Box } from '@mui/material'
import { CippFormComponent } from '../CippComponents/CippFormComponent'

const valueOf = (item) => item?.value ?? item
const sameValue = (option, item) => valueOf(option) === valueOf(item)

// Typed values as chips. freeSolo makes Enter add the typed text; a plain autocomplete ignores it
// and the Enter then submits the dialog. Enter never submits from here, also when nothing is typed.
export const ContractReviewChipField = ({ options = [], ...props }) => (
  <Box
    onKeyDown={(event) => {
      if (event.key === 'Enter') event.preventDefault()
    }}
  >
    <CippFormComponent
      {...props}
      type="autoComplete"
      multiple
      creatable
      freeSolo
      clearOnBlur
      isOptionEqualToValue={sameValue}
      options={options}
    />
  </Box>
)
