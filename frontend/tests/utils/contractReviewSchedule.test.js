import { describe, it, expect } from 'vitest'
import {
  scheduleProblems,
  subIssueOptions,
  toScheduleBody,
  toScheduleForm,
} from '../../src/components/CippContractReview/contractReviewFormat'

const task = (more) => ({
  id: 't1',
  recurrence: '1d',
  multiTenant: false,
  disabled: false,
  ...more,
})

describe('scheduleProblems', () => {
  it('finds nothing wrong with one daily single-tenant task', () => {
    expect(scheduleProblems([task()])).toEqual([])
    expect(scheduleProblems([])).toEqual([])
  })

  it('warns about All Tenants, a slower repeat, extra tasks and a disabled task', () => {
    const problems = scheduleProblems([
      task({ multiTenant: true }),
      task({ id: 't2', recurrence: '7d', disabled: true }),
    ])
    expect(problems).toHaveLength(4)
    expect(problems[0]).toMatch(/All Tenants or a tenant group/)
    expect(problems[1]).toMatch(/every 1 day/)
    expect(problems[2]).toMatch(/more than one task/)
    expect(problems[3]).toMatch(/disabled/)
  })
})

describe('subIssueOptions', () => {
  const subs = [
    { value: 701, label: 'Billing', parent: '71' },
    { value: 702, label: 'General', parent: '71' },
    { value: 150, label: 'Workstation', parent: '10' },
  ]

  it('lists only the sub-issue types of the chosen issue type', () => {
    expect(subIssueOptions(subs, { value: '71', label: 'Admin' })).toEqual([
      { label: 'Billing', value: '701' },
      { label: 'General', value: '702' },
    ])
    expect(subIssueOptions(subs, null)).toEqual([])
  })
})

describe('schedule form', () => {
  const saved = {
    dayOfMonth: 15,
    ticket: {
      companyId: '0',
      companyName: 'Our company',
      queueId: '40',
      queueName: 'Front desk',
      issueTypeId: '',
      subIssueTypeId: '',
      priority: '',
      titlePrefix: '[Billing]',
    },
  }

  it('loads the saved settings, keeping company id 0', () => {
    const form = toScheduleForm(saved)
    expect(form.dayOfMonth).toBe(15)
    expect(form.ticketCompany).toEqual({ value: '0', label: 'Our company' })
    expect(form.ticketQueue).toEqual({ value: '40', label: 'Front desk' })
    expect(form.ticketIssueType).toBeNull()
    expect(form.ticketTitlePrefix).toBe('[Billing]')
    expect(toScheduleForm(undefined).dayOfMonth).toBe(20)
  })

  it('sends the settings, and drops a sub-issue type without its issue type', () => {
    const body = toScheduleBody({
      ...toScheduleForm(saved),
      dayOfMonth: '31',
      ticketSubIssueType: { value: '701', label: 'Billing' },
    })
    expect(body).toEqual({
      Action: 'SaveSettings',
      dayOfMonth: 31,
      ticketCompany: { value: '0', label: 'Our company' },
      ticketQueue: { value: '40', label: 'Front desk' },
      ticketIssueType: null,
      ticketSubIssueType: null,
      ticketPriority: null,
      ticketTitlePrefix: '[Billing]',
    })
  })
})
