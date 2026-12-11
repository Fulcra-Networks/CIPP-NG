import { describe, it, expect } from 'vitest'
import {
  acknowledgementText,
  canAcknowledge,
  changeSummary,
  escapeLicensePattern,
  filterFindings,
  findingViews,
  unassignedLicense,
  unmappedServiceId,
} from '../../src/components/CippContractReview/contractReviewFormat'

const finding = {
  checkId: 'LicenseUnassigned',
  status: 'Mismatch',
  check: 'Contoso Plan 1: unassigned',
}

describe('unassignedLicense', () => {
  it('reads the license from an unassigned-license finding', () => {
    expect(unassignedLicense(finding)).toBe('Contoso Plan 1')
    expect(
      unassignedLicense({ ...finding, check: 'A: unassigned: unassigned' })
    ).toBe('A: unassigned')
  })

  it.each([
    { ...finding, status: 'Info', check: 'Contoso Plan 1: unassigned (noted)' },
    { ...finding, status: 'OK', check: 'No unassigned licenses' },
    { ...finding, checkId: 'LicenseCache', status: 'Error' },
    { ...finding, checkId: 'UserCount' },
    undefined,
  ])('is empty for any other finding', (item) => {
    expect(unassignedLicense(item)).toBe('')
  })
})

describe('escapeLicensePattern', () => {
  // ContractReview.Tests.ps1 checks that this escaped pattern matches only this name.
  it('escapes the wildcard characters', () => {
    expect(escapeLicensePattern('Contoso [Plan] 1* (EU)? `x')).toBe(
      'Contoso `[Plan`] 1`* (EU)`? ``x'
    )
  })
})

describe('unmappedServiceId', () => {
  it('returns the service of a service-without-product finding only', () => {
    expect(
      unmappedServiceId({
        checkId: 'MicrosoftServiceUnmapped',
        subject: '12|345',
      })
    ).toBe('345')
    expect(
      unmappedServiceId({
        checkId: 'MicrosoftLicenseUnmapped',
        subject: '12|345',
      })
    ).toBe('')
    expect(unmappedServiceId({ checkId: 'MicrosoftServiceUnmapped' })).toBe('')
  })
})

describe('finding views', () => {
  const row = (id, status, change, more = {}) => ({
    id,
    status,
    change,
    changed: false,
    gone: false,
    acknowledged: false,
    ...more,
  })
  const rows = [
    row('new', 'Mismatch', 'New'),
    row('open', 'Review', 'Still open', { changed: true }),
    row('fixed', 'OK', 'Resolved'),
    row('gone', 'Review', 'Resolved', { gone: true }),
    row('unknown', 'Mismatch', 'Not checked now', { gone: true }),
    row('unknown-ok', 'OK', 'Not checked now'),
    row('accepted', 'Review', 'Still open', { acknowledged: true }),
    row('error', 'Error', 'New'),
    row('info', 'Info', ''),
    row('ok', 'OK', ''),
  ]
  const ids = (view) => filterFindings(rows, view).map((item) => item.id)

  it('leaves only OK, resolved and acknowledged findings out of what needs attention', () => {
    expect(ids('Needs attention')).toEqual([
      'new',
      'open',
      'unknown',
      'unknown-ok',
      'error',
      'info',
    ])
  })

  it('shows each change, the acknowledged findings, and everything', () => {
    expect(ids('New')).toEqual(['new', 'error'])
    expect(ids('Still open')).toEqual(['open'])
    expect(ids('Changed value')).toEqual(['open'])
    expect(ids('Resolved')).toEqual(['fixed', 'gone'])
    expect(ids('Not checked now')).toEqual(['unknown', 'unknown-ok'])
    expect(ids('Acknowledged')).toEqual(['accepted'])
    expect(ids('Review')).toEqual(['open'])
    expect(ids('All')).toHaveLength(rows.length)
  })

  it('counts every view', () => {
    const counts = Object.fromEntries(
      findingViews(rows).map(({ name, count }) => [name, count])
    )
    expect(counts).toMatchObject({ Acknowledged: 1, Resolved: 2, All: 10 })
  })

  it('works on findings without the new fields', () => {
    const old = [{ status: 'Mismatch' }, { status: 'OK' }]
    expect(filterFindings(old, 'Needs attention')).toEqual([old[0]])
    expect(changeSummary(old)).toBe('0 new, 0 still open, 0 resolved')
  })

  it('sums up the changes', () => {
    expect(changeSummary(rows)).toBe(
      '2 new, 2 still open (1 with a changed value), 2 resolved, 2 not checked now'
    )
  })

  it('lets a mismatch, review or info of this run be acknowledged, once', () => {
    expect(rows.filter(canAcknowledge).map((item) => item.id)).toEqual([
      'new',
      'open',
      'info',
    ])
  })
})

describe('acknowledgementText', () => {
  const finding = {
    acknowledged: true,
    acknowledgedReason: 'Agreed',
    acknowledgedBy: 'someone',
    acknowledgedAt: '2030-01-01T00:00:00Z',
  }
  it('gives the reason, and says when it no longer applies', () => {
    expect(acknowledgementText({})).toBe('')
    expect(acknowledgementText(finding)).toMatch(/^Agreed \(someone, /)
    expect(acknowledgementText({ ...finding, acknowledged: false })).toMatch(
      /no longer applies.*Agreed/i
    )
  })
})
