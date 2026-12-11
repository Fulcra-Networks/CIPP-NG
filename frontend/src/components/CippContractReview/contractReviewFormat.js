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

export const NEEDS_ATTENTION = 'Needs attention'
export const ACKNOWLEDGED = 'Acknowledged'
export const ALL_FINDINGS = 'All'
const CHANGED = 'Changed value'

// Gone: an open finding of the previous run that this run does not have. Its status is an old one.
// Only findings that a person acknowledged are left out of this view.
const needsAttention = (row) =>
  !row.acknowledged &&
  (row.change === 'Not checked now' || (!row.gone && row.status !== 'OK'))

// What the Show list on a run's findings offers, in order.
const views = [
  [NEEDS_ATTENTION, needsAttention],
  ['New', (row) => row.change === 'New' && !row.acknowledged],
  ['Still open', (row) => row.change === 'Still open' && !row.acknowledged],
  [CHANGED, (row) => row.changed && !row.acknowledged],
  ['Resolved', (row) => row.change === 'Resolved'],
  [
    'Not checked before',
    (row) => row.change === 'Not checked before' && !row.acknowledged,
  ],
  [
    'Not checked now',
    (row) => row.change === 'Not checked now' && !row.acknowledged,
  ],
  [ACKNOWLEDGED, (row) => row.acknowledged],
  ...statuses.map((status) => [
    status,
    (row) => !row.gone && !row.acknowledged && row.status === status,
  ]),
  [ALL_FINDINGS, () => true],
]

export const filterFindings = (rows, view) =>
  rows.filter(views.find(([name]) => name === view)?.[1] ?? (() => true))

export const findingViews = (rows) =>
  views.map(([name, test]) => ({ name, count: rows.filter(test).length }))

// "3 new, 90 still open (2 with a changed value), 4 resolved", counting acknowledged findings too.
export const changeSummary = (rows) => {
  const count = (change) => rows.filter((row) => row.change === change).length
  const changed = rows.filter((row) => row.changed).length
  return [
    `${count('New')} new`,
    `${count('Still open')} still open${changed ? ` (${changed} with a changed value)` : ''}`,
    `${count('Resolved')} resolved`,
    ...['Not checked before', 'Not checked now']
      .filter((change) => count(change))
      .map((change) => `${count(change)} ${change.toLowerCase()}`),
  ].join(', ')
}

export const canAcknowledge = (row) =>
  !row.gone &&
  !row.acknowledged &&
  ['Mismatch', 'Review', 'Info'].includes(row.status)

// The reason an acknowledged finding was accepted, or why it is back.
export const acknowledgementText = (finding) => {
  if (!finding.acknowledgedReason) return ''
  const by = `${finding.acknowledgedReason} (${finding.acknowledgedBy}, ${formatDateTime(finding.acknowledgedAt)})`
  return finding.acknowledged
    ? by
    : `No longer applies, because the finding changed or came back. Earlier reason: ${by}`
}
