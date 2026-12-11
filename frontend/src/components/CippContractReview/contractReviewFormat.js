// Shared display helpers for the Contract Review pages.

export const sections = [
  'User Service Review',
  'PC Service Review',
  'Devices not on contract',
  'Device Review',
  'License Review',
  'Microsoft License Review',
  'Group License Review',
]

export const statuses = ['Mismatch', 'Review', 'Error', 'Info', 'OK']

// A run still marked running after two hours stopped without finishing.
export const runState = (run) => {
  if (!run) return ''
  if (run.state === 'Running') {
    const started = Date.parse(run.startedAt ?? '')
    if (!Number.isNaN(started) && Date.now() - started > 2 * 60 * 60 * 1000)
      return 'Did not finish'
    return 'Running'
  }
  return run.state ?? ''
}

export const formatDateTime = (value) => {
  const parsed = Date.parse(value ?? '')
  return Number.isNaN(parsed) ? '' : new Date(parsed).toLocaleString()
}

// Unix seconds from the date picker -> 'yyyy-MM-dd' in local time.
export const toDateOnly = (seconds) => {
  if (!seconds) return ''
  const date = new Date(Number(seconds) * 1000)
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`
}

const unassignedSuffix = ': unassigned'

// The license an unassigned-license finding is about, or '' for any other finding. The finding
// stores the name only in its check text, as "<license>: unassigned".
export const unassignedLicense = (finding) =>
  finding?.checkId === 'LicenseUnassigned' &&
  finding.status === 'Mismatch' &&
  finding.check?.endsWith(unassignedSuffix)
    ? finding.check.slice(0, -unassignedSuffix.length)
    : ''

// The Autotask service id of a service-without-product finding, or '' for any other finding. Its
// subject is "<contract id>|<service id>".
export const unmappedServiceId = (finding) =>
  finding?.checkId === 'MicrosoftServiceUnmapped'
    ? (/^\d+\|(\d+)$/.exec(finding.subject ?? '')?.[1] ?? '')
    : ''

// Ignored licenses are matched as PowerShell wildcard patterns; this makes a name match only itself.
export const escapeLicensePattern = (name) => name.replace(/[`*?[\]]/g, '`$&')
