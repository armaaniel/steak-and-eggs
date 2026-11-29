import http from 'k6/http'
import { check } from 'k6'
import secrets from 'k6/secrets'

const BASE = 'https://www.steakneggs.art'
const SYMBOL = 'AAPL'
const PEAK = Number(__ENV.PEAK || 1500)
const MAX_VUS = Number(__ENV.MAX_VUS || 1000)

export const options = {
  discardResponseBodies: true,
  summaryTrendStats: ['med', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    autoscale: {
      executor: 'ramping-arrival-rate',
      startRate: 50,
      timeUnit: '1s',
      preAllocatedVUs: MAX_VUS,
      maxVUs: MAX_VUS,
      stages: [
        { target: 50, duration: '2m' },
        { target: PEAK, duration: __ENV.RAMP || '5m' },
        { target: PEAK, duration: __ENV.HOLD || '10m' },
        { target: 0, duration: '1m' },
      ],
    },
  },
}

export async function setup() {
  return {
    runId: __ENV.RUN_ID,
    key: await secrets.get('synthetic-key'),
  }
}

export default function (data) {
  const res = http.get(`${BASE}/stocks/${SYMBOL}/stockprice`, {
    timeout: '10s',
    headers: {
      'Synthetic-Key': data.key,
      'Synthetic-Source': 'load',
      'Synthetic-Run-Id': data.runId,
    },
  })

  check(res, { 'status 200': (r) => r.status === 200 })
}
