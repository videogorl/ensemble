import { test } from 'node:test'
import assert from 'node:assert/strict'
import { generateKeyPairSync } from 'node:crypto'
import { promote } from './testflight.mjs'

test('overlapping pushes share a tag and promote only complete, matching archives once', async t => {
  process.env.ASC_PRIVATE_KEY = generateKeyPairSync('ec', { namedCurve: 'P-256' })
    .privateKey.export({ format: 'pem', type: 'pkcs8' })
  const sha = 'a'.repeat(40)
  const head = { object: { sha } }
  const run = { id: 'run', attributes: { number: 42, sourceCommit: { commitSha: sha }, executionProgress: 'RUNNING' } }
  const groups = ['INTERNAL Nightly', 'Alpha Testers', 'Beta Testers'].map((name, id) => ({ id: String(id), attributes: { name, isInternalGroup: id === 0 } }))
  const platforms = ['IOS', 'MAC_OS', 'TV_OS']
  const included = platforms.map(platform => ({ type: 'preReleaseVersions', id: platform, attributes: { platform } }))
  const builds = included.map(({ type, id }) => ({
    id, attributes: { processingState: 'VALID', buildAudienceType: 'APP_STORE_ELIGIBLE', expired: false },
    relationships: { preReleaseVersion: { data: { type, id } } },
  }))
  const promoted = []
  let assignments = 0
  let tag, creates = 0, ready = false
  const page = data => Response.json({ data, links: {} })
  t.mock.method(globalThis, 'fetch', async (url, { body }) => {
    const path = url.pathname
    if (path.includes('/git/ref/heads/')) return Response.json(head)
    if (path.includes('/git/ref/tags/')) return tag ? Response.json(tag) : new Response(null, { status: 404 })
    if (path.endsWith('/git/refs')) {
      assert.deepEqual(JSON.parse(body), { ref: 'refs/tags/testflight-' + sha, sha })
      if (tag) return new Response(null, { status: 422 })
      tag = head
      creates++
      return Response.json(tag)
    }
    if (path.endsWith('/buildRuns')) return page(tag ? [run] : [])
    if (path.endsWith('/ciBuildRuns/run')) return page(run)
    if (path.endsWith('/run/builds')) return page(platforms.slice(0, ready ? 3 : 2).map(id => ({ id })))
    if (path === '/v1/builds') {
      assert.equal(url.searchParams.get('filter[id]'), platforms.join(','))
      return Response.json({ data: builds, included })
    }
    if (path.endsWith('/relationships/betaGroups')) {
      assert.equal(ready, true)
      assert.deepEqual(JSON.parse(body), { data: [{ type: 'betaGroups', id: '2' }] })
      assignments++
      promoted.push(path.split('/')[3])
      return new Response(null, { status: 204 })
    }
    assert.equal(path, '/v1/betaGroups')
    const id = url.searchParams.get('filter[builds]')
    return page(id && !promoted.includes(id) ? groups.slice(0, 2) : groups)
  })
  const pause = async () => {
    if (run.attributes.executionProgress === 'COMPLETE') ready = true
    Object.assign(run.attributes, { executionProgress: 'COMPLETE', completionStatus: 'SUCCEEDED' })
  }
  await Promise.all(['alpha', 'beta'].map(branch => promote(branch, sha, pause)))
  await promote('beta', sha, pause)
  await promote('alpha', sha, pause)
  assert.equal(creates, 1)
  assert.deepEqual(promoted, platforms)
  promoted.pop()
  await promote('beta', sha, pause)
  assert.deepEqual(promoted, platforms)
  assert.equal(assignments, 4)
  builds[2].attributes.expired = true
  await assert.rejects(promote('beta', sha, pause), /Unusable TestFlight build/)
  assert.equal(assignments, 4)
  run.attributes.completionStatus = 'FAILED'
  await assert.rejects(promote('beta', sha, pause), /Check Xcode Cloud/)
  assert.equal(creates, 1)
  await assert.rejects(promote('main', sha, pause), /Invalid release ref/)
})
