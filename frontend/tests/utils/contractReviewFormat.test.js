import { describe, it, expect } from 'vitest'
import {
  escapeLicensePattern,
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
