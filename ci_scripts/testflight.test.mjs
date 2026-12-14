import { test } from 'node:test'
import assert from 'node:assert/strict'
import { generateKeyPairSync } from 'node:crypto'
import { promote } from './testflight.mjs'

test('serialized pushes share a run and promote only complete, matching archives once', async t => {
  process.env.ASC_PRIVATE_KEY = generateKeyPairSync('ec', { namedCurve: 'P-256' })
    .privateKey.export({ format: 'pem', type: 'pkcs8' })
  const sha = 'a'.repeat(40)
  const head = { object: { sha } }
  const run = { id: 'run', attributes: { number: 42, sourceCommit: { commitSha: sha }, executionProgress: 'RUNNING' } }
  const groups = ['INTERNAL Nightly', 'Alpha Testers', 'Beta Testers'].map((name, id) => ({ id: String(id), attributes: { name, isInternalGroup: id === 0 } }))
  const alphaWorkflow = 'F15D6286-174A-454B-B64C-C3D23ABCBF6E'
  const betaWorkflow = 'F21C9830-1C13-4A63-9244-8691F3F0A204'
  const tvWorkflow = '54D8CBA3-5666-450B-98E2-6993F23E72BE'
  const started = []
  const platforms = ['IOS', 'MAC_OS', 'TV_OS']
  const included = platforms.map(platform => ({ type: 'preReleaseVersions', id: platform, attributes: { platform } }))
  const builds = included.map(({ type, id }) => ({
    id, attributes: { processingState: 'VALID', buildAudienceType: 'APP_STORE_ELIGIBLE', expired: false },
    relationships: { preReleaseVersion: { data: { type, id } } },
  }))
  const promoted = []
  let assignments = 0
  let ready = false
  const page = data => Response.json({ data, links: {} })
  t.mock.method(globalThis, 'fetch', async (url, { body }) => {
    const path = url.pathname
    if (path.includes('/git/ref/heads/')) return Response.json(head)
    if (path.endsWith('/buildRuns')) {
      const id = path.split('/')[3]
      return page(started.includes(id) ? [{ ...run, id }] : [])
    }
    if (path === '/v1/ciBuildRuns') {
      const { data } = JSON.parse(body)
      assert.equal(data.type, 'ciBuildRuns')
      const id = data.relationships.workflow.data.id
      assert.equal(data.relationships.sourceBranchOrTag.data.id, id === betaWorkflow
        ? 'f26751dd-2233-4683-bbaa-df3f425bcb37' : '60a3dfd0-597c-4444-b5b0-6fe66f15e754')
      started.push(id)
      return page({ ...run, id })
    }
    if (path.startsWith('/v1/ciBuildRuns/')) {
      const id = path.split('/')[3]
      if (!path.endsWith('/builds')) return page({ ...run, id })
      const ids = id === tvWorkflow ? ['TV_OS'] : platforms.slice(0, ready && id === alphaWorkflow ? 3 : 2)
      return page(ids.map(id => ({ id })))
    }
    if (path === '/v1/builds') {
      const ids = url.searchParams.get('filter[id]').split(',')
      return Response.json({ data: builds.filter(build => ids.includes(build.id)), included })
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
  await promote('alpha', sha, pause)
  assert.equal(assignments, 0)
  await promote('beta', sha, pause)
  await promote('beta', sha, pause)
  await promote('alpha', sha, pause)
  assert.deepEqual(started, [alphaWorkflow])
  assert.deepEqual(promoted, ['IOS', 'MAC_OS'])
  promoted.pop()
  await promote('beta', sha, pause)
  assert.deepEqual(promoted, ['IOS', 'MAC_OS'])
  assert.equal(assignments, 3)
  builds[2].attributes.expired = true
  await promote('beta', sha, pause)
  await assert.rejects(promote('alpha', sha, pause), /Unusable TestFlight build/)
  builds[0].attributes.expired = true
  await assert.rejects(promote('beta', sha, pause), /Unusable TestFlight build/)
  assert.equal(assignments, 3)
  builds[0].attributes.expired = builds[2].attributes.expired = false
  run.attributes.completionStatus = 'FAILED'
  await assert.rejects(promote('beta', sha, pause), /Check Xcode Cloud/)
  assert.deepEqual(started, [alphaWorkflow])
  head.object.sha = 'b'.repeat(40)
  await promote('alpha', sha, pause)
  assert.deepEqual(started, [alphaWorkflow])
  run.attributes.executionProgress = 'RUNNING'
  await assert.rejects(promote('alpha', head.object.sha, pause), /different commit/)
  assert.equal(assignments, 3)
  await assert.rejects(promote('main', sha, pause), /Invalid release ref/)

  started.length = promoted.length = 0
  head.object.sha = sha
  await promote('beta', sha, pause)
  await promote('beta', sha, pause)
  assert.deepEqual(started, [betaWorkflow])
  await promote('alpha', sha, pause)
  builds[2].attributes.expired = true
  await assert.rejects(promote('alpha', sha, pause), /Unusable TestFlight build/)
  await promote('beta', sha, pause)
  assert.deepEqual(started, [betaWorkflow, tvWorkflow])
  assert.deepEqual(promoted, ['IOS', 'MAC_OS'])
})
